//! Default 4bpp OBJ conversion. The caller owns the returned tile buffer.
const std = @import("std");

pub const Output = struct {
    tiles: []u8,
    palette: [16]u16 = @splat(0),
    count: usize = 1, // Index zero is transparent, even when opaque black occurs.
};

// Accept the zpix Image from either the SDK or the standalone decoder module.
pub fn encode(allocator: std.mem.Allocator, source: anytype) !Output {
    const width = std.math.cast(u16, source.width()) orelse return error.ImageTooLarge;
    const height = std.math.cast(u16, source.height()) orelse return error.ImageTooLarge;
    if (width == 0 or height == 0) return error.EmptyImage;
    if (width % 8 != 0 or height % 8 != 0) return error.UnexpectedImageSize;

    var out = Output{ .tiles = try allocator.alloc(u8, @as(usize, width) * height / 2) };
    errdefer allocator.free(out.tiles);
    // Assign colors in scanline order, but store each 8x8 tile contiguously.
    for (0..height) |y| {
        for (0..width / 2) |pair| {
            const x = pair * 2;
            const i = y * width + x;
            const low = try index(&out, source.rgba8AtIndex(i));
            const high = try index(&out, source.rgba8AtIndex(i + 1));
            const tile = (y / 8) * (width / 8) + x / 8;
            out.tiles[tile * 32 + (y % 8) * 4 + pair % 4] = low | (high << 4);
        }
    }
    return out;
}

fn index(out: *Output, pixel: anytype) !u8 {
    if (pixel.a < 255) return 0;
    const rgb = @as(u16, pixel.r >> 3) | (@as(u16, pixel.g >> 3) << 5) |
        (@as(u16, pixel.b >> 3) << 10);
    for (out.palette[1..out.count], 1..) |color, i| {
        if (color == rgb) return @intCast(i);
    }
    if (out.count == out.palette.len) return error.TooManyColors;
    out.palette[out.count] = rgb;
    out.count += 1;
    return @intCast(out.count - 1);
}

pub const declaration =
    \\const {s}_data align({d}) = @embedFile("{s}").*;
    \\pub const {s}: *align({d}) const [{d}]{s} = @ptrCast(&{s}_data);
;

pub const module =
    \\const gba = @import("gba");
    \\pub const width: u16 = @intCast(@import("image_info").width);
    \\pub const height: u16 = @intCast(@import("image_info").height);
    \\pub const tile_count: usize = {d};
    \\pub const palette_color_count: usize = {d};
    \\pub const width_tiles: usize = {d};
    \\pub const height_tiles: usize = {d};
    \\pub const frame_width: u16 = {d};
    \\pub const frame_height: u16 = {d};
    \\pub const frame_width_tiles: usize = {d};
    \\pub const frame_height_tiles: usize = {d};
    \\pub const frames_x: usize = {d};
    \\pub const frames_y: usize = {d};
    \\pub const frame_count: usize = {d};
    \\pub const frame_tile_count: usize = {d};
    \\/// Returns a source-order tile index for a tile within a frame.
    \\/// Frame tiles are not necessarily contiguous when `frames_x > 1`.
    \\pub fn frameTileIndex(frame: usize, tile_x: usize, tile_y: usize) usize {{
    \\    return ((frame / frames_x) * frame_height_tiles + tile_y) * width_tiles +
    \\        (frame % frames_x) * frame_width_tiles + tile_x;
    \\}}
    \\{s}
    \\{s}
;

pub const Asset = struct {
    tiles: []u8,
    palette: [16]u16,
    text: []u8,
};

pub fn convert(allocator: std.mem.Allocator, source: anytype) !Asset {
    const data = try encode(allocator, source);
    errdefer allocator.free(data.tiles);
    const w: usize = @intCast(source.width());
    const h: usize = @intCast(source.height());
    const n = data.tiles.len / 32;
    const tiles = try std.fmt.allocPrint(allocator, declaration, .{ "tiles", 4, "tiles.bin", "tiles", 4, n, "gba.display.Tile4Bpp", "tiles" });
    defer allocator.free(tiles);
    const palette = try std.fmt.allocPrint(allocator, declaration, .{ "palette", 2, "palette.bin", "palette", 2, 16, "gba.ColorRgb555", "palette" });
    defer allocator.free(palette);
    const text = try std.fmt.allocPrint(allocator, module ++ "\n", .{
        n, data.count, w / 8, h / 8, w, h, w / 8, h / 8, 1, 1, 1, n, tiles, palette,
    });

    return .{ .tiles = data.tiles, .palette = data.palette, .text = text };
}
