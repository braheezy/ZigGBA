const bitmap = @import("../tools/ziggba-pack/bitmap.zig");
const pack = @import("ziggba-pack.zig");
const std = @import("std");
const assert = @import("std").debug.assert;
const ColorRgba32 = @import("color.zig").ColorRgba32;
const Palettizer = @import("color.zig").Palettizer;
const ColorQuantizer = @import("color.zig").ColorQuantizer;
const Image = @import("image.zig").Image;
const ColorRgb555 = @import("../src/gba/graphics/color.zig").ColorRgb555;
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

/// Options expected by `convertImageBitmap16Bpp`.
pub const ConvertImageBitmap16BppOptions = struct {
    /// Convert 32-bit truecolor inputs to 16-bit GBA color outputs.
    quantizer: ColorQuantizer,
    /// Optionally specify a sub-rectangle of the source image to convert.
    rect: ?RectU16 = null,
    /// If not set, then an empty input image will trigger an error.
    allow_empty: bool = false,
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

/// Returned by `convertImageBitmap16Bpp`.
pub const ConvertImageBitmap16BppOutput = struct {
    const Self = @This();

    /// Converted bitmap data.
    /// Pixels are represented in row-major order, i.e. the index for a given
    /// pixel coordinate can be computed as `i = x + (y * width)`.
    data: []ColorRgb555 align(4),
    /// Width of the converted image, in pixels.
    width: u16,
    /// Height of the converted image, in pixels.
    height: u16,

    pub fn getPixelColor(self: Self, x: u16, y: u16) ColorRgb555 {
        assert(x < self.width);
        assert(y < self.height);
        return self.data[x + (@as(usize, y) * self.width)];
    }
};

/// Errors that may be produced by `convertImageBitmap8Bpp` or
/// `convertImageBitmap16Bpp`.
const ConvertImageBitmapError = error{
    /// Received an invalid or non-existent image.
    InvalidImage,
    /// The image width and/or height was 0, and the "allow_empty"
    /// option was not used.
    EmptyImage,
    /// Received a sub-rectangle that isn't fully within the image bounds.
    InvalidRect,
};

pub const ConvertImageBitmap8BppError = ConvertImageBitmapError;
pub const ConvertImageBitmap16BppError = ConvertImageBitmapError;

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
        return ConvertImageBitmap8BppError.EmptyImage;
    }
    const rect: RectU16 = options.rect orelse image.getRect();
    if (!image.getRect().containsRect(rect)) {
        return ConvertImageBitmap8BppError.InvalidRect;
    }
    // Encode image data
    var data = try allocator.alloc(u8, @as(usize, rect.width) * @as(usize, rect.height));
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

/// This is a convenience wrapper around `convertImageBitmap16Bpp` which accepts
/// an image file path to read image data from.
pub fn convertImageBitmap16BppPath(
    allocator: std.mem.Allocator,
    image_path: []const u8,
    options: ConvertImageBitmap16BppOptions,
) !ConvertImageBitmap16BppOutput {
    var threaded: std.Io.Threaded = .init_single_threaded;
    defer threaded.deinit();
    var image = try Image.fromFilePath(allocator, threaded.io(), image_path);
    defer image.deinit(allocator);
    return convertImageBitmap16Bpp(allocator, image, options);
}

/// This is a convenience wrapper around `convertImageBitmap16Bpp` which accepts
/// both an image file path to read image data from and an output file path
/// to write the resulting data to.
pub fn convertSaveImageBitmap16BppPath(
    allocator: std.mem.Allocator,
    image_path: []const u8,
    output_path: []const u8,
    options: ConvertImageBitmap16BppOptions,
) !void {
    const pixels = try convertImageBitmap16BppPath(allocator, image_path, options);
    defer allocator.free(pixels.data);
    var threaded: std.Io.Threaded = .init_single_threaded;
    defer threaded.deinit();
    try std.Io.Dir.cwd().writeFile(threaded.io(), .{ .sub_path = output_path, .data = std.mem.sliceAsBytes(pixels.data) });
}

fn bitmapOptions(options: ConvertImageBitmap16BppOptions) bitmap.Options {
    return .{
        .allow_empty = options.allow_empty,
        .rect = if (options.rect) |r| .{ .x = r.x, .y = r.y, .width = r.width, .height = r.height } else null,
    };
}

/// Convert an arbitrary image to uncompressed bitmap data which may be
/// copied as-is into VRAM for display in video modes 3 and 5.
pub fn convertImageBitmap16Bpp(
    allocator: std.mem.Allocator,
    image: Image,
    options: ConvertImageBitmap16BppOptions,
) !ConvertImageBitmap16BppOutput {
    const data = try bitmap.encode(ColorRgb555, allocator, image.data, bitmapOptions(options), options.quantizer);
    const rect = options.rect orelse image.getRect();
    return .{ .data = data, .width = rect.width, .height = rect.height };
}

