const std = @import("std");
const input = @import("../../input.zig");
const xkb = @import("xkbcommon");

pub const Keymap = if (@import("build_options").wayland_kbvm) Kbvm else Xkb;

const shift = 1 << 0;
const alt = 1 << 3;

const Key = extern struct {
    symbol: u32,
    codepoint: u32,
    unshifted: u32,
    consumed: u32,
    repeats: bool,
    valid: bool = true,

    pub fn consumedMods(self: Key) input.Mods {
        return .{ .shift = self.consumed & shift != 0, .alt = self.consumed & alt != 0 };
    }
};

const Kbvm = struct {
    table: *Table,
    mask: u32 = 0,
    group: u32 = 0,
    held: std.enums.EnumSet(input.Key) = .empty,

    const Table = opaque {};
    extern fn ghostty_keymap_read(fd: c_int, size: u32) ?*Table;
    extern fn ghostty_keymap_free(table: *Table) void;
    extern fn ghostty_keymap_lookup(table: *const Table, code: u32, group: u32, mask: u32) Key;

    /// Takes ownership of the keymap fd, including on failure.
    pub fn read(fd: c_int, size: u32) !Kbvm {
        return .{ .table = ghostty_keymap_read(fd, size) orelse return error.InvalidKeymap };
    }

    pub fn deinit(self: Kbvm) void {
        ghostty_keymap_free(self.table);
    }

    pub fn modifiers(self: *Kbvm, depressed: u32, latched: u32, locked: u32, group: u32) input.Mods {
        self.mask = depressed | latched | locked;
        self.group = group;
        return .{
            .shift = self.mask & shift != 0,
            .ctrl = self.mask & (1 << 2) != 0,
            .alt = self.mask & alt != 0,
            .super = self.mask & (1 << 6) != 0,
            .caps_lock = self.mask & (1 << 1) != 0,
            .num_lock = self.mask & (1 << 4) != 0,
        };
    }

    /// wl_keyboard.modifiers follows the key that changed it. The terminal
    /// protocol includes the new modifier state in that key's own event.
    pub fn updateModifier(self: *Kbvm, key: input.Key, pressed: bool, mods: *input.Mods) void {
        if (!key.modifier()) return;
        self.held.setPresent(key, pressed);
        switch (key) {
            .shift_left, .shift_right => mods.shift = self.held.contains(.shift_left) or self.held.contains(.shift_right),
            .control_left, .control_right => mods.ctrl = self.held.contains(.control_left) or self.held.contains(.control_right),
            .alt_left, .alt_right => mods.alt = self.held.contains(.alt_left) or self.held.contains(.alt_right),
            .meta_left, .meta_right => mods.super = self.held.contains(.meta_left) or self.held.contains(.meta_right),
            else => unreachable,
        }
    }

    pub fn lookup(self: Kbvm, code: u32) Key {
        return ghostty_keymap_lookup(self.table, code, self.group, self.mask);
    }
};

const Xkb = struct {
    map: *xkb.xkb_keymap,
    state: *xkb.xkb_state,

    /// Takes ownership of the keymap fd, including on failure.
    pub fn read(fd: c_int, size: u32) !Xkb {
        defer _ = std.c.close(fd);
        if (size == 0) return error.InvalidKeymap;
        const bytes = try std.posix.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
        defer std.posix.munmap(bytes);
        const ctx = xkb.xkb_context_new(xkb.XKB_CONTEXT_NO_FLAGS) orelse return error.XkbContextFailed;
        defer xkb.xkb_context_unref(ctx);
        const map = xkb.xkb_keymap_new_from_buffer(
            ctx,
            bytes.ptr,
            std.mem.indexOfScalar(u8, bytes, 0) orelse bytes.len,
            xkb.XKB_KEYMAP_FORMAT_TEXT_V1,
            xkb.XKB_KEYMAP_COMPILE_NO_FLAGS,
        ) orelse return error.InvalidKeymap;
        errdefer xkb.xkb_keymap_unref(map);
        const state = xkb.xkb_state_new(map) orelse return error.XkbStateFailed;
        return .{ .map = map, .state = state };
    }

    pub fn deinit(self: Xkb) void {
        xkb.xkb_state_unref(self.state);
        xkb.xkb_keymap_unref(self.map);
    }

    pub fn modifiers(self: Xkb, depressed: u32, latched: u32, locked: u32, group: u32) input.Mods {
        _ = xkb.xkb_state_update_mask(self.state, depressed, latched, locked, group, 0, 0);
        return self.mods();
    }

    pub fn updateKey(self: Xkb, code: u32, pressed: bool) input.Mods {
        _ = xkb.xkb_state_update_key(self.state, code, @intFromBool(pressed));
        return self.mods();
    }

    fn active(self: Xkb, name: [*:0]const u8) bool {
        return xkb.xkb_state_mod_name_is_active(self.state, name, xkb.XKB_STATE_MODS_EFFECTIVE) == 1;
    }

    fn mods(self: Xkb) input.Mods {
        return .{
            .shift = self.active(xkb.XKB_MOD_NAME_SHIFT),
            .ctrl = self.active(xkb.XKB_MOD_NAME_CTRL),
            .alt = self.active(xkb.XKB_MOD_NAME_ALT),
            .super = self.active(xkb.XKB_MOD_NAME_LOGO),
            .caps_lock = self.active("Caps_Lock"),
            .num_lock = self.active("Num_Lock"),
        };
    }

    pub fn lookup(self: Xkb, code: u32) Key {
        const sym = xkb.xkb_state_key_get_one_sym(self.state, code);
        const layout = xkb.xkb_state_key_get_layout(self.state, code);
        var syms: [*c]const xkb.xkb_keysym_t = null;
        const single = layout != xkb.XKB_LAYOUT_INVALID and
            xkb.xkb_keymap_key_get_syms_by_level(self.map, code, layout, 0, &syms) == 1;
        return .{
            .symbol = sym,
            .codepoint = xkb.xkb_keysym_to_utf32(sym),
            .unshifted = if (single) xkb.xkb_keysym_to_utf32(syms[0]) else 0,
            .consumed = xkb.xkb_state_key_get_consumed_mods(self.state, code),
            .repeats = xkb.xkb_keymap_key_repeats(self.map, code) != 0,
        };
    }
};
