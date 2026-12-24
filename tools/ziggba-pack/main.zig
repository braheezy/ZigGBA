const std = @import("std");
const font = @import("font.zig");
const image = @import("image.zig");

fn parseImageArgs(args: []const []const u8) ![]const u8 {
    if (args.len == 0) return error.MissingInput;
    if (!std.mem.eql(u8, args[0], "--input")) return error.UnknownArgument;
    if (args.len == 1 or args[1].len == 0) return error.MissingArgumentValue;
    if (args.len != 2) return error.UnexpectedArgument;
    return args[1];
}

fn parseBitmapOptions(args: []const []const u8) !@import("indexed").direct_bitmap.Options {
    const empty = args.len > 0 and std.mem.eql(u8, args[0], "--allow-empty");
    const rest = args[@intFromBool(empty)..];
    if (rest.len == 0) return .{ .allow_empty = empty };
    if (rest.len != 5 or !std.mem.eql(u8, rest[0], "--rect")) return error.InvalidRect;
    return .{ .allow_empty = empty, .rect = .{
        .x = try std.fmt.parseInt(u16, rest[1], 10),
        .y = try std.fmt.parseInt(u16, rest[2], 10),
        .width = try std.fmt.parseInt(u16, rest[3], 10),
        .height = try std.fmt.parseInt(u16, rest[4], 10),
    } };
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    if (args.len == 1 or (args.len == 2 and std.mem.eql(u8, args[1], "--help"))) {
        try help(init.io);
        return;
    }
    if (std.mem.eql(u8, args[1], "indexed")) {
        @import("indexed").run(allocator, init.io, args[2..]) catch |err| {
            std.debug.print("ziggba-pack indexed: {s}\n", .{@errorName(err)});
            std.process.exit(switch (err) {
                error.ParseZon, error.InvalidArguments, error.InvalidPalette => 2,
                else => 1,
            });
        };
        return;
    }
    if (std.mem.eql(u8, args[1], "bitmap-16bpp")) {
        if (args.len < 6 or !std.mem.eql(u8, args[2], "--input") or args[3].len == 0 or
            !std.mem.eql(u8, args[4], "--output") or args[5].len == 0)
        {
            std.debug.print("ziggba-pack bitmap-16bpp: expected --input <image> --output <file>\n", .{});
            std.process.exit(2);
        }
        const options = parseBitmapOptions(args[6..]) catch |err| {
            std.debug.print("ziggba-pack bitmap-16bpp: {s}; use --help\n", .{@errorName(err)});
            std.process.exit(2);
        };
        image.writeBitmap(allocator, init.io, args[3], options, args[5]) catch |err| {
            std.debug.print("ziggba-pack bitmap-16bpp: '{s}' -> '{s}': {s}\n", .{ args[3], args[5], @errorName(err) });
            std.process.exit(1);
        };
        return;
    }
    if (std.mem.eql(u8, args[1], "font")) {
        if (args.len != 8 or !std.mem.eql(u8, args[2], "--input") or args[3].len == 0 or
            !std.mem.eql(u8, args[4], "--charset") or !std.mem.eql(u8, args[6], "--output") or args[7].len == 0)
        {
            std.debug.print("ziggba-pack font: expected --input <image> --charset <name> --output <file>\n", .{});
            std.process.exit(2);
        }
        const charset = font.find(args[5]) orelse {
            std.debug.print("ziggba-pack font: unknown charset '{s}'\n", .{args[5]});
            std.process.exit(2);
        };
        image.writeFont(allocator, init.io, args[3], charset, args[7]) catch |err| {
            std.debug.print("ziggba-pack font: {s} '{s}' -> '{s}': {s}\n", .{ charset.name, args[3], args[7], @errorName(err) });
            std.process.exit(1);
        };
        return;
    }
    const default_obj = std.mem.eql(u8, args[1], "obj-tiles-4bpp");
    if (default_obj or std.mem.eql(u8, args[1], "image-asset")) {
        const asset = @import("indexed").asset;
        const out: usize = if (default_obj) 5 else 7;
        if (args.len != out + 1 or !std.mem.eql(u8, args[2], "--input") or args[3].len == 0 or
            (!default_obj and !std.mem.eql(u8, args[4], "--options")) or
            !std.mem.eql(u8, args[out - 1], "--output-dir") or args[out].len == 0)
        {
            std.debug.print("ziggba-pack {s}: invalid arguments, use --help\n", .{args[1]});
            std.process.exit(2);
        }
        const options: asset.Options = if (default_obj) .{} else @import("indexed").parseOptions(asset.Options, allocator, args[5]) catch |err| {
            std.debug.print("ziggba-pack image-asset: invalid options for '{s}': {s}\n", .{ args[3], @errorName(err) });
            std.process.exit(2);
        };
        asset.write(allocator, init.io, args[3], args[out], options) catch |err| {
            std.debug.print("ziggba-pack {s}: '{s}' -> '{s}': {s}\n", .{ args[1], args[3], args[out], @errorName(err) });
            std.process.exit(1);
        };
        return;
    }
    if (!std.mem.eql(u8, args[1], "image-info")) {
        std.debug.print("ziggba-pack: unknown command '{s}'; use --help\n", .{args[1]});
        std.process.exit(2);
    }
    const input = parseImageArgs(args[2..]) catch |err| {
        std.debug.print("ziggba-pack image-info: {s}; use --help\n", .{@errorName(err)});
        std.process.exit(2);
    };
    const info = image.inspect(allocator, init.io, input) catch |err| {
        std.debug.print("ziggba-pack image-info: input '{s}': {s}\n", .{ input, @errorName(err) });
        std.process.exit(1);
    };
    var buffer: [256]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    try std.zon.stringify.serialize(info, .{}, &stdout.interface);
    try stdout.interface.writeByte('\n');
    try stdout.interface.flush();
}

