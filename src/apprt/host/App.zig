const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const apprt = @import("../../apprt.zig");
const CoreApp = @import("../../App.zig");
const Config = @import("../../config.zig").Config;
const input = @import("../../input.zig");
const soundpkg = @import("../../sound.zig");
const sound_control = @import("../../sound/control.zig");
const Surface = @import("Surface.zig");
const MouseShape = @import("../../terminal/main.zig").MouseShape;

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
mouse_shape: MouseShape = .text,

/// Created with the first key event because it is slow to create.
keymap: ?Keymap = null,

/// Null when the host asked for silence or no device is usable.
sound: ?*soundpkg.Sound = null,
mute_state: sound_control.mute.State = .{},
mute_server: ?*sound_control.Server = null,

/// Takes ownership of config. self must not move afterwards.
pub fn init(self: *App, core_app: *CoreApp, config: Config, wake: ?Wakeup, with_sound: bool) void {
    self.* = .{ .core_app = core_app, .config = config, .wake = wake };
    if (!with_sound) return;
    self.mute_server = sound_control.start(&self.mute_state);
    self.sound = soundpkg.Sound.create(core_app.alloc, .{
        .volume = @floatCast(config.@"keyboard-sound-volume".value),
        .release = config.@"keyboard-sound-release",
        .variation = config.@"keyboard-sound-variation",
        .spatial = config.@"keyboard-sound-spatial",
        .enabled = config.@"keyboard-sound" != .off,
        .mute_state = &self.mute_state,
        // The macOS bell is an AIFF file that only the host can play.
        .bell = .{
            .enabled = builtin.os.tag == .linux and config.@"bell-features".audio,
            .volume = @floatCast(config.@"bell-audio-volume"),
        },
        .device = config.@"sound-device" orelse "",
    }) catch |err| unavailable: {
        log.warn("sound unavailable err={}", .{err});
        break :unavailable null;
    };
}

pub fn terminate(self: *App) void {
    sound_control.stop(self.mute_server);
    if (self.sound) |sound| sound.deinit();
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
        .ring_bell => {
            self.bells +%= 1;
            if (self.sound) |sound| sound.ringBell();
        },
        .mouse_shape => self.mouse_shape = value,
        // The host learns this from the snapshot and decides what to show.
        .show_child_exited => {},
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
