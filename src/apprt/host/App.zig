const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const apprt = @import("../../apprt.zig");
const CoreApp = @import("../../App.zig");
const Config = @import("../../config.zig").Config;
const input = @import("../../input.zig");
const Surface = @import("Surface.zig");

pub const App = @This();

const log = std.log.scoped(.host);

const Keymap = if (builtin.os.tag == .macos) input.Keymap else void;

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

/// Created with the first key event because it is slow to create.
keymap: ?Keymap = null,

/// Takes ownership of config.
pub fn init(self: *App, core_app: *CoreApp, config: Config, wake: ?Wakeup) void {
    self.* = .{ .core_app = core_app, .config = config, .wake = wake };
}

pub fn terminate(self: *App) void {
    if (Keymap != void) if (self.keymap) |*keymap| keymap.deinit();
    self.config.deinit();
}

pub fn wakeup(self: *App) void {
    const wake = self.wake orelse return;
    wake.func(wake.userdata);
}

/// Decides whether Option acts as Alt when the config leaves it open.
pub fn keyboardLayout(self: *App) input.KeyboardLayout {
    if (Keymap == void) return .unknown;
    if (self.keymap == null) self.keymap = Keymap.init() catch |err| {
        log.warn("keymap unavailable err={}", .{err});
        return .unknown;
    };
    var buf: [256]u8 = undefined;
    const id = self.keymap.?.sourceId(&buf) catch return .unknown;
    return input.KeyboardLayout.mapAppleId(id) orelse .unknown;
}

pub fn performAction(
    self: *App,
    target: apprt.Target,
    comptime action: apprt.Action.Key,
    value: apprt.Action.Value(action),
) !bool {
    switch (action) {
        .quit, .close_all_windows, .close_window => self.quit_requested = true,
        .render => self.wakeup(),
        .ring_bell => self.bells +%= 1,
        .set_title => switch (target) {
            .app => return false,
            .surface => |surface| surface.rt_surface.setTitle(value.title),
        },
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
