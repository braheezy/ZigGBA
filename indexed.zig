//! A palette and its images are one ordered conversion. The palette is built
//! from full RGBA colors and quantized only after the last input.
pub const asset = @import("build/image_asset_convert.zig");
pub const direct_bitmap = @import("tools/ziggba-pack/bitmap.zig");
pub const zpix = @import("build/zpix/root.zig");
const std = @import("std");
const color = @import("build/color.zig");
const Image = @import("build/image_source.zig").Image;
const tiles = @import("build/image_tiles.zig");
const bitmap = @import("build/image_bitmap8.zig");
const tilemap = @import("build/image_tilemap.zig");

pub const Palette = struct {
    /// Includes the transparent slot. Use 16 for 4bpp and 256 for 8bpp.
    limit: u16 = 256,
    /// Initial ARGB colors, including transparent index zero.
    colors: []const u32 = &.{},
    /// Keep colors fixed. Otherwise append new colors up to the limit,
    /// then choose the closest available RGB color.
    nearest: bool = false,
};

pub const Options = struct {
    pub const Format = enum { bitmap8, tiles4, tiles8, tilemap4 };
    format: Format,
    allow_empty: bool = false,
    /// Bitmap-only crop and VRAM-safe LZ77 compression.
    rect: ?@import("src/gba/math/mod.zig").RectU16 = null,
    compress_lz77: bool = false,
    /// Tilemap-only bank and tile deduplication settings.
    palette: u4 = 0,
    dedupe: bool = true,
    dedupe_flips: bool = true,
};

pub fn parseOptions(T: type, arena: std.mem.Allocator, source: [:0]const u8) !T {
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(T, .{
        .gpa = arena,
        .arena = arena,
        .source = source,
        .diagnostics = &diagnostics,
    });
}

pub fn run(allocator: std.mem.Allocator, io: std.Io, args: []const [:0]const u8) !void {
    if (args.len < 3 or !std.mem.eql(u8, args[0], "--output-dir") or args[1].len == 0 or (args.len - 3) % 2 != 0)
        return error.InvalidArguments;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const config = try parseOptions(Palette, arena.allocator(), args[2]);
    if (config.limit < 2 or config.limit > 256 or config.colors.len > config.limit or
        (config.nearest and config.colors.len < 2)) return error.InvalidPalette;

    var colors: [256]color.ColorRgba32 = undefined;
    var naive = color.PalettizerNaive.initBuffer(colors[0..config.limit]);
    for (config.colors, 0..) |argb, i| colors[i] = .fromIntArgb(argb);
    naive.colors_count = @intCast(@max(1, config.colors.len));
    var nearest = color.PalettizerNearest.init(colors[0..config.colors.len]);
    const pal = if (config.nearest) nearest.pal() else naive.pal();

    var dir = try std.Io.Dir.cwd().createDirPathOpen(io, args[1], .{});
    defer dir.close(io);
    for (0..(args.len - 3) / 2) |i| {
        const options = try parseOptions(Options, arena.allocator(), args[3 + i * 2]);
        const path = args[4 + i * 2];
        convert(allocator, io, dir, i, path, options, pal) catch |err| {
            std.debug.print("ziggba-pack indexed: input '{s}': {s}\n", .{ path, @errorName(err) });
            return err;
        };
    }
    var bytes: [512]u8 = undefined;
    const palette = pal.getPalette();
    for (palette, 0..) |entry, i| {
        std.mem.writeInt(u16, bytes[2 * i ..][0..2], @bitCast(color.convertColorDepthLinear(entry)), .little);
    }
    try dir.writeFile(io, .{ .sub_path = "palette.bin", .data = bytes[0 .. 2 * palette.len] });
}

fn convert(allocator: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, i: usize, path: []const u8, options: Options, pal: color.Palettizer) !void {
    if (options.format != .tilemap4 and (options.palette != 0 or !options.dedupe or !options.dedupe_flips)) return error.InvalidArguments;
    if (options.format != .bitmap8 and (options.rect != null or options.compress_lz77)) return error.InvalidArguments;
    var image = try Image.fromFilePath(allocator, io, path);
    defer image.deinit(allocator);
    if (image.data.width() > 65535 or image.data.height() > 65535) return error.ImageTooLarge;

    var buf: [32]u8 = undefined;
    const name = try std.fmt.bufPrint(&buf, "{d}.bin", .{i});
    const tile_options = tiles.ConvertImageTiles4BppOptions{ .palettizer = pal, .allow_empty = options.allow_empty };
    switch (options.format) {
        .bitmap8 => {
            const result = try bitmap.convertImageBitmap8Bpp(allocator, image, .{
                .palettizer = pal,
                .allow_empty = options.allow_empty,
                .compress_lz77 = options.compress_lz77,
                .rect = options.rect,
            });
            defer allocator.free(result.data);
            try dir.writeFile(io, .{ .sub_path = name, .data = result.data });
        },
        inline .tiles4, .tiles8 => |format| {
            const encode = if (format == .tiles4) tiles.convertImageTiles4Bpp else tiles.convertImageTiles8Bpp;
            const data = try encode(allocator, image, tile_options);
            defer allocator.free(data);
            try dir.writeFile(io, .{ .sub_path = name, .data = std.mem.sliceAsBytes(data) });
        },
        .tilemap4 => {
            const result = try tilemap.convertImageTilemap4Bpp(allocator, image, .{
                .palettizer = pal,
                .allow_empty = options.allow_empty,
                .palette = options.palette,
                .dedupe = options.dedupe,
                .dedupe_flips = options.dedupe_flips,
            });
            defer result.deinit(allocator);
            try dir.writeFile(io, .{ .sub_path = name, .data = std.mem.sliceAsBytes(result.tiles) });
            const map_name = try std.fmt.bufPrint(&buf, "{d}.map", .{i});
            try dir.writeFile(io, .{ .sub_path = map_name, .data = std.mem.sliceAsBytes(result.map) });
        },
    }
}
