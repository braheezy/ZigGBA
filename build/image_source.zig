const zpix = @import("zpix/root.zig");
const std = @import("std");
const assert = @import("std").debug.assert;
const ColorRgba32 = @import("color.zig").ColorRgba32;
const RectU16 = @import("../src/gba/math/mod.zig").RectU16;
const Vec2U16 = @import("../src/gba/math/mod.zig").Vec2U16;

/// Provides an interface for loading and reading image data.
pub const Image = struct {
    data: zpix.image.Image,

    /// Load image from a file path.
    pub fn fromFilePath(
        allocator: std.mem.Allocator,
        io: std.Io,
        path: []const u8,
    ) !Image {
        // var buffer: [2048]u8 = undefined;
        const data = try zpix.fromFilePath(allocator, io, path);
        return .{ .data = data };
    }

    /// Free memory in use by this image.
    pub fn deinit(self: *Image, allocator: std.mem.Allocator) void {
        self.data.free(allocator);
    }

    /// Get the width of the image, in pixels.
    pub fn getWidth(self: Image) u16 {
        return @intCast(self.data.width());
    }

    /// Get the height of the image, in pixels.
    pub fn getHeight(self: Image) u16 {
        return @intCast(self.data.height());
    }

    /// Get a rectangle representing the bounds of the image.
    pub fn getRect(self: Image) RectU16 {
        return .init(0, 0, self.getWidth(), self.getHeight());
    }

    /// Get a vector representing the size of the image.
    pub fn getSize(self: Image) Vec2U16 {
        return .init(self.getWidth(), self.getHeight());
    }

    /// Returns the number of pixels, i.e. `width * height`.
    pub fn getSizePixels(self: Image) u32 {
        return @as(u32, self.getWidth()) * @as(u32, self.getHeight());
    }

    /// Returns true when width or height is zero.
    pub fn isEmpty(self: Image) bool {
        return self.getWidth() <= 0 or self.getHeight() <= 0;
    }

    /// Get whether a pixel coordinate is within the image bounds.
    pub fn isInBounds(self: Image, x: u16, y: u16) bool {
        return x < self.getWidth() and y < self.getHeight();
    }

    /// Get the color of a pixel at a given coordinate.
    pub fn getPixelColor(self: Image, x: u16, y: u16) ColorRgba32 {
        assert(x < self.getWidth());
        assert(y < self.getHeight());
        const i = @as(usize, x) + (@as(usize, y) * @as(usize, self.getWidth()));
        return getImagePixelRgba32(self.data, i);
    }
};

/// Helper to get RGBA8888 color from an image.
fn getImagePixelRgba32(image: zpix.image.Image, index: usize) ColorRgba32 {
    const rgba = image.rgba8AtIndex(index);
    return ColorRgba32.rgba(rgba.r, rgba.g, rgba.b, rgba.a);
}
