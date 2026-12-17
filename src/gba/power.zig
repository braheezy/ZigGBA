//! Blocking low-power helpers.
const gba = @import("gba.zig");

pub const SleepOptions = struct {
    wake_keys: []const gba.input.Key,
    condition: gba.input.InterruptControl.Condition = .any,

    fn wakeControl(self: SleepOptions) gba.input.InterruptControl {
        var control: gba.input.InterruptControl = .{ .interrupt = true, .condition = self.condition };
        for (self.wake_keys) |key| control.select(key);
        return control;
    }

    fn matches(self: SleepOptions, state: gba.input.KeysState) bool {
        for (self.wake_keys) |key| {
            switch (self.condition) {
                .any => if (state.isPressed(key)) return true,
                .all => if (!state.isPressed(key)) return false,
            }
        }
        return self.condition == .all;
    }
};

/// Blank the display and enter STOP until the selected keys wake the system.
/// Returns immediately for an empty key list or an already satisfied condition.
/// Consumes keypad IRQ requests and restores the prior display and IRQ settings.
/// Pause audio separately if needed.
pub fn sleep(options: SleepOptions) void {
    if (options.wake_keys.len == 0) return;
    const control = options.wakeControl();
    const irq = gba.interrupt;
    const master = irq.master.*;
    irq.master.enable = false;
    defer irq.master.* = master;

    const enabled = irq.enable.*;
    const keypad = gba.input.interrupt.*;
    const blank = gba.display.ctrl.force_blank;
    if (options.matches(gba.input.state.*)) return;

    gba.display.ctrl.force_blank = true;
    // IE selects the wake source. Keep IME off so a handler cannot consume
    // the keypad request between arming KEYCNT and entering STOP.
    irq.enable.* = .{ .keypad = true };
    gba.input.interrupt.* = .{};
    irq.irq_ack.* = .{ .keypad = true };
    gba.input.interrupt.* = control;
    if (!options.matches(gba.input.state.*)) gba.bios.stop();

    gba.input.interrupt.* = .{};
    irq.irq_ack.* = .{ .keypad = true };
    gba.input.interrupt.* = keypad;
    irq.enable.* = enabled;
    gba.display.ctrl.force_blank = blank;
}

test "wake keys select the requested buttons and match any or all" {
    const std = @import("std");
    var options = SleepOptions{ .wake_keys = &.{ .L, .R, .select } };
    const partial = gba.input.KeysState{ .button_l = .pressed, .button_r = .pressed };
    try std.testing.expect(options.matches(partial));
    try std.testing.expect(!options.matches(.{ .button_a = .pressed }));
    options.condition = .all;
    try std.testing.expect(!options.matches(partial));
    try std.testing.expect(options.matches(.{ .button_l = .pressed, .button_r = .pressed, .button_select = .pressed }));
    try std.testing.expectEqual(gba.input.InterruptControl{
        .button_l = .select,
        .button_r = .select,
        .button_select = .select,
        .interrupt = true,
        .condition = .all,
    }, options.wakeControl());
}
