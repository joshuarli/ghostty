const std = @import("std");
const Allocator = std.mem.Allocator;
const posix = std.posix;
const wayland = @import("wayland");
const wl = wayland.client.wl;
const use_kbvm = @import("build_options").wayland_kbvm;
const Keymap = @import("keymap.zig").Keymap;
const input = @import("../../input.zig");
const keycodes = @import("../../input/keycodes.zig");
const keysyms = input.keysym;
const global = @import("../../global.zig");
const KeyRepeat = @import("key_repeat.zig").KeyRepeat;

const log = std.log.scoped(.wayland);

pub const SeatEvents = struct {
    key_fn: ?*const fn (ud: ?*anyopaque, event: input.KeyEvent) bool = null,
    key_ud: ?*anyopaque = null,
    mouse_button_fn: ?*const fn (ud: ?*anyopaque, action: input.MouseButtonState, button: input.MouseButton, mods: input.Mods) bool = null,
    mouse_button_ud: ?*anyopaque = null,
    scroll_fn: ?*const fn (ud: ?*anyopaque, xoff: f64, yoff: f64, mods: input.ScrollMods) void = null,
    scroll_ud: ?*anyopaque = null,
    cursor_fn: ?*const fn (ud: ?*anyopaque, x: f64, y: f64, mods: input.Mods) void = null,
    cursor_ud: ?*anyopaque = null,
    focus_fn: ?*const fn (ud: ?*anyopaque, focused: bool) void = null,
    focus_ud: ?*anyopaque = null,
};

pub const Seat = struct {
    alloc: Allocator,
    seat: *wl.Seat,
    keyboard: ?*wl.Keyboard = null,
    pointer: ?*wl.Pointer = null,
    events: SeatEvents,
    mods: input.Mods = .{},
    last_serial: u32 = 0,
    key_repeat: KeyRepeat = .{},

    keymap: ?Keymap = null,

    pointer_x: f64 = 0,
    pointer_y: f64 = 0,
    axis_h: f64 = 0,
    axis_v: f64 = 0,

    pub fn init(alloc: Allocator, seat: *wl.Seat, events: SeatEvents) !*Seat {
        const self = try alloc.create(Seat);
        self.* = .{
            .alloc = alloc,
            .seat = seat,
            .events = events,
        };
        seat.setListener(*Seat, onSeatEvent, self);
        return self;
    }

    pub fn deinit(self: *Seat) void {
        if (self.keyboard) |k| k.release();
        if (self.pointer) |p| p.release();
        if (self.keymap) |map| map.deinit();
        self.alloc.destroy(self);
    }

    pub fn repeatTimeoutMs(self: *const Seat) ?i32 {
        return self.key_repeat.timeoutMs(nowMs());
    }

    pub fn tickRepeat(self: *Seat) void {
        const keycode = self.key_repeat.due(nowMs()) orelse return;
        _ = self.emitKey(keycode, .repeat);
    }

    fn emitKey(self: *Seat, keycode: u32, action: input.Action) bool {
        const map = self.keymap orelse return false;
        const key = map.lookup(keycode);
        if (!key.valid) {
            self.clearKeymap();
            log.warn("key lookup failed, keyboard input disabled", .{});
            return false;
        }
        const unshifted = printable(key.unshifted);
        const text = printable(key.codepoint);
        var utf8_buf: [4]u8 = undefined;
        const utf8_len = if (text != 0) std.unicode.utf8Encode(text, &utf8_buf) catch 0 else 0;

        const physical: input.Key = for (keycodes.entries) |entry| {
            if (entry.native == keycode) break entry.key;
        } else .unidentified;

        const logical = keysyms.logical(physical, key.symbol, unshifted);
        if (use_kbvm and action != .repeat) {
            self.keymap.?.updateModifier(logical, action == .press, &self.mods);
        }
        const ev = input.KeyEvent{
            .action = action,
            .key = logical,
            .mods = self.mods,
            .consumed_mods = key.consumedMods(),
            .composing = false,
            .utf8 = utf8_buf[0..utf8_len],
            .unshifted_codepoint = unshifted,
        };
        if (self.events.key_fn) |f| _ = f(self.events.key_ud, ev);
        return key.repeats;
    }

    fn clearKeymap(self: *Seat) void {
        self.key_repeat.cancel();
        if (self.keymap) |map| map.deinit();
        self.keymap = null;
        self.mods = .{};
    }
};

fn onSeatEvent(seat: *wl.Seat, event: wl.Seat.Event, self: *Seat) void {
    switch (event) {
        .capabilities => |c| {
            if (c.capabilities.keyboard) {
                if (self.keyboard == null) {
                    const kb = seat.getKeyboard() catch |err| {
                        log.warn("getKeyboard failed err={}", .{err});
                        return;
                    };
                    kb.setListener(*Seat, onKeyboardEvent, self);
                    self.keyboard = kb;
                }
            } else if (self.keyboard) |k| {
                k.release();
                self.keyboard = null;
                self.clearKeymap();
            }
            if (c.capabilities.pointer) {
                if (self.pointer == null) {
                    const p = seat.getPointer() catch |err| {
                        log.warn("getPointer failed err={}", .{err});
                        return;
                    };
                    p.setListener(*Seat, onPointerEvent, self);
                    self.pointer = p;
                }
            } else if (self.pointer) |p| {
                p.release();
                self.pointer = null;
            }
        },
        .name => {},
    }
}

