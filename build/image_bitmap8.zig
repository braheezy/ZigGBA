const std = @import("std");
const assert = std.debug.assert;
const Palettizer = @import("color.zig").Palettizer;
const Image = @import("image_source.zig").Image;
const RectU16 = @import("../src/gba/math/mod.zig").RectU16;
const lz77 = @import("lz77.zig");

/// Options expected by `convertImageBitmap8Bpp`.
pub const ConvertImageBitmap8BppOptions = struct {
    /// Used to resolve palette indices from colors in the image.
    palettizer: Palettizer,
    /// Optionally specify a sub-rectangle of the source image to convert.
    rect: ?RectU16 = null,
    /// If not set, then an empty input image will trigger an error.
    allow_empty: bool = false,
    /// If set, compress with LZ77.
    compress_lz77: bool = false,
};

/// Returned by `convertImageBitmap8Bpp`.
pub const ConvertImageBitmap8BppOutput = struct {
    const Self = @This();

    /// Converted bitmap data.
    /// Pixels are represented in row-major order, i.e. the index for a given
    /// pixel coordinate can be computed as `i = x + (y * width)`.
    data: []u8 align(4),
    /// Width of the converted image, in pixels.
    width: u16,
    /// Height of the converted image, in pixels.
    height: u16,

    pub fn getPixelColor(self: Self, x: u16, y: u16) u8 {
        assert(x < self.width);
        assert(y < self.height);
        return self.data[x + (@as(usize, y) * self.width)];
    }
};

/// This is a convenience wrapper around `convertImageBitmap8Bpp` which accepts
/// an image file path to read image data from.
pub fn convertImageBitmap8BppPath(
    allocator: std.mem.Allocator,
    io: std.Io,
    image_path: []const u8,
    options: ConvertImageBitmap8BppOptions,
) !ConvertImageBitmap8BppOutput {
    var image = try Image.fromFilePath(allocator, io, image_path);
    defer image.deinit(allocator);
    return convertImageBitmap8Bpp(allocator, image, options);
}

/// This is a convenience wrapper around `convertImageBitmap8Bpp` which accepts
/// both an image file path to read image data from and an output file path
/// to write the resulting data to.
pub fn convertSaveImageBitmap8BppPath(
    allocator: std.mem.Allocator,
    io: std.Io,
    image_path: []const u8,
    output_path: []const u8,
    options: ConvertImageBitmap8BppOptions,
) !void {
    const tiles_data = try convertImageBitmap8BppPath(
        allocator,
        io,
        image_path,
        options,
    );
    defer allocator.free(tiles_data.data);
    var file = try std.Io.Dir.cwd().createFile(io, output_path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, tiles_data.data);
}

/// Convert an arbitrary image to uncompressed bitmap data which may be
/// copied as-is into VRAM for display in video mode 4.
pub fn convertImageBitmap8Bpp(
    allocator: std.mem.Allocator,
    image: Image,
    options: ConvertImageBitmap8BppOptions,
) !ConvertImageBitmap8BppOutput {
    // Validate image and handle size
    if (!options.allow_empty and image.isEmpty()) {
        return error.EmptyImage;
    }
    const rect: RectU16 = options.rect orelse image.getRect();
    if (@as(u32, rect.x) + rect.width > image.getWidth() or @as(u32, rect.y) + rect.height > image.getHeight()) {
        return error.InvalidRect;
    }
    // Encode image data
    var data = try allocator.alloc(u8, @as(usize, rect.width) * @as(usize, rect.height));
    errdefer allocator.free(data);
    for (0..rect.height) |pixel_y| {
        for (0..rect.width) |pixel_x| {
            const image_x: u16 = @intCast(pixel_x + rect.x);
            const image_y: u16 = @intCast(pixel_y + rect.y);
            const i = pixel_x + (pixel_y * @as(usize, rect.width));
            data[i] = options.palettizer.get(.{
                .color = image.getPixelColor(image_x, image_y),
                .x = image_x,
                .y = image_y,
            });
        }
    }
    if (options.compress_lz77) {
        const compressed_data = try lz77.compress(allocator, data, true);
        allocator.free(data);
        data = compressed_data;
    }
    // All done
    return ConvertImageBitmap8BppOutput{
        .data = data,
        .width = rect.width,
        .height = rect.height,
    };
}