fn help(io: std.Io) !void {
    var buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &buffer);
    try stdout.interface.writeAll(
        \\ziggba-pack - Prepare assets for ZigGBA
        \\
        \\Usage:
        \\  ziggba-pack --help
        \\  ziggba-pack image-info --input <image>
        \\  ziggba-pack indexed --output-dir <dir> <palette-zon> [<options-zon> <image>]...
        \\  ziggba-pack bitmap-16bpp --input <image> --output <file> [--allow-empty] [--rect x y width height]
        \\  ziggba-pack font --input <image> --charset <name> --output <file>
        \\  ziggba-pack obj-tiles-4bpp --input <image> --output-dir <dir>
        \\  ziggba-pack image-asset --input <image> --options <zon> --output-dir <dir>
        \\
        \\indexed accepts inline ZON, e.g. '.{ .limit = 16 }' '.{ .format = .tiles4 }' sprite.png
        \\It writes palette.bin and numbered files in input order (0.bin, 1.bin, ...).
        \\Formats: bitmap8, tiles4, tiles8, tilemap4 (also writes 0.map, etc.).
        \\
        \\image-info decodes a PNG, JPEG, QOI, or BMP and writes its width and
        \\height to stdout as ZON. No conversion output is written to the source tree.
        \\
    );
    try stdout.interface.flush();
}

test "image-info requires exactly one input" {
    try std.testing.expectEqualStrings("image.png", try parseImageArgs(&.{ "--input", "image.png" }));
    try std.testing.expectError(error.MissingInput, parseImageArgs(&.{}));
    try std.testing.expectError(error.UnknownArgument, parseImageArgs(&.{"--unknown"}));
    try std.testing.expectError(error.MissingArgumentValue, parseImageArgs(&.{"--input"}));
    try std.testing.expectError(error.UnexpectedArgument, parseImageArgs(&.{ "--input", "a", "--input", "b" }));
}

test {
    _ = image;
}

test "bitmap options require a complete u16 rectangle" {
    const options = try parseBitmapOptions(&.{ "--allow-empty", "--rect", "1", "2", "0", "3" });
    try std.testing.expect(options.allow_empty);
    try std.testing.expectEqual(2, options.rect.?.y);
    try std.testing.expectError(error.InvalidRect, parseBitmapOptions(&.{"--rect"}));
    try std.testing.expectError(error.Overflow, parseBitmapOptions(&.{ "--rect", "0", "0", "65536", "1" }));
}