fn onKeyboardEvent(
    kb: *wl.Keyboard,
    event: wl.Keyboard.Event,
    self: *Seat,
) void {
    _ = kb;
    switch (event) {
        .keymap => |km| {
            self.clearKeymap();
            if (km.format != .xkb_v1) {
                _ = std.c.close(km.fd);
                return;
            }
            self.keymap = Keymap.read(km.fd, km.size) catch |err| {
                log.warn("keyboard input disabled err={}", .{err});
                return;
            };
        },
        .enter => |e| {
            self.last_serial = e.serial;
            if (self.events.focus_fn) |f| f(self.events.focus_ud, true);
        },
        .leave => |e| {
            self.last_serial = e.serial;
            self.key_repeat.cancel();
            if (use_kbvm) {
                if (self.keymap) |*map| map.held = .empty;
            }
            if (self.events.focus_fn) |f| f(self.events.focus_ud, false);
        },
        .key => |k| {
            self.last_serial = k.serial;
            const map = self.keymap orelse return;
            const keycode = std.math.add(u32, k.key, 8) catch return;
            const pressed = k.state == .pressed;
            if (!use_kbvm) self.mods = map.updateKey(keycode, pressed);
            const repeats = self.emitKey(keycode, if (pressed) .press else .release);
            if (!pressed) {
                self.key_repeat.release(keycode);
            } else if (repeats) {
                self.key_repeat.press(keycode, nowMs());
            }
        },
        .modifiers => |m| {
            self.last_serial = m.serial;
            if (self.keymap) |*map| {
                self.mods = map.modifiers(m.mods_depressed, m.mods_latched, m.mods_locked, m.group);
            }
        },
        .repeat_info => |r| self.key_repeat.configure(r.rate, r.delay),
    }
}

fn nowMs() i64 {
    return std.Io.Timestamp.now(global.io(), .awake).toMilliseconds();
}

/// The character that a keysym types. The encoders derive control characters
/// from the key and its modifiers, so those are not text.
fn printable(cp: u32) u21 {
    if (cp < 0x20 or (cp >= 0x7f and cp < 0xa0) or cp > 0x10ffff) return 0;
    return @intCast(cp);
}

fn onPointerEvent(
    ptr: *wl.Pointer,
    event: wl.Pointer.Event,
    self: *Seat,
) void {
    _ = ptr;
    switch (event) {
        .enter => |e| {
            self.last_serial = e.serial;
            self.pointer_x = e.surface_x.toDouble();
            self.pointer_y = e.surface_y.toDouble();
            if (self.events.cursor_fn) |f| f(self.events.cursor_ud, self.pointer_x, self.pointer_y, self.mods);
        },
        .leave => {},
        .motion => |m| {
            self.pointer_x = m.surface_x.toDouble();
            self.pointer_y = m.surface_y.toDouble();
            if (self.events.cursor_fn) |f| f(self.events.cursor_ud, self.pointer_x, self.pointer_y, self.mods);
        },
        .button => |b| {
            self.last_serial = b.serial;
            const btn: input.MouseButton = switch (b.button) {
                272 => .left,
                273 => .right,
                274 => .middle,
                275 => .eight,
                276 => .nine,
                else => return,
            };
            const action: input.MouseButtonState = if (b.state == .pressed) .press else .release;
            if (self.events.mouse_button_fn) |f| _ = f(self.events.mouse_button_ud, action, btn, self.mods);
        },
        .axis => |a| {
            const v = a.value.toDouble() / 15.0;
            if (a.axis == .vertical_scroll) {
                self.axis_v += v;
                if (@abs(self.axis_v) >= 1.0) {
                    const steps = @trunc(self.axis_v);
                    self.axis_v -= steps;
                    if (self.events.scroll_fn) |f| f(self.events.scroll_ud, 0, -steps, .{});
                }
            } else {
                self.axis_h += v;
                if (@abs(self.axis_h) >= 1.0) {
                    const steps = @trunc(self.axis_h);
                    self.axis_h -= steps;
                    if (self.events.scroll_fn) |f| f(self.events.scroll_ud, -steps, 0, .{});
                }
            }
        },
        .frame, .axis_source, .axis_stop, .axis_discrete, .axis_value120, .axis_relative_direction => {},
    }
}

