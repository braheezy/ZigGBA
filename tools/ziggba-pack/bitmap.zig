//! Direct-color bitmaps for GBA display modes 3 and 5.
const std = @import("std");

pub const Rect = struct { x: u16, y: u16, width: u16, height: u16 };
pub const Options = struct {
    rect: ?Rect = null,
    allow_empty: bool = false,
};

pub fn rgb555(pixel: anytype) u16 {
    return @as(u16, pixel.r >> 3) | (@as(u16, pixel.g >> 3) << 5) |
        (@as(u16, pixel.b >> 3) << 10);
}

/// The CLI writes little-endian words. SDK callers can supply a pixel quantizer
/// and retain the native ColorRgb555 type. Both use source-space coordinates.
pub fn encode(comptime Color: type, allocator: std.mem.Allocator, source: anytype, options: Options, quantizer: anytype) ![]Color {
    const width = std.math.cast(u16, source.width()) orelse return error.ImageTooLarge;
    const height = std.math.cast(u16, source.height()) orelse return error.ImageTooLarge;
    const rect = options.rect orelse Rect{ .x = 0, .y = 0, .width = width, .height = height };
    if (@as(u32, rect.x) + rect.width > width or @as(u32, rect.y) + rect.height > height)
        return error.InvalidRect;
    if (!options.allow_empty and (rect.width == 0 or rect.height == 0)) return error.EmptyImage;

    const data = try allocator.alloc(Color, @as(usize, rect.width) * rect.height);
    for (0..rect.height) |y| {
        const sy = y + rect.y;
        for (0..rect.width) |x| {
            const sx = x + rect.x;
            const pixel = source.rgba8AtIndex(sy * width + sx);
            data[y * rect.width + x] = if (@TypeOf(quantizer) == @TypeOf(null))
                std.mem.nativeToLittle(u16, rgb555(pixel))
            else
                quantizer.get(.{
                    .color = .rgba(pixel.r, pixel.g, pixel.b, pixel.a),
                    .x = @intCast(sx),
                    .y = @intCast(sy),
                });
        }
    }
    return data;
}
