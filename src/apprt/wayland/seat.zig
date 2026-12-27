const std = @import("std");
const Allocator = std.mem.Allocator;
const posix = std.posix;
const wayland = @import("wayland");
const wl = wayland.client.wl;
const xkbcommon = @import("xkbcommon");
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

    xkb_ctx: ?*xkbcommon.xkb_context = null,
    xkb_keymap: ?*xkbcommon.xkb_keymap = null,
    xkb_state: ?*xkbcommon.xkb_state = null,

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
        self.xkb_ctx = xkbcommon.xkb_context_new(xkbcommon.XKB_CONTEXT_NO_FLAGS);
        if (self.xkb_ctx == null) {
            alloc.destroy(self);
            return error.XkbContextFailed;
        }
        seat.setListener(*Seat, onSeatEvent, self);
        return self;
    }

    pub fn deinit(self: *Seat) void {
        if (self.keyboard) |k| k.release();
        if (self.pointer) |p| p.release();
        if (self.xkb_state) |s| xkbcommon.xkb_state_unref(s);
        if (self.xkb_keymap) |k| xkbcommon.xkb_keymap_unref(k);
        if (self.xkb_ctx) |c| xkbcommon.xkb_context_unref(c);
        self.alloc.destroy(self);
    }

    pub fn repeatTimeoutMs(self: *const Seat) ?i32 {
        return self.key_repeat.timeoutMs(nowMs());
    }

    pub fn tickRepeat(self: *Seat) void {
        const keycode = self.key_repeat.due(nowMs()) orelse return;
        self.emitKey(keycode, .repeat);
    }

    fn emitKey(self: *Seat, keycode: u32, action: input.Action) void {
        const state = self.xkb_state orelse return;
        const keysym = xkbcommon.xkb_state_key_get_one_sym(state, keycode);
        const unshifted = self.unshiftedCodepoint(keycode);
        const text = printable(keysym);
        var utf8_buf: [4]u8 = undefined;
        const utf8_len = if (text != 0) std.unicode.utf8Encode(text, &utf8_buf) catch 0 else 0;

        const physical: input.Key = for (keycodes.entries) |entry| {
            if (entry.native == keycode) break entry.key;
        } else .unidentified;

        const ev = input.KeyEvent{
            .action = action,
            .key = keysyms.logical(physical, keysym, unshifted),
            .mods = self.mods,
            .consumed_mods = .{
                .shift = self.consumed(keycode, xkbcommon.XKB_MOD_NAME_SHIFT),
                .alt = self.consumed(keycode, xkbcommon.XKB_MOD_NAME_ALT),
            },
            .composing = false,
            .utf8 = utf8_buf[0..utf8_len],
            .unshifted_codepoint = unshifted,
        };
        if (self.events.key_fn) |f| _ = f(self.events.key_ud, ev);
    }

    /// Whether the key considers the modifier, held or not, to choose its character.
    fn consumed(self: *const Seat, keycode: u32, name: [*:0]const u8) bool {
        const mod = xkbcommon.xkb_keymap_mod_get_index(self.xkb_keymap, name);
        return xkbcommon.xkb_state_mod_index_is_consumed(self.xkb_state, keycode, mod) == 1;
    }

    /// The character that the key types without modifiers, or zero.
    fn unshiftedCodepoint(self: *const Seat, keycode: u32) u21 {
        const keymap = self.xkb_keymap orelse return 0;
        const state = self.xkb_state orelse return 0;
        const layout = xkbcommon.xkb_state_key_get_layout(state, keycode);
        if (layout == xkbcommon.XKB_LAYOUT_INVALID) return 0;
        var syms: [*c]const xkbcommon.xkb_keysym_t = null;
        const len = xkbcommon.xkb_keymap_key_get_syms_by_level(keymap, keycode, layout, 0, &syms);
        return if (len == 1) printable(syms[0]) else 0;
    }

    fn updateMods(self: *Seat) void {
        var mods: input.Mods = .{};
        if (self.xkb_state) |st| {
            if (xkbcommon.xkb_state_mod_name_is_active(
                st,
                xkbcommon.XKB_MOD_NAME_SHIFT,
                xkbcommon.XKB_STATE_MODS_EFFECTIVE,
            ) == 1) mods.shift = true;
            if (xkbcommon.xkb_state_mod_name_is_active(
                st,
                xkbcommon.XKB_MOD_NAME_CTRL,
                xkbcommon.XKB_STATE_MODS_EFFECTIVE,
            ) == 1) mods.ctrl = true;
            if (xkbcommon.xkb_state_mod_name_is_active(
                st,
                xkbcommon.XKB_MOD_NAME_ALT,
                xkbcommon.XKB_STATE_MODS_EFFECTIVE,
            ) == 1) mods.alt = true;
            if (xkbcommon.xkb_state_mod_name_is_active(
                st,
                xkbcommon.XKB_MOD_NAME_LOGO,
                xkbcommon.XKB_STATE_MODS_EFFECTIVE,
            ) == 1) mods.super = true;
            if (xkbcommon.xkb_state_mod_name_is_active(
                st,
                "Caps_Lock",
                xkbcommon.XKB_STATE_MODS_EFFECTIVE,
            ) == 1) mods.caps_lock = true;
            if (xkbcommon.xkb_state_mod_name_is_active(
                st,
                "Num_Lock",
                xkbcommon.XKB_STATE_MODS_EFFECTIVE,
            ) == 1) mods.num_lock = true;
        }
        self.mods = mods;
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
            defer _ = std.c.close(km.fd);
            self.key_repeat.cancel();
            if (km.format != .xkb_v1) return;
            const map_str = posix.mmap(
                null,
                km.size,
                .{ .READ = true },
                .{ .TYPE = .PRIVATE },
                km.fd,
                0,
            ) catch |err| {
                log.warn("keymap mmap failed err={}", .{err});
                return;
            };
            defer posix.munmap(@alignCast(map_str));
            if (self.xkb_state) |s| xkbcommon.xkb_state_unref(s);
            self.xkb_state = null;
            if (self.xkb_keymap) |k| xkbcommon.xkb_keymap_unref(k);
            self.xkb_keymap = xkbcommon.xkb_keymap_new_from_string(
                self.xkb_ctx,
                map_str.ptr,
                xkbcommon.XKB_KEYMAP_FORMAT_TEXT_V1,
                xkbcommon.XKB_KEYMAP_COMPILE_NO_FLAGS,
            );
            if (self.xkb_keymap) |keymap| {
                self.xkb_state = xkbcommon.xkb_state_new(keymap);
            } else {
                log.err("compositor keymap failed to compile; keyboard input is disabled", .{});
            }
            self.updateMods();
        },
        .enter => |e| {
            self.last_serial = e.serial;
            if (self.events.focus_fn) |f| f(self.events.focus_ud, true);
        },
        .leave => |e| {
            self.last_serial = e.serial;
            self.key_repeat.cancel();
            if (self.events.focus_fn) |f| f(self.events.focus_ud, false);
        },
        .key => |k| {
            self.last_serial = k.serial;
            const state = self.xkb_state orelse return;
            const keycode = k.key + 8;
            const action: input.Action = if (k.state == .pressed) .press else .release;

            _ = xkbcommon.xkb_state_update_key(state, keycode, @intCast(@intFromEnum(k.state)));
            self.updateMods();
            self.emitKey(keycode, action);

            switch (action) {
                .press => if (self.xkb_keymap) |keymap| {
                    if (xkbcommon.xkb_keymap_key_repeats(keymap, keycode) != 0) {
                        self.key_repeat.press(keycode, nowMs());
                    }
                },
                else => self.key_repeat.release(keycode),
            }
        },
        .modifiers => |m| {
            self.last_serial = m.serial;
            if (self.xkb_state) |st| {
                _ = xkbcommon.xkb_state_update_mask(
                    st,
                    m.mods_depressed,
                    m.mods_latched,
                    m.mods_locked,
                    m.group,
                    0,
                    0,
                );
                self.updateMods();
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
fn printable(keysym: u32) u21 {
    const cp = xkbcommon.xkb_keysym_to_utf32(keysym);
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
    const ctx = xkbcommon.xkb_context_new(xkbcommon.XKB_CONTEXT_NO_DEFAULT_INCLUDES) orelse return error.XkbContextFailed;
    // Keycodes are those of Q, Escape and F1. The keymap types a, A and @ with
    // the first, and turns the others into b and Up.
    const text =
        \\xkb_keymap {
        \\  xkb_keycodes { <Q> = 24; <ESC> = 9; <F1> = 67; };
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
        \\    key <Q> { type = "TEXT", [ a, A, at ] };
        \\    key <ESC> { type = "ONE_LEVEL", [ b ] };
        \\    key <F1> { type = "ONE_LEVEL", [ Up ] };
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
        .xkb_ctx = ctx,
    };
    defer {
        if (seat.xkb_state) |s| xkbcommon.xkb_state_unref(s);
        if (seat.xkb_keymap) |k| xkbcommon.xkb_keymap_unref(k);
        xkbcommon.xkb_context_unref(ctx);
    }
    seat.xkb_keymap = xkbcommon.xkb_keymap_new_from_string(
        ctx,
        text,
        xkbcommon.XKB_KEYMAP_FORMAT_TEXT_V1,
        xkbcommon.XKB_KEYMAP_COMPILE_NO_FLAGS,
    ) orelse return error.XkbKeymapFailed;
    seat.xkb_state = xkbcommon.xkb_state_new(seat.xkb_keymap) orelse return error.XkbStateFailed;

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
        _ = xkbcommon.xkb_state_update_mask(seat.xkb_state, mask, 0, 0, 0, 0, 0);
        seat.updateMods();
        seat.emitKey(keycode, .press);
        try testing.expectEqual(key, recorder.event.key);
        try testing.expectEqualStrings(utf8, recorder.event.utf8);
        try testing.expectEqual(unshifted, recorder.event.unshifted_codepoint);
        try testing.expectEqual(mods, recorder.event.mods);
        try testing.expectEqual(keycode == 24, recorder.event.consumed_mods.shift);
        try testing.expect(!recorder.event.consumed_mods.alt);
    }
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
