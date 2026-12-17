//! Test root for SDK modules that import shared code from `src/gba`.

pub const bios_arctan2 = @import("test/bios_arctan2.zig");

test {
    _ = @import("bios/sound.zig");
    _ = bios_arctan2;
    _ = @import("power.zig");
    _ = @import("math/mod.zig");
    _ = @import("format.zig");
    _ = @import("display/vram.zig");
    _ = @import("display/object.zig");
    _ = @import("display/palette.zig");
}
