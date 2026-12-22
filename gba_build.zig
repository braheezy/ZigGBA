const std = @import("std");

const font = @import("build/font.zig");
const image = @import("build/image.zig");
const audio = @import("build/audio.zig");
const indexed = @import("indexed.zig");
const pack = @import("build/ziggba-pack.zig");
pub const color = @import("build/color.zig");
// Import types from GBA runtime
const LoggerInterface = @import("src/gba/debug/mod.zig").LoggerInterface;
const CharsetFlags = font.CharsetFlags;

const gba_linker_script_path = "src/gba/gba.ld";
const gba_start_zig_file_path = "src/gba/start.zig";
const gba_lib_file_path = "src/gba/gba.zig";

const asm_file_paths = [_][]const u8{
    "src/gba/crt0.s",
    "src/gba/isr.s",
    "src/gba/math.s",
    "src/gba/mem.s",
};

/// Configures GBA targets, ROM artifacts, and build-time asset processing.
///
/// Create one with `GbaBuild.create` from a game's `build.zig`, then use
/// `addExecutable` to define each ROM.
pub const GbaBuild = struct {
    pub const CliOptions = struct {
        debug: bool = false,
        safe: bool = false,
        gdb: bool = false,
    };

    /// These build options control some aspects of how ZigGBA is compiled.
    pub const BuildOptions = struct {
        /// Enables the optional Maxmod audio runtime. This lazily fetches
        /// `maxmod-zig`; projects without audio do not download or link it.
        audio: ?AudioOptions = null,
        /// Choose default logger for use with `gba.debug.print` and
        /// `gba.debug.write`.
        default_logger: LoggerInterface = .mgba,
        /// Options relating to `gba.text`.
        /// Each charset flag, e.g. `charset_latin`, controls whether `gba.text`
        /// will embed font data for a certain subset of Unicode code points
        /// into the compiled ROM.
        text_charsets: CharsetFlags = .{},
        /// Stack buffer size used by `gba.text.print`.
        /// Can be adjusted via `-Dtext_print_stack_size`.
        text_print_stack_size: usize = 512,
    };

    /// Configuration for the optional Maxmod audio runtime.
    pub const AudioOptions = struct {
        /// Number of Maxmod mixing channels. More channels permit more
        /// simultaneous effects at the cost of IWRAM and CPU time.
        channels: u8 = 8,
    };

    /// `std.Target.Query` object for GBA thumb compilation target.
    pub const thumb_target_query = blk: {
        var target = std.Target.Query{
            .cpu_arch = std.Target.Cpu.Arch.thumb,
            .cpu_model = .{ .explicit = &std.Target.arm.cpu.arm7tdmi },
            .os_tag = .freestanding,
        };
        target.cpu_features_add.addFeature(@backingInt(std.Target.arm.Feature.thumb_mode));
        break :blk target;
    };

    b: *std.Build,
    ziggba_dep: ?*std.Build.Dependency,
    thumb_target: std.Build.ResolvedTarget,
    optimize_mode: std.lang.Optimize,
    gdb: bool,
    // Helpers take GbaBuild by value, so all copies share the same runs.
    pack_cache: *PackCache,

    const PackCache = struct {
        tool: ?*std.Build.Step.Compile = null,
        palettes: std.AutoHashMapUnmanaged(*anyopaque, *pack.IndexedImages) = .empty,
        fonts: [font.charsets.len]?std.Build.LazyPath = @splat(null),
    };

    pub fn create(b: *std.Build) *GbaBuild {
        const gba_b = b.allocator.create(GbaBuild) catch @panic("OOM");
        gba_b.* = GbaBuild.init(b);
        return gba_b;
    }

    pub fn init(b: *std.Build) GbaBuild {
        const pack_cache = b.allocator.create(PackCache) catch @panic("OOM");
        pack_cache.* = .{};
        const cli_options = GbaBuild.getCliOptions(b);
        var ziggba_dep: ?*std.Build.Dependency = null;
        for (b.available_deps) |dep| {
            if (std.mem.eql(u8, dep[0], "ziggba")) {
                ziggba_dep = b.dependency("ziggba", .{});
                break;
            }
        }
        var optimize_mode: std.lang.Optimize = .fast;
        if (cli_options.debug) {
            optimize_mode = .debug;
        } else if (cli_options.safe) {
            optimize_mode = .safe;
        }
        return .{
            .b = b,
            .ziggba_dep = ziggba_dep,
            .pack_cache = pack_cache,
            .thumb_target = b.resolveTargetQuery(GbaBuild.thumb_target_query),
            .optimize_mode = optimize_mode,
            .gdb = cli_options.gdb,
        };
    }

    /// Get the allocator belonging to the underling `std.Build` instance.
    pub fn allocator(self: GbaBuild) std.mem.Allocator {
        return self.b.allocator;
    }

    /// Get a path relative to the build directory.
    pub fn path(self: GbaBuild, sub_path: []const u8) std.Build.LazyPath {
        return self.b.path(sub_path);
    }

    fn sdkBuilder(self: GbaBuild) *std.Build {
        return if (self.ziggba_dep) |dep| dep.builder else self.b;
    }

    /// Get a path relative to the ZigGBA build directory.
    pub fn ziggbaPath(self: GbaBuild, sub_path: []const u8) std.Build.LazyPath {
        if (self.ziggba_dep) |dep| {
            return .{
                .dependency = .{
                    .dependency = dep,
                    .sub_path = sub_path,
                },
            };
        } else {
            return self.b.path(sub_path);
        }
    }

    /// Returns the shared host processor, for build setup that needs the artifact.
    pub fn getPackTool(self: GbaBuild) *std.Build.Step.Compile {
        if (self.pack_cache.tool) |tool| return tool;
        const tool = if (self.ziggba_dep) |dep|
            dep.artifact("ziggba-pack")
        else
            pack.createExecutable(self.b, self.ziggbaPath("."));
        self.pack_cache.tool = tool;
        return tool;
    }

    /// Inspect an image and return its dimensions as a generated ZON file.
    pub fn addImageInfo(self: *GbaBuild, source_file: std.Build.LazyPath) std.Build.LazyPath {
        return pack.addImageInfo(self.b, self.getPackTool(), source_file);
    }

    /// Get options passed via compiler arguments.
    /// - -Ddebug - Do a debug build, instead of an optimized release build.
    /// - -Dgdb - Output an ELF containing debug symbols.
    pub fn getCliOptions(b: *std.Build) CliOptions {
        return .{
            .debug = blk: {
                break :blk b.option(
                    bool,
                    "debug",
                    "Build the GBA ROM in debug mode instead of release mode.",
                ) orelse false;
            },
            .safe = blk: {
                break :blk b.option(
                    bool,
                    "safe",
                    "Build the GBA ROM in ReleaseSafe mode instead of ReleaseFast.",
                ) orelse false;
            },
            .gdb = blk: {
                break :blk b.option(
                    bool,
                    "gdb",
                    "Generate an ELF file with debug symbols alongside the GBA ROM.",
                ) orelse false;
            },
        };
    }

    /// Get an `std.Build.Step.Options` object corresponding to some given
    /// `BuildOptions`.
    fn getBuildOptions(
        b: *std.Build,
        build_options: BuildOptions,
    ) *std.Build.Step.Options {
        const b_options = b.addOptions();
        b_options.addOption(LoggerInterface, "default_logger", build_options.default_logger);
        b_options.addOption(CharsetFlags, "text_charsets", build_options.text_charsets);
        b_options.addOption(usize, "text_print_stack_size", build_options.text_print_stack_size);
        b_options.addOption(bool, "audio_enabled", build_options.audio != null);
        return b_options;
    }

    fn getFont(self: GbaBuild, comptime index: usize) std.Build.LazyPath {
        if (self.pack_cache.fonts[index]) |cached| return cached;
        const charset = comptime font.charsets[index];
        const source = self.ziggbaPath("assets/font_" ++ charset.image_name ++ ".png");
        const output = pack.addFont(self.b, self.getPackTool(), source, charset.name);
        self.pack_cache.fonts[index] = output;
        return output;
    }

    /// Add font-related imports to a module.
    /// These files contain glyph data bitmaps used by `gba.text`.
    pub fn addFontImports(
        self: GbaBuild,
        module: *std.Build.Module,
        build_options: BuildOptions,
    ) void {
        inline for (font.charsets, 0..) |charset, i| {
            if (@field(build_options.text_charsets, charset.name)) {
                module.addAnonymousImport(
                    "ziggba_font_" ++ charset.name ++ ".bin",
                    .{ .root_source_file = self.getFont(i) },
                );
            }
        }
    }

    /// Add `ziggba_build_options` import to a module.
    pub fn addBuildOptions(
        self: GbaBuild,
        module: *std.Build.Module,
        build_options: BuildOptions,
    ) void {
        const b_options = GbaBuild.getBuildOptions(self.b, build_options);
        module.addOptions("ziggba_build_options", b_options);
    }

    /// Add a build step to compile a module.
    pub fn addModule(
        self: GbaBuild,
        name: []const u8,
        root_source_file: std.Build.LazyPath,
        build_options: BuildOptions,
    ) *std.Build.Module {
        const module = self.b.addModule(name, .{
            .target = self.thumb_target,
            .optimize = self.optimize_mode,
            .root_source_file = root_source_file,
        });
        self.addFontImports(module, build_options);
        self.addBuildOptions(module, build_options);
        return module;
    }

    /// Add a build step to compile a static library.
    pub fn addStaticLibrary(
        self: GbaBuild,
        library_name: []const u8,
        root_module: *std.Build.Module,
        build_options: BuildOptions,
    ) *std.Build.Step.Compile {
        const lib = self.b.addLibrary(.{
            .linkage = .static,
            .name = library_name,
            .root_module = root_module,
        });
        lib.setLinkerScript(self.ziggbaPath(gba_linker_script_path));
        self.addFontImports(lib.root_module, build_options);
        self.addBuildOptions(lib.root_module, build_options);
        return lib;
    }

    pub fn addObject(
        self: GbaBuild,
        object_name: []const u8,
        root_source_file: std.Build.LazyPath,
        build_options: BuildOptions,
    ) *std.Build.Step.Compile {
        const object = self.b.addObject(.{
            .name = object_name,
            .root_module = self.b.createModule(.{
                .root_source_file = root_source_file,
                .target = self.thumb_target,
                .optimize = self.optimize_mode,
            }),
        });
        self.addFontImports(object.root_module, build_options);
        self.addBuildOptions(object.root_module, build_options);
        return object;
    }

    pub const ExecutableOptions = struct {
        /// Additional build step that installs this ROM and its optional debug ELF.
        install_step: ?*std.Build.Step = null,
        name: []const u8,
        root_source_file: std.Build.LazyPath,
        build_options: BuildOptions = .{},
    };

    /// Add a build step to compile an executable, i.e. a GBA ROM.
    pub fn addExecutable(
        self: *GbaBuild,
        options: ExecutableOptions,
    ) *GbaExecutable {
        const exe_module = self.b.createModule(.{
            .target = self.thumb_target,
            .optimize = self.optimize_mode,
            .root_source_file = options.root_source_file,
        });
        const exe = self.b.addExecutable(.{
            .name = options.name,
            .root_module = exe_module,
        });
        self.addFontImports(exe_module, options.build_options);
        self.addBuildOptions(exe_module, options.build_options);
        self.b.default_step.dependOn(&exe.step);
        // Zig entry point and startup routine
        exe_module.addObject(self.addObject(
            "gba_start",
            self.ziggbaPath(gba_start_zig_file_path),
            options.build_options,
        ));
        // ZigGBA as a static library
        const gba_module = self.b.createModule(.{
            .target = self.thumb_target,
            .optimize = self.optimize_mode,
            .root_source_file = self.ziggbaPath(gba_lib_file_path),
        });
        if (options.build_options.audio) |audio_options| {
            if (audio.addMaxmodRuntime(self.sdkBuilder(), gba_module, audio_options.channels)) |maxmod_module| {
                // Advanced games may still use Maxmod's lower-level controls.
                exe_module.addImport("maxmod", maxmod_module);
            }
        }
        exe_module.linkLibrary(self.addStaticLibrary(
            "ziggba",
            gba_module,
            options.build_options,
        ));
        exe_module.addImport("gba", gba_module);
        // Linker script
        exe.setLinkerScript(self.ziggbaPath(gba_linker_script_path));
        // Assembly modules
        for (asm_file_paths) |asm_path| {
            exe_module.addAssemblyFile(self.ziggbaPath(asm_path));
        }
        // Generate GBA ROM
        const gba_file = self.b.fmt("{s}.gba", .{options.name});
        const raw_objcopy = exe.addObjCopy(.{
            .basename = self.b.fmt("{s}.bin", .{options.name}),
            .format = .binary,
        });
        const raw_gba = raw_objcopy.getOutput();

        // Strip padding from the binary
        // Search for Nintendo logo + branch instruction pattern at ROM start (more unique than just branch)
        const strip_padding = self.b.addSystemCommand(&.{
            "python3",
            "-c",
            "import sys; data = open(sys.argv[1], 'rb').read(); logo_start = data.find(b'\\x24\\xff\\xae\\x51\\x69\\x9a\\xa2\\x21'); idx = max(0, logo_start - 4) if logo_start > 0 else 0; open(sys.argv[2], 'wb').write(data[idx:])",
        });
        strip_padding.addFileArg(raw_gba);
        const gba_output = strip_padding.addOutputFileArg(gba_file);

        const install_bin_step = self.b.addInstallFile(gba_output, gba_file);
        self.b.default_step.dependOn(&install_bin_step.step);
        if (options.install_step) |step| step.dependOn(&install_bin_step.step);
        // Optionally generate ELF file with debug symbols
        if (self.gdb) {
            const install_elf_step = self.b.addInstallArtifact(exe, .{
                // Give the installed ELF an explicit extension b/c Zig's freestanding output has none.
                .dest_sub_path = self.b.fmt("{s}.elf", .{options.name}),
            });
            self.b.getInstallStep().dependOn(&install_elf_step.step);
            if (options.install_step) |step| step.dependOn(&install_elf_step.step);
        }
        // Fin
        return .create(self, exe, gba_module);
    }

    /// Add a build step for building font data for `gba.text`, converting
    /// PNG images to bitmap data in a compact binary format.
    pub fn addBuildFontsStep(
        self: *GbaBuild,
    ) *font.BuildFontsStep {
        const files = self.b.addWriteFiles();
        inline for (font.charsets, 0..) |charset, i| {
            _ = files.addCopyFile(self.getFont(i), "font_" ++ charset.name ++ ".bin");
        }
        return files;
    }

    /// Converts a common image asset with safe target-specific defaults.
    ///
    /// Unlike the lower-level conversion steps, this returns a module-backed
    /// asset. Call `ImageAsset.addImport` to add it to a consumer module, or
    /// use `GbaExecutable.addImage` to do so automatically.
    pub fn addImage(
        self: *GbaBuild,
        options: image.ImageAsset.Options,
    ) *image.ImageAsset {
        return image.ImageAsset.createWithTool(self.b, self.getPackTool(), options);
    }

    /// Builds an exact shared palette for related Mode 4 frames.
    pub fn addMode4Palette(
        self: *GbaBuild,
        options: image.Mode4Palette.Options,
    ) *image.Mode4Palette {
        return image.Mode4Palette.create(self.b, options);
    }

    /// Create a group of indexed images with one shared RGB555 palette.
    /// Add images in the order in which colors should be discovered.
    pub fn addIndexedImages(self: GbaBuild, config: indexed.Palette) *pack.IndexedImages {
        return pack.IndexedImages.create(self.b, self.getPackTool(), config);
    }

    // Legacy exports identify a shared palette by the palettizer instance.
    // Snapshot its initial colors only once, even if the palette export is added first.
    fn indexedGroup(self: GbaBuild, pal: color.Palettizer, export_step: *std.Build.Step) ?*pack.IndexedImages {
        if (pal.strategy == .custom) {
            export_step.dependOn(&self.b.addFail("Indexed exports require PalettizerNaive or PalettizerNearest").step);
            return null;
        }
        const entry = self.pack_cache.palettes.getOrPut(self.allocator(), pal.context) catch @panic("OOM");
        if (entry.found_existing) return entry.value_ptr.*;
        const initial = pal.getPalette();
        const colors = self.allocator().alloc(u32, initial.len) catch @panic("OOM");
        for (initial, colors) |src, *dest| dest.* = src.toIntArgb();
        const limit = if (pal.strategy == .naive) pal.strategy.naive else initial.len;
        const group = self.addIndexedImages(.{
            .limit = std.math.cast(u16, limit) orelse 0,
            .colors = colors,
            .nearest = pal.strategy == .nearest,
        });
        entry.value_ptr.* = group;
        return group;
    }

    fn exportIndexed(self: GbaBuild, options: anytype, comptime format: indexed.Options.Format) *std.Build.Step.UpdateSourceFiles {
        const export_step = self.b.addUpdateSourceFiles();
        if (options.name) |name| export_step.step.name = name;
        const opts = options.options;
        const group = self.indexedGroup(opts.palettizer, &export_step.step) orelse return export_step;
        const source: std.Build.LazyPath = if (std.fs.path.isAbsolute(options.image_path))
            self.b.graph.cwdRelativePath(options.image_path)
        else
            self.b.path(options.image_path);
        var request = indexed.Options{ .format = format, .allow_empty = opts.allow_empty };
        switch (format) {
            .bitmap8 => {
                request.rect = opts.rect;
                request.compress_lz77 = opts.compress_lz77;
            },
            .tilemap4 => {
                request.palette = opts.palette;
                request.dedupe = opts.dedupe;
                request.dedupe_flips = opts.dedupe_flips;
            },
            .tiles4, .tiles8 => {},
        }
        const output = group.add(source, request);
        if (format == .tilemap4) {
            export_step.addCopyFileToSource(output.data, options.tiles_output_path);
            export_step.addCopyFileToSource(output.map.?, options.map_output_path);
        } else {
            export_step.addCopyFileToSource(output.data, options.output_path);
        }
        return export_step;
    }

    pub fn addConvertImageTiles4BppStep(
        self: GbaBuild,
        options: image.ConvertImageTiles4BppStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        return self.exportIndexed(options, .tiles4);
    }

    pub fn addConvertImageTiles8BppStep(
        self: GbaBuild,
        options: image.ConvertImageTiles8BppStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        return self.exportIndexed(options, .tiles8);
    }

    pub fn addConvertImageTilemap4BppStep(
        self: GbaBuild,
        options: image.ConvertImageTilemap4BppStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        return self.exportIndexed(options, .tilemap4);
    }

    pub fn addConvertImageBitmap8BppStep(
        self: GbaBuild,
        options: image.ConvertImageBitmap8BppStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        return self.exportIndexed(options, .bitmap8);
    }

    /// Generate a direct-color bitmap for modes 3 and 5 using linear RGB555 conversion.
    pub fn addBitmap16Bpp(self: GbaBuild, source: std.Build.LazyPath, options: pack.BitmapOptions) std.Build.LazyPath {
        return pack.addBitmap16Bpp(self.b, self.getPackTool(), source, options);
    }

    /// Generate a palette from colors known when configuring the build.
    pub fn addPalette(self: GbaBuild, palette: []const color.ColorRgb555) std.Build.LazyPath {
        return @import("build/color_palette.zig").addPalette(self.b, palette);
    }

    /// Export a linear bitmap to an explicit path. Prefer addBitmap16Bpp for embedding.
    pub fn addConvertImageBitmap16BppStep(
        self: GbaBuild,
        options: image.ConvertImageBitmap16BppStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        return image.ConvertImageBitmap16BppStep.create(self.b, self.getPackTool(), options);
    }

    pub fn addSavePaletteStep(
        self: GbaBuild,
        options: color.SavePaletteStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        return color.SavePaletteStep.create(self.b, options);
    }

    pub fn addSaveQuantizedPalettizerPaletteStep(
        self: GbaBuild,
        options: color.SaveQuantizedPalettizerPaletteStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        const export_step = self.b.addUpdateSourceFiles();
        if (options.name) |name| export_step.step.name = name;
        if (options.quantizer) |q| {
            if (q.vtable.get != color.ColorQuantizerLinear.get) {
                export_step.step.dependOn(&self.b.addFail("Indexed exports require ColorQuantizerLinear").step);
                return export_step;
            }
        }
        const group = self.indexedGroup(options.palettizer, &export_step.step) orelse return export_step;
        export_step.addCopyFileToSource(group.palette, options.output_path);
        return export_step;
    }
};

