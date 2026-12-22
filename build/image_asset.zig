//! High-level image assets for GBA projects.
//!
//! This module intentionally sits above the lower-level image converters. It
//! provides a convention-driven path for common assets while leaving the
//! converter APIs available to projects with custom pipelines.

const convert = @import("image_asset_convert.zig");
const std = @import("std");
const Image = @import("image_source.zig").Image;
const pack = @import("ziggba-pack.zig");
const ColorRgb555 = @import("../src/gba/graphics/color.zig").ColorRgb555;

/// A converted image and the generated module that exposes its runtime data.
pub const ImageAsset = struct {
    /// The module containing the typed image data. Add it to an executable
    /// module with `std.Build.Module.addImport`.
    module: *std.Build.Module,
    /// Generated tile data, or its transformed output when configured.
    tiles: std.Build.LazyPath,
    /// Generated palette data, or its transformed output when configured.
    palette: std.Build.LazyPath,
    /// Generated screenblock entries, or their transformed output when configured.
    map: ?std.Build.LazyPath = null,
    /// Generated Mode 4 pixels, or their transformed output when configured.
    pixels: ?std.Build.LazyPath = null,

    pub const Format = convert.Format;
    pub const Palette = convert.Palette;
    pub const Lz77Options = convert.Lz77Options;
    pub const OutputTransform = convert.OutputTransform;
    pub const OutputTransforms = convert.OutputTransforms;
    pub const SpriteSheet = convert.SpriteSheet;
    pub const TilemapOptions = convert.TilemapOptions;
    pub const MultiBankTilemap4BppOptions = convert.MultiBankTilemap4BppOptions;
    pub const Tilemap8BppOptions = convert.Tilemap8BppOptions;
    pub const AffineTilemap8BppOptions = convert.AffineTilemap8BppOptions;

    pub const Options = struct {
        /// Source image to convert. Zig tracks changes to this input and its options.
        source_file: std.Build.LazyPath,
        format: Format = .obj_tiles_4bpp,
        /// Palette handling for paletted formats.
        palette: Palette = .auto,
        /// Optional transforms applied to the generated binary outputs.
        transforms: OutputTransforms = .{},
        /// Optional sprite-frame grid. When omitted, the full image is one
        /// frame. Tiles remain in the source image's row-major tile order.
        sprite_sheet: ?SpriteSheet = null,
        /// Tilemap handling for `bg_tilemap_4bpp`.
        tilemap: TilemapOptions = .{},
        /// Tilemap handling for `bg_tilemap_4bpp_multi_bank`.
        multi_bank_tilemap_4bpp: MultiBankTilemap4BppOptions = .{},
        /// Tilemap handling for `bg_tilemap_8bpp`.
        tilemap_8bpp: Tilemap8BppOptions = .{},
        /// Tilemap handling for `affine_bg_tilemap_8bpp`.
        affine_tilemap_8bpp: AffineTilemap8BppOptions = .{},
    };

    /// Adds this asset as an import of `consumer_module`.
    ///
    /// `gba_module` should be the module used by the executable so generated
    /// asset types and game code share the same SDK instance.
    pub fn addImport(
        self: *ImageAsset,
        consumer_module: *std.Build.Module,
        import_name: []const u8,
        gba_module: *std.Build.Module,
    ) void {
        self.module.addImport("gba", gba_module);
        consumer_module.addImport(import_name, self.module);
    }

    /// Creates an image asset using the safe default palette policy: reserve
    /// index zero for transparency, extract all remaining colors exactly after
    /// RGB555 conversion, and fail if the image exceeds the target palette
    /// capacity.
    pub fn create(b: *std.Build, options: Options) *ImageAsset {
        return createWithImageInfo(b, options, null);
    }

    pub fn createWithTool(b: *std.Build, tool: *std.Build.Step.Compile, options: Options) *ImageAsset {
        return createAsset(b, tool, options, null);
    }

    /// Direct callers can supply their own dimension metadata.
    pub fn createWithImageInfo(b: *std.Build, options: Options, image_info: ?std.Build.LazyPath) *ImageAsset {
        for (b.available_deps) |dep| {
            if (std.mem.eql(u8, dep[0], "ziggba")) {
                return createAsset(b, b.dependency("ziggba", .{}).artifact("ziggba-pack"), options, image_info);
            }
        }
        return createAsset(b, pack.createExecutable(b, b.path(".")), options, image_info);
    }

    fn createAsset(b: *std.Build, tool: *std.Build.Step.Compile, options: Options, image_info: ?std.Build.LazyPath) *ImageAsset {
        const dir = pack.addImageAsset(b, tool, options.source_file, .{
            .format = options.format,
            .palette = options.palette,
            .transforms = options.transforms,
            .sprite_sheet = options.sprite_sheet,
            .tilemap = options.tilemap,
            .multi_bank_tilemap_4bpp = options.multi_bank_tilemap_4bpp,
            .tilemap_8bpp = options.tilemap_8bpp,
            .affine_tilemap_8bpp = options.affine_tilemap_8bpp,
        });
        const asset = b.allocator.create(ImageAsset) catch @panic("OOM");
        const pixels = if (options.format == .mode4_bitmap_8bpp)
            dir.path(b, convert.outputFileName("pixels.bin", options.transforms.pixels))
        else
            null;
        asset.* = .{
            .module = b.createModule(.{ .root_source_file = dir.path(b, "asset.zig") }),
            // Mode 4 calls its primary output `pixels`, but `tiles` historically
            // aliases that path for callers that inspect ImageAsset directly.
            .tiles = pixels orelse dir.path(b, convert.outputFileName("tiles.bin", options.transforms.tiles)),
            .palette = dir.path(b, convert.outputFileName("palette.bin", options.transforms.palette)),
            .map = switch (options.format) {
                .bg_tilemap_4bpp,
                .bg_tilemap_4bpp_multi_bank,
                .bg_tilemap_8bpp,
                .affine_bg_tilemap_8bpp,
                => dir.path(b, convert.outputFileName("map.bin", options.transforms.map)),
                else => null,
            },
            .pixels = pixels,
        };
        asset.module.addAnonymousImport("image_info", .{
            .root_source_file = image_info orelse dir.path(b, "image-info.zon"),
        });
        return asset;
    }
};

