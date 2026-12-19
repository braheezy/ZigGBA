//! Bitmap font layout and encoding shared by the CLI and SDK helpers.
const std = @import("std");

pub const Layout = struct {
    cell_width: u16,
    cell_height: u16 = 12,
    x: u16 = 0,
    y: u16 = 0,
    width: u16,
    height: u16,
};

pub const Charset = struct {
    name: []const u8,
    image_name: []const u8,
    layout: Layout,
};

pub const charsets = [_]Charset{
    .{ .name = "latin", .image_name = "latin", .layout = .{ .cell_width = 8, .y = 24, .width = 128, .height = 72 } },
    .{ .name = "latin_supplement", .image_name = "latin", .layout = .{ .cell_width = 8, .y = 120, .width = 128, .height = 72 } },
    .{ .name = "greek", .image_name = "greek", .layout = .{ .cell_width = 8, .width = 128, .height = 108 } },
    .{ .name = "cyrillic", .image_name = "cyrillic", .layout = .{ .cell_width = 9, .width = 144, .height = 192 } },
    .{ .name = "arrows", .image_name = "arrows", .layout = .{ .cell_width = 10, .width = 160, .height = 84 } },
    .{ .name = "cjk_symbols", .image_name = "cjk_symbols", .layout = .{ .cell_width = 10, .width = 160, .height = 48 } },
    .{ .name = "kana", .image_name = "kana", .layout = .{ .cell_width = 10, .width = 160, .height = 144 } },
    .{ .name = "fullwidth", .image_name = "fullwidth", .layout = .{ .cell_width = 10, .width = 160, .height = 180 } },
};

pub fn find(name: []const u8) ?Charset {
    for (charsets) |charset| {
        if (std.mem.eql(u8, name, charset.name)) return charset;
    }
    return null;
}

/// The runtime reads four-byte headers followed by tightly cropped glyph rows.
/// Accept either module's zpix Image. The caller owns the returned bytes.
pub fn encode(allocator: std.mem.Allocator, image: anytype, layout: Layout) ![]u8 {
    const stride: usize = @intCast(image.width());
    if (@as(usize, layout.x) + layout.width > stride or
        @as(usize, layout.y) + layout.height > @as(usize, @intCast(image.height())))
        return error.FontOutsideImage;
    if (layout.cell_width == 0 or layout.cell_height == 0 or
        layout.cell_width > 15 or layout.cell_height > 15) return error.InvalidCellSize;

    const cols: usize = layout.width / layout.cell_width;
    const rows: usize = layout.height / layout.cell_height;
    const header_len = cols * rows * 4;
    if (header_len > std.math.maxInt(u16)) return error.FontTooLarge;
    var data: std.ArrayList(u8) = .empty;
    defer data.deinit(allocator);
    try data.resize(allocator, header_len);
    for (0..rows) |row| {
        for (0..cols) |col| {
            const x = layout.x + col * layout.cell_width;
            const y = layout.y + row * layout.cell_height;
            const glyph = readGlyph(image, y * stride + x, stride, layout);
            const start = (row * cols + col) * 4;
            try glyph.write(allocator, &data, start);
        }
    }
    return data.toOwnedSlice(allocator);
}

// Width, height and vertical offset each occupy four bits.
const Glyph = struct {
    rows: [15]u16 = @splat(0),
    left: usize = 15,
    right: usize = 0,
    top: usize,
    bottom: usize = 0,

    fn write(self: Glyph, allocator: std.mem.Allocator, data: *std.ArrayList(u8), start: usize) !void {
        const width = self.right -| self.left;
        const height = self.bottom -| self.top;
        const header = data.items[start..][0..4];
        header[0] = @intCast(width | (height << 4));
        header[1] = @intCast(self.top);
        // Blank glyphs retain the full cell height as their vertical offset.
        const offset = if (width == 0) 0 else std.math.cast(u16, data.items.len) orelse return error.FontTooLarge;
        std.mem.writeInt(u16, header[2..4], offset, .little);
        if (width == 0) return;

        for (self.rows[self.top..self.bottom]) |bits| {
            const row = bits >> @intCast(self.left);
            try data.append(allocator, @truncate(row));
            if (width > 8) try data.append(allocator, @intCast(row >> 8));
        }
    }
};

fn readGlyph(image: anytype, start: usize, stride: usize, layout: Layout) Glyph {
    var glyph = Glyph{ .top = layout.cell_height };
    for (0..layout.cell_height) |y| {
        for (0..layout.cell_width) |x| {
            const pixel = image.rgba8AtIndex(start + y * stride + x);
            if (pixel.a != 255 or (pixel.r == 0 and pixel.g == 0 and pixel.b == 0)) continue;
            glyph.rows[y] |= @as(u16, 1) << @intCast(x);
            glyph.left = @min(glyph.left, x);
            glyph.right = @max(glyph.right, x + 1);
            glyph.top = @min(glyph.top, y);
            glyph.bottom = y + 1;
        }
    }
    return glyph;
}