test "keys follow the keymap" {
    const testing = std.testing;
    // Keycodes are those of Q, Escape and F1. The keymap types a, A and @ with
    // the first, and turns the others into b and Up.
    const text =
        \\xkb_keymap {
        \\  xkb_keycodes { <Q> = 24; <ESC> = 9; <F1> = 67; <LFSH> = 50; <RTSH> = 62; };
        \\  xkb_types {
        \\    virtual_modifiers LevelThree;
        \\    type "ONE_LEVEL" { modifiers = none; };
        \\    type "TEXT" {
        \\      modifiers = Shift+Mod5;
        \\      map[Shift] = 2;
        \\      map[Mod5] = 3;
        \\    };
        \\  };
        \\  xkb_compat { };
        \\  xkb_symbols {
        \\    key <Q> { type = "TEXT", [ a, A, at ], [ eacute, Eacute, EuroSign ], repeat = yes };
        \\    key <LFSH> { [ Shift_L ], actions[Group1] = [ SetMods(modifiers=Shift) ], repeat = no };
        \\    key <RTSH> { [ Shift_R ], actions[Group1] = [ SetMods(modifiers=Shift) ], repeat = no };
        \\    key <ESC> { type = "ONE_LEVEL", [ b ] };
        \\    key <F1> { type = "ONE_LEVEL", [ Up ], repeat = no };
        \\  };
        \\};
    ;
    const Recorder = struct {
        event: input.KeyEvent = .{},
        utf8: [4]u8 = undefined,

        fn onKey(ud: ?*anyopaque, event: input.KeyEvent) bool {
            const self: *@This() = @ptrCast(@alignCast(ud.?));
            self.event = event;
            @memcpy(self.utf8[0..event.utf8.len], event.utf8);
            self.event.utf8 = self.utf8[0..event.utf8.len];
            return true;
        }
    };
    var recorder: Recorder = .{};
    var seat: Seat = .{
        .alloc = testing.allocator,
        .seat = undefined,
        .events = .{ .key_fn = Recorder.onKey, .key_ud = &recorder },
    };
    defer seat.clearKeymap();
    const fd = try posix.memfd_create("keymap", 0);
    const bytes = text ++ "\x00";
    try testing.expectEqual(@as(isize, bytes.len), std.c.write(fd, bytes.ptr, bytes.len));
    seat.keymap = try Keymap.read(fd, bytes.len);

    const Case = struct { u32, u32, input.Key, []const u8, u21, input.Mods };
    for ([_]Case{
        .{ 24, 0, .key_q, "a", 'a', .{} },
        .{ 24, 1 << 0, .key_q, "A", 'a', .{ .shift = true } },
        .{ 24, 1 << 2, .key_q, "a", 'a', .{ .ctrl = true } },
        .{ 24, 1 << 3, .key_q, "a", 'a', .{ .alt = true } },
        .{ 24, 1 << 7, .key_q, "@", 'a', .{} },
        .{ 9, 0, .unidentified, "b", 'b', .{} },
        .{ 67, 1 << 2, .arrow_up, "", 0, .{ .ctrl = true } },
    }) |case| {
        const keycode, const mask, const key, const utf8, const unshifted, const mods = case;
        seat.mods = seat.keymap.?.modifiers(mask, 0, 0, 0);
        const repeats = seat.emitKey(keycode, .press);
        if (keycode != 9) try testing.expectEqual(keycode == 24, repeats);
        try testing.expectEqual(key, recorder.event.key);
        try testing.expectEqualStrings(utf8, recorder.event.utf8);
        try testing.expectEqual(unshifted, recorder.event.unshifted_codepoint);
        try testing.expectEqual(mods, recorder.event.mods);
        try testing.expectEqual(keycode == 24, recorder.event.consumed_mods.shift);
        try testing.expect(!recorder.event.consumed_mods.alt);
    }

    seat.mods = seat.keymap.?.modifiers(0, 0, 0, 0);
    for ([_]struct { u32, wl.Keyboard.KeyState, bool }{
        .{ 42, .pressed, true },
        .{ 54, .pressed, true },
        .{ 42, .released, true },
        .{ 54, .released, false },
    }) |transition| {
        onKeyboardEvent(undefined, .{ .key = .{
            .serial = 1,
            .time = 0,
            .key = transition[0],
            .state = transition[1],
        } }, &seat);
        try testing.expectEqual(transition[2], recorder.event.mods.shift);
    }

    seat.mods = seat.keymap.?.modifiers(0, 1, 1 << 2, 1);
    try testing.expect(seat.emitKey(24, .repeat));
    try testing.expectEqual(input.Action.repeat, recorder.event.action);
    try testing.expectEqualStrings("É", recorder.event.utf8);
    try testing.expectEqual(@as(u21, 'é'), recorder.event.unshifted_codepoint);
    try testing.expectEqual(input.Mods{ .shift = true, .ctrl = true }, recorder.event.mods);

    seat.key_repeat.configure(30, 500);
    seat.key_repeat.press(24, 0);
    const empty = try posix.memfd_create("invalid-keymap", 0);
    onKeyboardEvent(undefined, .{ .keymap = .{ .fd = empty, .format = .xkb_v1, .size = 0 } }, &seat);
    try testing.expect(seat.keymap == null);
    try testing.expect(seat.mods.empty());
    try testing.expect(seat.key_repeat.timeoutMs(500) == null);
}

test "linux xkb keycode maps to physical key" {
    const testing = std.testing;
    var found_a = false;
    for (keycodes.entries) |entry| {
        if (entry.key == .key_a) {
            found_a = true;
            try testing.expect(entry.native > 0);
            break;
        }
    }
    try testing.expect(found_a);
}
