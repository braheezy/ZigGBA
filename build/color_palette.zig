const std = @import("std");

const ColorRgb555 = @import("../src/gba/graphics/color.zig").ColorRgb555;

/// Save palette data as a binary file at a given file path.
pub fn savePalette(
    io: std.Io,
    palette: []const ColorRgb555,
    output_path: []const u8,
) !void {
    var file = try std.Io.Dir.cwd().createFile(io, output_path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, std.mem.sliceAsBytes(palette));
}

/// Save a palette as a build step.
pub const SavePaletteStep = struct {
    pub const Options = struct {
        name: ?[]const u8 = null,
        palette: []const ColorRgb555,
        output_path: []const u8,
    };

    pub fn create(b: *std.Build, options: Options) *std.Build.Step.UpdateSourceFiles {
        const export_step = b.addUpdateSourceFiles();
        export_step.step.name = options.name orelse b.fmt("Export palette {s}", .{options.output_path});
        export_step.addCopyFileToSource(addPalette(b, options.palette), options.output_path);
        return export_step;
    }
};

/// Static palettes already contain the final colors. Snapshot them in the build cache.
pub fn addPalette(b: *std.Build, palette: []const ColorRgb555) std.Build.LazyPath {
    const bytes = b.allocator.alloc(u8, palette.len * 2) catch @panic("OOM");
    for (palette, 0..) |color, i| {
        std.mem.writeInt(u16, bytes[i * 2 ..][0..2], @bitCast(color), .little);
    }
    return b.addWriteFiles().add("palette.bin", bytes);
}