/// Convert an image as a build step.
pub const ConvertImageBitmap8BppStep = struct {
    pub const Options = struct {
        name: ?[]const u8 = null,
        image_path: []const u8,
        output_path: []const u8,
        options: ConvertImageBitmap8BppOptions,
    };

    step: std.Build.Step,
    image_path: []const u8,
    output_path: []const u8,
    options: ConvertImageBitmap8BppOptions,

    pub fn create(b: *std.Build, options: Options) *ConvertImageBitmap8BppStep {
        const step_name = options.name orelse b.fmt(
            "ConvertImageBitmap8BppStep {s} -> {s}",
            .{ options.image_path, options.output_path },
        );
        const convert_step = (b.allocator.create(ConvertImageBitmap8BppStep) catch @panic("OOM"));
        convert_step.* = .{
            .image_path = options.image_path,
            .output_path = options.output_path,
            .options = options.options,
            .step = std.Build.Step.init(.{
                .id = .custom,
                .owner = b,
                .makeFn = make,
                .name = step_name,
            }),
        };
        return convert_step;
    }

    fn make(
        step: *std.Build.Step,
        make_options: std.Build.Step.MakeOptions,
    ) !void {
        const self: *ConvertImageBitmap8BppStep = @fieldParentPtr("step", step);
        const node_name = step.owner.fmt(
            "Converting image tiles: {s} -> {s}",
            .{ self.image_path, self.output_path },
        );
        var node = make_options.progress_node.start(node_name, 1);
        defer node.end();

        var threaded: std.Io.Threaded = .init_single_threaded;
        defer threaded.deinit();
        try convertSaveImageBitmap8BppPath(
            step.owner.allocator,
            threaded.io(),
            self.image_path,
            self.output_path,
            self.options,
        );
    }
};

/// Convert an image as a build step.
pub const ConvertImageBitmap16BppStep = struct {
    pub const Options = struct {
        name: ?[]const u8 = null,
        image_path: []const u8,
        output_path: []const u8,
        options: ConvertImageBitmap16BppOptions,
    };

    pub fn create(b: *std.Build, tool: *std.Build.Step.Compile, options: Options) *std.Build.Step.UpdateSourceFiles {
        const export_step = b.addUpdateSourceFiles();
        export_step.step.name = options.name orelse b.fmt("Export bitmap {s}", .{options.output_path});
        if (options.options.quantizer.vtable.get != @import("color.zig").ColorQuantizerLinear.get) {
            const fail = b.addFail("bitmap-16bpp requires ColorQuantizerLinear. Use convertImageBitmap16Bpp for custom quantizers.");
            export_step.step.dependOn(&fail.step);
            return export_step;
        }
        const source: std.Build.LazyPath = if (std.fs.path.isAbsolute(options.image_path))
            .{ .cwd_relative = options.image_path }
        else
            b.path(options.image_path);
        const output = pack.addBitmap16Bpp(b, tool, source, bitmapOptions(options.options));
        export_step.addCopyFileToSource(output, options.output_path);
        return export_step;
    }
};

test "RGB555 bitmap crops are compact and match the SDK linear quantizer" {
    const allocator = std.testing.allocator;
    var pixels = [_]u8{
        0, 0, 0, 255, 255, 0, 0,   255, 0, 255, 0,   255,
        0, 0, 0, 255, 0,   0, 255, 255, 7, 128, 248, 255,
    };
    const source = Image{ .data = .{ .RGBA = .{
        .pixels = &pixels,
        .stride = 12,
        .rect = .init(0, 0, 3, 2),
    } } };
    const linear = @import("color.zig").ColorQuantizerLinear.init();
    const options = ConvertImageBitmap16BppOptions{
        .rect = .init(1, 0, 2, 2),
        .quantizer = linear.quantizer(),
    };
    const result = try convertImageBitmap16Bpp(allocator, source, options);
    defer allocator.free(result.data);
    try std.testing.expectEqual(4, result.data.len);
    try std.testing.expectEqual(ColorRgb555.blue, result.getPixelColor(0, 1));
    const packed_pixels = try bitmap.encode(u16, allocator, source.data, bitmapOptions(options), null);
    defer allocator.free(packed_pixels);
    try std.testing.expectEqualSlices(u8, &.{ 31, 0, 224, 3, 0, 124, 0, 126 }, std.mem.sliceAsBytes(packed_pixels));
    for (result.data, packed_pixels) |color, word| {
        try std.testing.expectEqual(@as(u16, @bitCast(color)), std.mem.littleToNative(u16, word));
    }
    var crop = bitmapOptions(options);
    crop.rect.?.x = 65535;
    try std.testing.expectError(error.InvalidRect, bitmap.encode(u16, allocator, source.data, crop, null));
    crop.rect.?.x = 0;
    crop.rect.?.width = 0;
    try std.testing.expectError(error.EmptyImage, bitmap.encode(u16, allocator, source.data, crop, null));
    crop.allow_empty = true;
    const empty = try bitmap.encode(u16, allocator, source.data, crop, null);
    defer allocator.free(empty);
    try std.testing.expectEqual(0, empty.len);
}