/// An exact shared palette for related Mode 4 frames.
///
/// Construct this from every frame that will share a Mode 4 palette, then
/// supply `getOpaqueColors()` through `ImageAsset.Palette.provided` for each
/// frame. This keeps palette indices stable across flips and animations.
pub const Mode4Palette = struct {
    colors: [256]ColorRgb555,
    color_count: usize,

    pub const Options = struct {
        /// All images that will use this palette. They must be available while
        /// `build.zig` is evaluated.
        source_files: []const std.Build.LazyPath,
    };

    pub fn create(b: *std.Build, options: Options) *Mode4Palette {
        if (options.source_files.len == 0) {
            @panic("Mode4Palette requires at least one source image");
        }
        var palette: [256]ColorRgb555 = @splat(.black);
        var count: usize = 1;
        var threaded: std.Io.Threaded = .init_single_threaded;
        defer threaded.deinit();

        for (options.source_files) |source_file| {
            const source_path = switch (source_file) {
                .generated => std.debug.panic(
                    "generated image inputs are not supported by Mode4Palette yet",
                    .{},
                ),
                .src_path => |src| src.owner.root.joinString(b.allocator, src.sub_path) catch @panic("OOM"),
                .dependency => |dep| dep.dependency.builder.root.joinString(b.allocator, dep.sub_path) catch @panic("OOM"),
                .cwd_relative => |path| path,
                .relative => |rel| switch (rel.base) {
                    .cwd => rel.sub_path,
                    else => @panic("Mode4Palette requires a source image"),
                },
            };
            b.dependOnFileContents(source_file);
            var source = Image.fromFilePath(b.allocator, threaded.io(), source_path) catch |err| {
                std.debug.panic("unable to load Mode 4 palette source '{s}': {s}", .{ source_path, @errorName(err) });
            };
            defer source.deinit(b.allocator);

            convert.appendImagePalette8Bpp(source, &palette, &count) catch |err| switch (err) {
                error.TooManyColors => std.debug.panic(
                    "Mode 4 palette sources need more than 255 opaque RGB555 colors",
                    .{},
                ),
                else => unreachable,
            };
        }

        const result = b.allocator.create(Mode4Palette) catch @panic("OOM");
        result.* = .{ .colors = palette, .color_count = count };
        return result;
    }

    /// Returns the opaque entries for use with `.palette = .{ .provided = ... }`.
    pub fn getOpaqueColors(self: *const Mode4Palette) []const ColorRgb555 {
        return self.colors[1..self.color_count];
    }
};

