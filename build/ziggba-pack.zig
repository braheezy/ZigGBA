//! Experimental build integration for the host-side asset processor.
const std = @import("std");

/// package_root belongs to ZigGBA, while b may belong to a consuming game.
pub fn createExecutable(b: *std.Build, package_root: std.Build.LazyPath) *std.Build.Step.Compile {
    const zpix = b.createModule(.{
        .root_source_file = package_root.path(b, "build/zpix/root.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    return b.addExecutable(.{
        .name = "ziggba-pack",
        .root_module = b.createModule(.{
            .root_source_file = package_root.path(b, "tools/ziggba-pack/main.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "zpix", .module = zpix }},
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

/// Generate the module and its embedded files in one cacheable run.
pub fn addObjTiles4Bpp(b: *std.Build, tool: *std.Build.Step.Compile, source_file: std.Build.LazyPath) std.Build.LazyPath {
    const run = b.addRunArtifact(tool);
    run.addArgs(&.{ "obj-tiles-4bpp", "--input" });
    run.addFileArg(source_file);
    run.addArg("--output-dir");
    return run.addOutputDirectoryArg("obj-tiles");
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
