const std = @import("std");
const Allocator = std.mem.Allocator;
const apprt = @import("../../apprt.zig");
const CoreApp = @import("../../App.zig");
const Config = @import("../../config.zig").Config;
const input = @import("../../input.zig");
const Surface = @import("Surface.zig");

pub const App = @This();

/// Called from any engine thread when the host should tick. It must only
/// signal the host's event loop and must not call back into the engine.
pub const Wakeup = struct {
    func: *const fn (?*anyopaque) callconv(.c) void,
    userdata: ?*anyopaque,
};

core_app: *CoreApp,
config: Config,
wake: ?Wakeup,

/// Total bells rung since creation.
bells: u64 = 0,
quit_requested: bool = false,

/// Takes ownership of config.
pub fn init(self: *App, core_app: *CoreApp, config: Config, wake: ?Wakeup) void {
    self.* = .{ .core_app = core_app, .config = config, .wake = wake };
}

pub fn terminate(self: *App) void {
    self.config.deinit();
}

pub fn wakeup(self: *App) void {
    const wake = self.wake orelse return;
    wake.func(wake.userdata);
}

pub fn keyboardLayout(_: *const App) input.KeyboardLayout {
    return .unknown;
}

pub fn performAction(
    self: *App,
    _: apprt.Target,
    comptime action: apprt.Action.Key,
    _: apprt.Action.Value(action),
) !bool {
    switch (action) {
        .quit, .close_all_windows, .close_window => self.quit_requested = true,
        .render => self.wakeup(),
        .ring_bell => self.bells +%= 1,
        else => return false,
    }
    return true;
}

pub fn performIpc(
    _: Allocator,
    _: apprt.ipc.Target,
    comptime action: apprt.ipc.Action.Key,
    _: apprt.ipc.Action.Value(action),
) !bool {
    return false;
}

pub fn redrawInspector(_: *App, _: *Surface) void {}