test "indexed images share palette order across bitmap, both tile sizes and tilemap" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    // Two identical 8x8 tiles in each sheet. First pixel, then runs of 62, 62, 3.
    const header = "qoif\x00\x00\x00\x10\x00\x00\x00\x08\x04\x00\xff";
    const tail = "\xfd\xfd\xc2\x00\x00\x00\x00\x00\x00\x00\x01";
    try tmp.dir.writeFile(io, .{ .sub_path = "red.qoi", .data = header ++ "\xff\x00\x00\xff" ++ tail });
    try tmp.dir.writeFile(io, .{ .sub_path = "green.qoi", .data = header ++ "\x00\xff\x00\xff" ++ tail });
    const dir = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(dir);
    const red = try tmp.dir.realPathFileAlloc(io, "red.qoi", allocator);
    defer allocator.free(red);
    const green = try tmp.dir.realPathFileAlloc(io, "green.qoi", allocator);
    defer allocator.free(green);

    try @import("indexed").run(allocator, io, &.{
        "--output-dir",
        dir,
        ".{ .limit = 16 }",
        ".{ .format = .bitmap8, .rect = .{ .x = 1, .y = 2, .width = 2, .height = 1 } }",
        red,
        ".{ .format = .tiles4 }",
        green,
        ".{ .format = .tiles8 }",
        red,
        ".{ .format = .tilemap4, .palette = 3 }",
        green,
    });
    var buf: [2049]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 31, 0, 224, 3 }, try tmp.dir.readFile(io, "palette.bin", &buf));
    try std.testing.expectEqualSlices(u8, &.{ 1, 1 }, try tmp.dir.readFile(io, "0.bin", &buf));
    try std.testing.expectEqualSlices(u8, &@as([64]u8, @splat(0x22)), try tmp.dir.readFile(io, "1.bin", &buf));
    try std.testing.expectEqualSlices(u8, &@as([128]u8, @splat(1)), try tmp.dir.readFile(io, "2.bin", &buf));
    try std.testing.expectEqualSlices(u8, &@as([32]u8, @splat(0x22)), try tmp.dir.readFile(io, "3.bin", &buf));
    const map = try tmp.dir.readFile(io, "3.map", &buf);
    try std.testing.expectEqual(2048, map.len);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0x30, 0, 0x30 }, map[0..4]);
}

test "image assets generate typed modules and only the requested output variants" {
    const asset = @import("indexed").asset;
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const sheet = "qoif\x00\x00\x00\x10\x00\x00\x00\x08\x04\x00" ++
        "\xff\xff\x00\x00\xff\xfd\xfd\xc2\x00\x00\x00\x00\x00\x00\x00\x01";
    try tmp.dir.writeFile(io, .{ .sub_path = "sheet.qoi", .data = sheet });
    const input = try tmp.dir.realPathFileAlloc(io, "sheet.qoi", allocator);
    defer allocator.free(input);
    const dir = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(dir);

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const options = try @import("indexed").parseOptions(asset.Options, arena.allocator(),
        \\.{
        \\    .format = .bg_tilemap_4bpp,
        \\    .tilemap = .{ .palette_bank = 3, .dedupe = true },
        \\    .transforms = .{ .palette = .{ .lz77 = .{ .vram_safe = false } } },
        \\}
    );
    try asset.write(allocator, io, input, dir, options);
    var buf: [4096]u8 = undefined;
    const info = try tmp.dir.readFile(io, "image-info.zon", &buf);
    try std.testing.expectEqualStrings(".{ .width = 16, .height = 8 }\n", info);
    const tiles = try tmp.dir.readFile(io, "tiles.bin", &buf);
    try std.testing.expectEqualSlices(u8, &@as([32]u8, @splat(0x11)), tiles);
    const map = try tmp.dir.readFile(io, "map.bin", &buf);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0x30, 0, 0x30 }, map[0..4]);
    const palette = try tmp.dir.readFile(io, "palette.lz77", &buf);
    try std.testing.expectEqualSlices(u8, &.{ 0x10, 32, 0, 0 }, palette[0..4]);
    try std.testing.expectError(error.FileNotFound, tmp.dir.readFile(io, "palette.bin", &buf));
    const module = try tmp.dir.readFile(io, "asset.zig", &buf);
    try std.testing.expect(std.mem.indexOf(u8, module, "@embedFile(\"palette.lz77\")") != null);
    try std.testing.expect(std.mem.endsWith(u8, module, "\n"));
}
