//! Experimental build integration for the host-side asset processor.
const std = @import("std");

/// package_root belongs to ZigGBA, while b may belong to a consuming game.
pub fn createExecutable(b: *std.Build, package_root: std.Build.LazyPath) *std.Build.Step.Compile {
    const indexed_module = b.createModule(.{
        .root_source_file = package_root.path(b, "indexed.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    return b.addExecutable(.{
        .name = "ziggba-pack",
        .root_module = b.createModule(.{
            .root_source_file = package_root.path(b, "tools/ziggba-pack/main.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "indexed", .module = indexed_module }},
        }),
    });
}

/// Capture the image-info ZON as a cacheable generated file.
/// The image bytes, rather than just the path string, are tracked as input.
pub fn addImageInfo(b: *std.Build, tool: *std.Build.Step.Compile, source_file: std.Build.LazyPath) std.Build.LazyPath {
    const run = b.addRunArtifact(tool);
    run.addArgs(&.{ "image-info", "--input" });
    run.addFileArg(source_file);
    return run.captureStdOut(.{ .basename = "image-info.zon" });
}

/// One tracked input and one generated directory per asset. Serialize now
/// while caller-owned palette slices are still valid.
pub fn addImageAsset(b: *std.Build, tool: *std.Build.Step.Compile, source_file: std.Build.LazyPath, options: indexed.asset.Options) std.Build.LazyPath {
    const run = b.addRunArtifact(tool);
    run.addArgs(&.{ "image-asset", "--input" });
    run.addFileArg(source_file);
    run.addArg("--options");
    addZonArg(run, options);
    run.addArg("--output-dir");
    return run.addOutputDirectoryArg("image-asset");
}

pub fn addObjTiles4Bpp(b: *std.Build, tool: *std.Build.Step.Compile, source_file: std.Build.LazyPath) std.Build.LazyPath {
    return addImageAsset(b, tool, source_file, .{});
}

/// Track the sheet and the selected region independently (Latin shares a sheet).
pub fn addFont(b: *std.Build, tool: *std.Build.Step.Compile, source: std.Build.LazyPath, comptime charset: []const u8) std.Build.LazyPath {
    const run = b.addRunArtifact(tool);
    run.addArgs(&.{ "font", "--input" });
    run.addFileArg(source);
    run.addArgs(&.{ "--charset", charset, "--output" });
    return run.addOutputFileArg("font_" ++ charset ++ ".bin");
}

pub const BitmapOptions = @import("../tools/ziggba-pack/bitmap.zig").Options;

/// Convert a source image into a row-major, little-endian RGB555 bitmap.
pub fn addBitmap16Bpp(b: *std.Build, tool: *std.Build.Step.Compile, source: std.Build.LazyPath, options: BitmapOptions) std.Build.LazyPath {
    const run = b.addRunArtifact(tool);
    run.addArgs(&.{ "bitmap-16bpp", "--input" });
    run.addFileArg(source);
    run.addArg("--output");
    const output = run.addOutputFileArg("bitmap.bin");
    if (options.allow_empty) run.addArg("--allow-empty");
    if (options.rect) |r| {
        run.addArgs(&.{ "--rect", b.fmt("{d}", .{r.x}), b.fmt("{d}", .{r.y}), b.fmt("{d}", .{r.width}), b.fmt("{d}", .{r.height}) });
    }
    return output;
}

const indexed = @import("../indexed.zig");

fn addZonArg(run: *std.Build.Step.Run, value: anytype) void {
    var buffer: std.Io.Writer.Allocating = .init(run.step.owner.allocator);
    defer buffer.deinit();
    std.zon.stringify.serialize(value, .{ .whitespace = false, .emit_default_optional_fields = false }, &buffer.writer) catch @panic("OOM");
    run.addArg(buffer.written());
}

/// Images sharing a palette are encoded in registration order by one run.
/// Each input and its options participate in the cache key.
pub const IndexedImages = struct {
    run: *std.Build.Step.Run,
    dir: std.Build.LazyPath,
    palette: std.Build.LazyPath,
    count: usize = 0,

    pub const Output = struct {
        data: std.Build.LazyPath,
        map: ?std.Build.LazyPath,
    };

    pub fn create(b: *std.Build, tool: *std.Build.Step.Compile, config: indexed.Palette) *IndexedImages {
        const run = b.addRunArtifact(tool);
        run.addArgs(&.{ "indexed", "--output-dir" });
        const dir = run.addOutputDirectoryArg("indexed");
        addZonArg(run, config);
        const group = b.allocator.create(IndexedImages) catch @panic("OOM");
        group.* = .{ .run = run, .dir = dir, .palette = dir.path(b, "palette.bin") };
        return group;
    }

    pub fn add(self: *IndexedImages, source: std.Build.LazyPath, options: indexed.Options) Output {
        const b = self.run.step.owner;
        addZonArg(self.run, options);
        self.run.addFileArg(source);
        const i = self.count;
        self.count += 1;
        return .{
            .data = self.dir.path(b, b.fmt("{d}.bin", .{i})),
            .map = if (options.format == .tilemap4) self.dir.path(b, b.fmt("{d}.map", .{i})) else null,
        };
    }
};
