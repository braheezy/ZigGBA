//! Image inspection and file I/O for asset conversion.
const std = @import("std");
const zpix = @import("indexed").zpix;

pub const Info = struct {
    width: u32,
    height: u32,
};

pub fn inspect(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !Info {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
    defer allocator.free(bytes);
    return inspectBuffer(allocator, bytes);
}

pub fn inspectBuffer(allocator: std.mem.Allocator, bytes: []const u8) !Info {
    var image = try zpix.fromBuffer(allocator, bytes);
    defer image.free(allocator);
    return .{ .width = @intCast(image.width()), .height = @intCast(image.height()) };
}

test "decode a one-pixel QOI image and report its dimensions" {
    const bytes = "qoif" ++
        "\x00\x00\x00\x01\x00\x00\x00\x01\x04\x00" ++
        "\xff\x12\x34\x56\xff" ++
        "\x00\x00\x00\x00\x00\x00\x00\x01";
    const info = try inspectBuffer(std.testing.allocator, bytes);
    try std.testing.expectEqualDeep(Info{ .width = 1, .height = 1 }, info);
}

test "reject unsupported image data" {
    try std.testing.expectError(error.UnknownImageFormat, inspectBuffer(std.testing.allocator, "not an image"));
}

const obj = @import("obj.zig");

pub fn writeObj(allocator: std.mem.Allocator, io: std.Io, path: []const u8, output: []const u8) !void {
    var source = try zpix.fromFilePath(allocator, io, path);
    defer source.free(allocator);
    const data = try obj.convert(allocator, source);
    defer allocator.free(data.tiles);
    defer allocator.free(data.text);
    var buf: [80]u8 = undefined;
    const info = try std.fmt.bufPrint(&buf, ".{{ .width = {d}, .height = {d} }}\n", .{ source.width(), source.height() });
    var dir = try std.Io.Dir.cwd().createDirPathOpen(io, output, .{});
    defer dir.close(io);
    try dir.writeFile(io, .{ .sub_path = "tiles.bin", .data = data.tiles });
    try dir.writeFile(io, .{ .sub_path = "palette.bin", .data = std.mem.sliceAsBytes(&data.palette) });
    try dir.writeFile(io, .{ .sub_path = "image-info.zon", .data = info });
    try dir.writeFile(io, .{ .sub_path = "asset.zig", .data = data.text });
}

const font = @import("font.zig");

pub fn writeFont(allocator: std.mem.Allocator, io: std.Io, path: []const u8, charset: font.Charset, output: []const u8) !void {
    var source = try zpix.fromFilePath(allocator, io, path);
    defer source.free(allocator);
    const bytes = try font.encode(allocator, source, charset.layout);
    defer allocator.free(bytes);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = output, .data = bytes });
}

test "font headers point to cropped narrow and wide rows after blank glyphs" {
    var pixels: [30 * 3 * 4]u8 = @splat(0);
    const source = zpix.image.Image{ .RGBA = .{
        .pixels = &pixels,
        .stride = 30 * 4,
        .rect = .init(0, 0, 30, 3),
    } };
    pixels[0..4].* = .{ 255, 255, 255, 254 };
    pixels[4..8].* = .{ 0, 0, 0, 255 };
    for ([_]usize{ 30 + 12, 30 + 14, 20, 29 }) |i| {
        pixels[i * 4 ..][0..4].* = .{ 255, 255, 255, 255 };
    }
    const allocator = std.testing.allocator;
    const data = try font.encode(allocator, source, .{ .cell_width = 10, .cell_height = 3, .width = 30, .height = 3 });
    defer allocator.free(data);
    try std.testing.expectEqualSlices(u8, &.{
        0, 3, 0, 0, // Blank.
        0x13, 1, 12, 0, // Three pixels wide, one row down.
        0x1a, 0, 13, 0, // Ten pixels wide.
        5,    1, 2,
    }, data);
    try std.testing.expectError(error.FontOutsideImage, font.encode(allocator, source, font.find("latin").?.layout));
}

const bitmap = @import("bitmap.zig");

pub fn writeBitmap(allocator: std.mem.Allocator, io: std.Io, path: []const u8, options: bitmap.Options, output: []const u8) !void {
    var source = try zpix.fromFilePath(allocator, io, path);
    defer source.free(allocator);
    const pixels = try bitmap.encode(u16, allocator, source, options, null);
    defer allocator.free(pixels);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = output, .data = std.mem.sliceAsBytes(pixels) });
}