/// A GBA ROM build target created by `GbaBuild.addExecutable`.
pub const GbaExecutable = struct {
    b: *GbaBuild,
    step: *std.Build.Step.Compile,
    /// The GBA library module used by this executable. Use this to share
    /// the gba import with other modules that need it.
    gba_module: *std.Build.Module,

    pub fn init(b: *GbaBuild, step: *std.Build.Step.Compile, gba_module: *std.Build.Module) GbaExecutable {
        return .{ .b = b, .step = step, .gba_module = gba_module };
    }

    pub fn create(b: *GbaBuild, step: *std.Build.Step.Compile, gba_module: *std.Build.Module) *GbaExecutable {
        const exe = b.allocator().create(GbaExecutable) catch @panic("OOM");
        exe.* = .init(b, step, gba_module);
        return exe;
    }

    pub fn getOwner(self: GbaExecutable) *std.Build {
        return self.step.step.owner;
    }

    /// Adds an image asset module to this executable.
    pub fn addImage(
        self: *GbaExecutable,
        import_name: []const u8,
        options: image.ImageAsset.Options,
    ) *image.ImageAsset {
        const asset = self.b.addImage(options);
        asset.addImport(self.step.root_module, import_name, self.gba_module);
        return asset;
    }

    /// Builds an exact shared palette for related Mode 4 frames.
    pub fn addMode4Palette(
        self: *GbaExecutable,
        options: image.Mode4Palette.Options,
    ) *image.Mode4Palette {
        return image.Mode4Palette.create(self.getOwner(), options);
    }

    /// Creates a module that aggregates generated image assets.
    ///
    /// Add assets with `AssetModule.addImage`, then call
    /// `AssetModule.addImport` once to make them available under one import.
    pub fn createAssetModule(self: *GbaExecutable) *image.AssetModule {
        const assets = image.AssetModule.create(self.getOwner(), self.step.root_module, self.gba_module);
        assets.pack_tool = self.b.getPackTool();
        return assets;
    }

    /// Creates an aggregate Maxmod soundbank. Audio must be enabled with
    /// `.build_options = .{ .audio = .{} }` when this executable is added.
    pub fn createAudioAssetModule(self: *GbaExecutable) *audio.AssetModule {
        return audio.AssetModule.create(self.b.sdkBuilder(), self.step.root_module, self.gba_module);
    }

    pub fn dependOn(self: *GbaExecutable, step: *std.Build.Step) void {
        self.step.step.dependOn(step);
    }

    /// Add a step that the executable depends on.
    pub fn addBuildFontsStep(
        self: *GbaExecutable,
    ) *font.BuildFontsStep {
        const step = self.b.addBuildFontsStep();
        self.dependOn(&step.step);
        return step;
    }

    /// Add a step that the executable depends on.
    pub fn addConvertImageTiles4BppStep(
        self: *GbaExecutable,
        options: image.ConvertImageTiles4BppStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        const step = self.b.addConvertImageTiles4BppStep(options);
        self.dependOn(&step.step);
        return step;
    }

    /// Add a step that the executable depends on.
    pub fn addConvertImageTiles8BppStep(
        self: *GbaExecutable,
        options: image.ConvertImageTiles8BppStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        const step = self.b.addConvertImageTiles8BppStep(options);
        self.dependOn(&step.step);
        return step;
    }

    /// Add a step that the executable depends on.
    pub fn addConvertImageTilemap4BppStep(
        self: *GbaExecutable,
        options: image.ConvertImageTilemap4BppStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        const step = self.b.addConvertImageTilemap4BppStep(options);
        self.dependOn(&step.step);
        return step;
    }

    /// Add a step that the executable depends on.
    pub fn addConvertImageBitmap8BppStep(
        self: *GbaExecutable,
        options: image.ConvertImageBitmap8BppStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        const step = self.b.addConvertImageBitmap8BppStep(options);
        self.dependOn(&step.step);
        return step;
    }

    /// Add a step that the executable depends on.
    pub fn addConvertImageBitmap16BppStep(
        self: *GbaExecutable,
        options: image.ConvertImageBitmap16BppStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        const step = self.b.addConvertImageBitmap16BppStep(options);
        self.dependOn(&step.step);
        return step;
    }

    /// Add a step that the executable depends on.
    pub fn addSavePaletteStep(
        self: *GbaExecutable,
        options: color.SavePaletteStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        const step = self.b.addSavePaletteStep(options);
        self.dependOn(&step.step);
        return step;
    }

    /// Add a step that the executable depends on.
    pub fn addSaveQuantizedPalettizerPaletteStep(
        self: *GbaExecutable,
        options: color.SaveQuantizedPalettizerPaletteStep.Options,
    ) *std.Build.Step.UpdateSourceFiles {
        const step = self.b.addSaveQuantizedPalettizerPaletteStep(options);
        self.dependOn(&step.step);
        return step;
    }
};