/// Collects generated assets into one Zig module.
///
/// Register all assets first, then call `addImport` once to expose them as
/// members of a single module in game code.
pub const AssetModule = struct {
    const Entry = struct {
        name: []const u8,
        asset: *ImageAsset,
    };

    b: *std.Build,
    consumer_module: *std.Build.Module,
    gba_module: *std.Build.Module,
    pack_tool: ?*std.Build.Step.Compile = null,
    entries: std.ArrayList(Entry) = .empty,
    module: ?*std.Build.Module = null,

    pub fn create(
        b: *std.Build,
        consumer_module: *std.Build.Module,
        gba_module: *std.Build.Module,
    ) *AssetModule {
        const assets = b.allocator.create(AssetModule) catch @panic("OOM");
        assets.* = .{
            .b = b,
            .consumer_module = consumer_module,
            .gba_module = gba_module,
        };
        return assets;
    }

    /// Adds a named image asset to this module.
    ///
    /// Names must be valid Zig identifiers because they become fields of the
    /// generated module, such as `assets.player`.
    pub fn addImage(self: *AssetModule, name: []const u8, options: ImageAsset.Options) *ImageAsset {
        if (self.module != null) {
            @panic("cannot add an asset after AssetModule.addImport");
        }
        if (!std.zig.isValidId(name)) {
            std.debug.panic("asset name '{s}' is not a valid Zig identifier", .{name});
        }
        for (self.entries.items) |entry| {
            if (std.mem.eql(u8, entry.name, name)) {
                std.debug.panic("asset module already contains an asset named '{s}'", .{name});
            }
        }

        const asset = if (self.pack_tool) |tool|
            ImageAsset.createWithTool(self.b, tool, options)
        else
            ImageAsset.create(self.b, options);
        self.entries.append(self.b.allocator, .{ .name = name, .asset = asset }) catch @panic("OOM");
        return asset;
    }

    /// Adds this aggregate module to the executable's root module.
    ///
    /// For example, `assets.addImport("assets")` makes the registered assets
    /// available to game code with `const assets = @import("assets");`.
    pub fn addImport(self: *AssetModule, import_name: []const u8) void {
        if (self.module) |module| {
            self.consumer_module.addImport(import_name, module);
            return;
        }

        var source: std.ArrayList(u8) = .empty;
        for (self.entries.items) |entry| {
            source.appendSlice(self.b.allocator, self.b.fmt(
                "pub const {s} = @import(\"{s}\");\n",
                .{ entry.name, entry.name },
            )) catch @panic("OOM");
        }
        if (self.entries.items.len == 0) {
            source.appendSlice(self.b.allocator, "// Empty asset module.\n") catch @panic("OOM");
        }

        const write_files = self.b.addWriteFiles();
        const module_path = write_files.add("assets.zig", source.items);
        const module = self.b.createModule(.{ .root_source_file = module_path });
        for (self.entries.items) |entry| {
            entry.asset.module.addImport("gba", self.gba_module);
            module.addImport(entry.name, entry.asset.module);
        }
        self.module = module;
        self.consumer_module.addImport(import_name, module);
    }
};
