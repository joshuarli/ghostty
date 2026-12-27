//! Which key an XKB keymap makes of a physical key.

const std = @import("std");
const Key = @import("key.zig").Key;

/// Keysyms from X11/keysymdef.h whose key the encoders must know. Keys that
/// type characters are known by their position and their text instead.
const keys = [_]struct { u32, Key }{
    .{ 0x0020, .space },
    .{ 0xff08, .backspace },
    .{ 0xff09, .tab },
    .{ 0xfe20, .tab }, // ISO_Left_Tab
    .{ 0xff0d, .enter },
    .{ 0xff13, .pause },
    .{ 0xff14, .scroll_lock },
    .{ 0xff1b, .escape },
    .{ 0xff50, .home },
    .{ 0xff51, .arrow_left },
    .{ 0xff52, .arrow_up },
    .{ 0xff53, .arrow_right },
    .{ 0xff54, .arrow_down },
    .{ 0xff55, .page_up },
    .{ 0xff56, .page_down },
    .{ 0xff57, .end },
    .{ 0xff61, .print_screen },
    .{ 0xff63, .insert },
    .{ 0xff67, .context_menu },
    .{ 0xff7f, .num_lock },
    .{ 0xff8d, .numpad_enter },
    .{ 0xff95, .numpad_home },
    .{ 0xff96, .numpad_left },
    .{ 0xff97, .numpad_up },
    .{ 0xff98, .numpad_right },
    .{ 0xff99, .numpad_down },
    .{ 0xff9a, .numpad_page_up },
    .{ 0xff9b, .numpad_page_down },
    .{ 0xff9c, .numpad_end },
    .{ 0xff9d, .numpad_begin },
    .{ 0xff9e, .numpad_insert },
    .{ 0xff9f, .numpad_delete },
    .{ 0xffaa, .numpad_multiply },
    .{ 0xffab, .numpad_add },
    .{ 0xffac, .numpad_separator },
    .{ 0xffad, .numpad_subtract },
    .{ 0xffae, .numpad_decimal },
    .{ 0xffaf, .numpad_divide },
    .{ 0xffbd, .numpad_equal },
    .{ 0xffe1, .shift_left },
    .{ 0xffe2, .shift_right },
    .{ 0xffe3, .control_left },
    .{ 0xffe4, .control_right },
    .{ 0xffe5, .caps_lock },
    .{ 0xffe9, .alt_left },
    .{ 0xffea, .alt_right },
    .{ 0xffeb, .meta_left },
    .{ 0xffec, .meta_right },
    .{ 0xffff, .delete },
};

fn named(keysym: u32) ?Key {
    switch (keysym) {
        inline 0xffb0...0xffb9 => |sym| return @field(Key, std.fmt.comptimePrint("numpad_{d}", .{sym - 0xffb0})),
        inline 0xffbe...0xffd6 => |sym| return @field(Key, std.fmt.comptimePrint("f{d}", .{sym - 0xffbd})),
        else => {},
    }
    for (keys) |entry| {
        if (entry[0] == keysym) return entry[1];
    }
    return null;
}

/// The key that the encoders should see. A keymap can move keys, such as Escape
/// to Caps Lock, and virtual keyboards number their keys freely, so only a key
/// that types characters in its usual place is known by its position.
///
/// `unshifted` is the character the key types without modifiers, or zero.
pub fn logical(physical: Key, keysym: u32, unshifted: u21) Key {
    if (named(keysym)) |key| {
        if (physical.shouldBeRemappable() or key.shouldBeRemappable()) return key;
    }
    return switch (keysym) {
        // Modifiers that Key cannot name: ISO levels and groups, Mode_switch,
        // Shift_Lock, Meta and Hyper.
        0xfe01...0xfe07, 0xfe11...0xfe13, 0xff7e, 0xffe6...0xffe8, 0xffed...0xffee => .unidentified,
        else => if (unshifted != 0 and physical.shouldBeRemappable()) .unidentified else physical,
    };
}

test logical {
    const testing = std.testing;
    try testing.expectEqual(Key.escape, logical(.caps_lock, 0xff1b, 0));
    try testing.expectEqual(Key.arrow_up, logical(.digit_1, 0xff52, 0));
    try testing.expectEqual(Key.f5, logical(.f5, 0xffc2, 0));
    try testing.expectEqual(Key.f25, logical(.unidentified, 0xffd6, 0));
    try testing.expectEqual(Key.numpad_7, logical(.numpad_7, 0xffb7, '7'));
    try testing.expectEqual(Key.numpad_home, logical(.numpad_7, 0xff95, 0));
    try testing.expectEqual(Key.space, logical(.space, ' ', ' '));
    // AZERTY types an a with the key that is q elsewhere.
    try testing.expectEqual(Key.key_q, logical(.key_q, 'a', 'a'));
    // A virtual keyboard may type an a with the number of Escape.
    try testing.expectEqual(Key.unidentified, logical(.escape, 'a', 'a'));
    // AltGr is ISO_Level3_Shift on most layouts, not Alt.
    try testing.expectEqual(Key.unidentified, logical(.alt_right, 0xfe03, 0));
}
