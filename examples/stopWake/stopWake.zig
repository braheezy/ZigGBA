const gba = @import("gba");

export var header linksection(".gbaheader") = gba.Header.init("STOPWAKE", "ASWE", "00", 0);

pub export fn main() void {
    gba.display.ctrl.* = .initMode3(.{});
    const screen = gba.display.getMode3Surface().draw();
    screen.fill(.black);
    screen.text("A: Sleep", .init(.white), .{ .x = 8, .y = 32 });
    screen.text("L + R + Select: Wake", .init(.white), .{ .x = 8, .y = 48 });

    var keys: gba.input.BufferedKeysState = .{};
    while (true) {
        gba.display.naiveVSync();
        keys.poll();
        if (!keys.isJustPressed(.A)) continue;

        gba.power.sleep(.{ .wake_keys = &.{ .L, .R, .select }, .condition = .all });
        screen.text("Awake", .init(.green), .{ .x = 8, .y = 8 });
    }
}
