const std = @import("std");
const font = @import("../tools/ziggba-pack/font.zig");
const Image = @import("image.zig").Image;
const RectU16 = @import("../src/gba/math/mod.zig").RectU16;
const Vec2U16 = @import("../src/gba/math/mod.zig").Vec2U16;

pub const CharsetFlags = @import("../src/gba/text/mod.zig").CharsetFlags;

pub const Charset = struct {
    /// Represents an invalid or missing charset.
    pub const none: Charset = .init("", "", .{}, .{});

    /// Name of the charset, e.g. `"latin"`.
    name: []const u8,
    /// Name of image containing charset bitmap data.
    image_name: []const u8,
    /// Characters are placed on a grid with the given cell size in pixels.
    grid_size: Vec2U16,
    /// Subrect of the image to take character bitmap data from.
    image_rect: RectU16,

    pub fn init(
        name: []const u8,
        image_name: []const u8,
        grid_size: Vec2U16,
        image_rect: RectU16,
    ) Charset {
        return .{
            .name = name,
            .image_name = image_name,
            .grid_size = grid_size,
            .image_rect = image_rect,
        };
    }
};

/// List of supported font charsets which can be individually selected
/// for embedding, depending on one's expected usage of `gba.text`.
pub const charsets = blk: {
    var result: [font.charsets.len]Charset = undefined;
    for (font.charsets, 0..) |charset, i| {
        const layout = charset.layout;
        result[i] = .init(charset.name, charset.image_name, .init(layout.cell_width, layout.cell_height), .init(layout.x, layout.y, layout.width, layout.height));
    }
    break :blk result;
};

/// This is a convenience wrapper around `buildFont` which accepts
/// an image file path to read image data from.
pub fn buildFontPath(
    allocator: std.mem.Allocator,
    io: std.Io,
    image_path: []const u8,
    grid_size: Vec2U16,
    image_rect: RectU16,
) ![]u8 {
    var image = try Image.fromFilePath(allocator, io, image_path);
    defer image.deinit(allocator);
    return buildFont(image, grid_size, image_rect, allocator);
}

/// This is a convenience wrapper around `buildFont` which accepts
/// both an image file path to read image data from and an output file path
/// to write the resulting data to.
pub fn buildSaveFontPath(
    /// Use this allocator.
    allocator: std.mem.Allocator,
    // Use this IO
    io: std.Io,
    /// Read image from this path.
    image_path: []const u8,
    /// Write encoded binary font data, suitable for embedding, to this path.
    output_path: []const u8,
    /// Grid cell size in pixels upon which glyphs are aligned.
    grid_size: Vec2U16,
    /// Rectangle within the image to read glyphs from.
    image_rect: RectU16,
) !void {
    const font_data = try buildFontPath(
        allocator,
        io,
        image_path,
        grid_size,
        image_rect,
    );
    defer allocator.free(font_data);
    var file = try std.Io.Dir.cwd().createFile(io, output_path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, font_data);
}

/// This function converts monochrome image data (e.g. in PNG format)
/// to a binary representation compatible with `gba.text`.
pub fn buildFont(
    image: Image,
    grid_size: Vec2U16,
    image_rect: RectU16,
    allocator: std.mem.Allocator,
) ![]u8 {
    return font.encode(allocator, image.data, .{
        .cell_width = grid_size.x,
        .cell_height = grid_size.y,
        .x = image_rect.x,
        .y = image_rect.y,
        .width = image_rect.width,
        .height = image_rect.height,
    });
}

/// Collect all generated fonts in a cache directory for explicit export.
pub const BuildFontsStep = std.Build.Step.WriteFile;
