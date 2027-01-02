const std = @import("std");
const objc = @import("objc");
const mac = @import("macos");
const engine = @import("../main_engine.zig");
const input = @import("../input.zig");
const SoundAction = @import("../sound.zig").Action;
const Shape = @import("../terminal/mouse.zig").Shape;
const Point = mac.graphics.Point;
const Range = extern struct { location: usize = std.math.maxInt(isize), length: usize = 0 };
const Object = objc.Object;
const Id = objc.c.id;
const Sel = objc.c.SEL;
const Rect = mac.graphics.Rect;
const nil: Id = null;

// The engine permits one live surface. Queued callbacks retain no engine
// pointer and consult the main-thread owner after crossing the queue.
var active: ?*Window = null;
var pending: std.atomic.Value(bool) = .init(false);

fn wake(_: ?*anyopaque) callconv(.c) void {
    if (pending.swap(true, .acq_rel)) return;
    mac.dispatch.c.dispatch_async_f(mac.dispatch.c.dispatch_get_main_queue(), null, tick);
}

fn tick(_: ?*anyopaque) callconv(.c) void {
    pending.store(false, .release);
    const state = active orelse return;
    if (engine.ghostty_engine_tick(state.session) != .ok) return state.fail();
    var snapshot: engine.Snapshot = undefined;
    engine.ghostty_engine_snapshot(state.session, &snapshot);
    const title = engine.ghostty_engine_title(state.session);
    if (title.ptr) |ptr| {
        const name = string(ptr[0..title.len]);
        if (!state.window.msgSend(Object, "title", .{}).msgSend(bool, "isEqualToString:", .{name}))
            state.window.msgSend(void, "setTitle:", .{name});
    }
    if (state.bells != snapshot.bells) {
        state.bells = snapshot.bells;
        if (state.bell) |bell| {
            _ = bell.msgSend(bool, "stop", .{});
            _ = bell.msgSend(bool, "play", .{});
        }
    }
    if (snapshot.mouse_shape != @intFromEnum(state.shape)) {
        state.shape = std.enums.fromInt(Shape, snapshot.mouse_shape) orelse .default;
        state.window.msgSend(void, "invalidateCursorRectsForView:", .{state.view});
    }
    const copied = engine.ghostty_engine_take_copied(state.session);
    if (copied.ptr) |ptr| state.copy(string(ptr[0..copied.len]));
    if (snapshot.paste_requested) state.paste();
    if (snapshot.child_exited or snapshot.close_requested) state.stop();
}

fn string(bytes: []const u8) Object {
    return objc.getClass("NSString").?.msgSend(Object, "alloc", .{}).msgSend(
        Object, "initWithBytes:length:encoding:", .{ bytes.ptr, bytes.len, @as(usize, 4) },
    ).msgSend(Object, "autorelease", .{});
}

const Window = struct {
    app: Object,
    window: Object,
    view: Object,
    session: *engine.Engine,
    failed: bool = false,
    stopped: bool = false,
    marked: usize = 0,
    interpreting: ?Object = null,
    committed: bool = false,
    composing: bool = false,
    shape: Shape = .text,
    bell: ?Object,
    bells: u64 = 0,
    board: Object,
    interactive: bool,

    fn copy(self: *Window, text: Object) void {
        _ = self.board.msgSend(isize, "clearContents", .{});
        if (!self.board.msgSend(bool, "setString:forType:", .{ text, string("public.utf8-plain-text") }))
            std.log.warn("clipboard write failed", .{});
    }

    fn paste(self: *Window) void {
        const value = self.board.msgSend(Object, "stringForType:", .{string("public.utf8-plain-text")});
        const text = utf8(value);
        switch (engine.ghostty_engine_paste(self.session, text.ptr, text.len, false)) {
            .ok => {},
            .unsafe_paste => {
                if (!self.interactive) return;
                const alert = objc.getClass("NSAlert").?.msgSend(Object, "new", .{});
                defer alert.release();
                alert.msgSend(void, "setMessageText:", .{string("Paste text that could run a command?")});
                const preview = std.unicode.Utf8View.init(text) catch return;
                var it = preview.iterator();
                alert.msgSend(void, "setInformativeText:", .{string(it.peek(500))});
                _ = alert.msgSend(Object, "addButtonWithTitle:", .{string("Cancel")});
                _ = alert.msgSend(Object, "addButtonWithTitle:", .{string("Paste")});
                if (alert.msgSend(isize, "runModal", .{}) == 1001 and !self.stopped) {
                    if (engine.ghostty_engine_paste(self.session, text.ptr, text.len, true) != .ok) self.fail();
                }
            },
            else => self.fail(),
        }
    }

    fn fail(self: *Window) void {
        self.failed = true;
        self.stop();
    }

    fn stop(self: *Window) void {
        if (self.stopped) return;
        self.stopped = true;
        self.app.msgSend(void, "stop:", .{nil});
        // AppKit checks stop only after processing the next event.
        const event = objc.getClass("NSEvent").?.msgSend(Object,
            "otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:",
            .{ @as(usize, 15), mac.graphics.Point{ .x = 0, .y = 0 }, @as(usize, 0), @as(f64, 0),
                @as(isize, 0), nil, @as(i16, 0), @as(isize, 0), @as(isize, 0) });
        self.app.msgSend(void, "postEvent:atStart:", .{ event, true });
    }

    fn resize(self: *Window) void {
        const scale = self.window.msgSend(f64, "backingScaleFactor", .{});
        const size = self.view.msgSend(Rect, "bounds", .{}).size;
        self.view.msgSend(Object, "layer", .{}).msgSend(void, "setContentsScale:", .{scale});
        if (engine.ghostty_engine_resize(self.session, pixels(size.width, scale), pixels(size.height, scale), @floatCast(scale)) != .ok) self.fail();
    }
};

fn pixels(points: f64, scale: f64) u32 {
    return @intFromFloat(@max(1, @round(points * scale)));
}

fn resized(_: Id, _: Sel, _: Id) callconv(.c) void {
    if (active) |state| state.resize();
}

fn focused(_: Id, _: Sel, _: Id) callconv(.c) void {
    const state = active orelse return;
    if (engine.ghostty_engine_focus(state.session, state.window.msgSend(bool, "isKeyWindow", .{})) != .ok) state.fail();
}

fn displayChanged(_: Id, _: Sel, _: Id) callconv(.c) void {
    const state = active orelse return;
    const screen = state.window.msgSend(Id, "screen", .{}) orelse return;
    const info = Object.fromId(screen).msgSend(Object, "deviceDescription", .{});
    const number = info.msgSend(Id, "objectForKey:", .{string("NSScreenNumber")}) orelse return;
    engine.ghostty_engine_display(state.session, Object.fromId(number).msgSend(u32, "unsignedIntValue", .{}));
}

fn visibilityChanged(_: Id, _: Sel, _: Id) callconv(.c) void {
    const state = active orelse return;
    const flags = state.window.msgSend(usize, "occlusionState", .{});
    if (engine.ghostty_engine_visible(state.session, flags & 2 != 0) != .ok) state.fail();
}

fn closed(_: Id, _: Sel, _: Id) callconv(.c) void {
    if (active) |state| state.stop();
}

fn accepts(_: Id, _: Sel) callconv(.c) bool {
    return true;
}

fn pointer(_: Id, _: Sel, raw: Id) callconv(.c) void {
    const state = active orelse return;
    const event = Object.fromId(raw);
    const point = state.view.msgSend(Point, "convertPoint:fromView:", .{ event.msgSend(Point, "locationInWindow", .{}), nil });
    const scale = state.window.msgSend(f64, "backingScaleFactor", .{});
    const height = state.view.msgSend(Rect, "bounds", .{}).size.height;
    const flags: u16 = @bitCast(mods(event.msgSend(usize, "modifierFlags", .{})));
    if (engine.ghostty_engine_mouse_move(state.session, @floatCast(point.x * scale), @floatCast((height - point.y) * scale), flags) != .ok)
        return state.fail();
    const kind = event.msgSend(usize, "type", .{});
    const button: input.MouseButton = switch (kind) {
        1, 2 => .left,
        3, 4 => .right,
        25, 26 => if (event.msgSend(isize, "buttonNumber", .{}) == 2) .middle else return,
        else => return,
    };
    if (engine.ghostty_engine_mouse_button(state.session, @intFromEnum(button), kind % 2 == 1, flags) != .ok) state.fail();
    wake(null);
}

fn scroll(_: Id, _: Sel, raw: Id) callconv(.c) void {
    const state = active orelse return;
    const event = Object.fromId(raw);
    const precise = event.msgSend(bool, "hasPreciseScrollingDeltas", .{});
    const speed: f64 = if (precise) 2 else 1;
    if (engine.ghostty_engine_scroll(state.session, speed * event.msgSend(f64, "scrollingDeltaX", .{}),
        speed * event.msgSend(f64, "scrollingDeltaY", .{}), precise) != .ok) state.fail();
}

fn resetCursor(_: Id, _: Sel) callconv(.c) void {
    const state = active orelse return;
    const cursor = objc.getClass("NSCursor").?;
    const shape = switch (state.shape) {
        .text => cursor.msgSend(Object, "IBeamCursor", .{}),
        .vertical_text => cursor.msgSend(Object, "IBeamCursorForVerticalLayout", .{}),
        .context_menu => cursor.msgSend(Object, "contextualMenuCursor", .{}),
        .pointer => cursor.msgSend(Object, "pointingHandCursor", .{}),
        .cell, .crosshair => cursor.msgSend(Object, "crosshairCursor", .{}),
        .grab => cursor.msgSend(Object, "openHandCursor", .{}),
        .grabbing => cursor.msgSend(Object, "closedHandCursor", .{}),
        .no_drop, .not_allowed => cursor.msgSend(Object, "operationNotAllowedCursor", .{}),
        .ew_resize, .col_resize, .e_resize, .w_resize => cursor.msgSend(Object, "resizeLeftRightCursor", .{}),
        .ns_resize, .row_resize, .n_resize, .s_resize => cursor.msgSend(Object, "resizeUpDownCursor", .{}),
        else => cursor.msgSend(Object, "arrowCursor", .{}),
    };
    state.view.msgSend(void, "addCursorRect:cursor:", .{ state.view.msgSend(Rect, "bounds", .{}), shape });
}

fn role(_: Id, _: Sel) callconv(.c) Id {
    return string("AXTextArea").value;
}

fn accessibleText(_: Id, selector: Sel) callconv(.c) Id {
    const state = active orelse return nil;
    const kind: engine.TextKind = if (selector == objc.sel("accessibilitySelectedText").value) .selection else .screen;
    const bytes = engine.ghostty_engine_text(state.session, @intFromEnum(kind));
    return if (bytes.ptr) |ptr| string(ptr[0..bytes.len]).value else nil;
}

fn visibleRange(_: Id, _: Sel) callconv(.c) Range {
    return .{ .location = 0, .length = Object.fromId(accessibleText(nil, null)).msgSend(usize, "length", .{}) };
}

fn characterCount(_: Id, _: Sel) callconv(.c) isize {
    return @intCast(visibleRange(nil, null).length);
}

fn rangeText(_: Id, _: Sel, range: Range) callconv(.c) Id {
    const text = Object.fromId(accessibleText(nil, null));
    const length = text.msgSend(usize, "length", .{});
    if (range.location > length or range.length > length - range.location) return nil;
    return text.msgSend(Id, "substringWithRange:", .{range});
}

fn menuAction(_: Id, selector: Sel, _: Id) callconv(.c) void {
    const state = active orelse return;
    if (selector == objc.sel("paste:").value) return state.paste();
    if (selector == objc.sel("copy:").value) {
        if (accessibleText(nil, objc.sel("accessibilitySelectedText").value)) |selected| state.copy(Object.fromId(selected));
        return;
    }
    const action: input.Binding.Action = if (selector == objc.sel("larger:").value)
        .{ .increase_font_size = 1 }
    else if (selector == objc.sel("smaller:").value)
        .{ .decrease_font_size = 1 }
    else
        .reset_font_size;
    _ = state.session.surface.core_surface.performBindingAction(action) catch return state.fail();
}

fn menu(app: Object) void {
    const menus = objc.getClass("NSMenu").?;
    const bar = menus.msgSend(Object, "new", .{});
    defer bar.release();
    const items = menus.msgSend(Object, "new", .{});
    defer items.release();
    const root = bar.msgSend(Object, "addItemWithTitle:action:keyEquivalent:", .{ string("Ghostty"), nil, string("") });
    root.msgSend(void, "setSubmenu:", .{items});
    inline for (.{
        .{ "Copy", "copy:", "c" }, .{ "Paste", "paste:", "v" },
        .{ "Larger Text", "larger:", "=" }, .{ "Smaller Text", "smaller:", "-" },
        .{ "Actual Size", "actualSize:", "0" }, .{ "Quit Ghostty", "performClose:", "q" },
    }) |item| _ = items.msgSend(Object, "addItemWithTitle:action:keyEquivalent:",
        .{ string(item[0]), objc.sel(item[1]).value, string(item[2]) });
    const fullscreen = items.msgSend(Object, "addItemWithTitle:action:keyEquivalent:",
        .{ string("Toggle Full Screen"), objc.sel("toggleFullScreen:").value, string("f") });
    fullscreen.msgSend(void, "setKeyEquivalentModifierMask:", .{@as(usize, (1 << 20) | (1 << 18))});
    app.msgSend(void, "setMainMenu:", .{bar});
}

fn utf8(value: Object) []const u8 {
    const bytes = value.msgSend(?[*]const u8, "UTF8String", .{}) orelse return "";
    return bytes[0..value.msgSend(usize, "lengthOfBytesUsingEncoding:", .{@as(usize, 4)})];
}

fn plain(value: Id) Object {
    const text = Object.fromId(value);
    return if (text.msgSend(bool, "isKindOfClass:", .{objc.getClass("NSAttributedString").?.value}))
        text.msgSend(Object, "string", .{})
    else
        text;
}

fn mods(flags: usize) input.Mods {
    return .{
        .shift = flags & (1 << 17) != 0,
        .ctrl = flags & (1 << 18) != 0,
        .alt = flags & (1 << 19) != 0,
        .super = flags & (1 << 20) != 0,
        .caps_lock = flags & (1 << 16) != 0,
        .sides = .{
            .shift = if (flags & 4 != 0) .right else .left,
            .ctrl = if (flags & 0x2000 != 0) .right else .left,
            .alt = if (flags & 0x40 != 0) .right else .left,
            .super = if (flags & 0x10 != 0) .right else .left,
        },
    };
}

fn key(state: *Window, event: ?Object, action: input.Action, text: []const u8, composing: bool) void {
    const held: input.Mods = if (event) |e| mods(e.msgSend(usize, "modifierFlags", .{})) else .{};
    var used: input.Mods = @bitCast(engine.ghostty_engine_translation_mods(state.session, @bitCast(held)));
    used.ctrl = false;
    used.super = false;
    const unshifted = if (event) |e| blk: {
        if (e.msgSend(usize, "type", .{}) == 12) break :blk 0;
        const chars = e.msgSend(Object, "charactersByApplyingModifiers:", .{@as(usize, 0)});
        const view = std.unicode.Utf8View.init(utf8(chars)) catch break :blk 0;
        var it = view.iterator();
        break :blk it.nextCodepoint() orelse 0;
    } else 0;
    if (engine.ghostty_engine_key(state.session, &.{
        .action = @intFromEnum(action),
        .keycode = if (event) |e| e.msgSend(u16, "keyCode", .{}) else 0,
        .mods = @bitCast(held),
        .consumed_mods = @bitCast(used),
        .unshifted_codepoint = unshifted,
        .text = text.ptr,
        .text_len = text.len,
        .composing = composing,
        .text_only = event == null,
    }) != .ok) state.fail();
    wake(null);
}

fn pressAction(event: Object) input.Action {
    return if (event.msgSend(bool, "isARepeat", .{})) .repeat else .press;
}

fn sound(state: *Window, event: Object, action: SoundAction) void {
    engine.ghostty_engine_sound_key(state.session, event.msgSend(u16, "keyCode", .{}),
        @intFromEnum(action), action == .down and pressAction(event) == .repeat,
        event.msgSend(usize, "modifierFlags", .{}));
}

fn keyDown(_: Id, _: Sel, raw: Id) callconv(.c) void {
    const state = active orelse return;
    const event = Object.fromId(raw);
    sound(state, event, .down);
    const flags = event.msgSend(usize, "modifierFlags", .{});
    const held = mods(flags);
    const used: input.Mods = @bitCast(engine.ghostty_engine_translation_mods(state.session, @bitCast(held)));
    const translated = if (held.alt and !used.alt) blk: {
        const adjusted = flags & ~@as(usize, (1 << 19) | 0x60);
        break :blk objc.getClass("NSEvent").?.msgSend(Object,
            "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:",
            .{ @as(usize, 10), event.msgSend(mac.graphics.Point, "locationInWindow", .{}), adjusted,
                event.msgSend(f64, "timestamp", .{}), event.msgSend(isize, "windowNumber", .{}), nil,
                event.msgSend(Object, "charactersByApplyingModifiers:", .{adjusted}),
                event.msgSend(Object, "charactersIgnoringModifiers", .{}), pressAction(event) == .repeat,
                event.msgSend(u16, "keyCode", .{}) });
    } else event;
    state.committed = false;
    state.composing = state.marked != 0;
    state.interpreting = event;
    const events = objc.getClass("NSArray").?.msgSend(Object, "arrayWithObject:", .{translated});
    state.view.msgSend(void, "interpretKeyEvents:", .{events});
    state.interpreting = null;
    if (state.committed) return;
    const composing = state.composing or state.marked != 0;
    var text = utf8(translated.msgSend(Object, "characters", .{}));
    if (text.len == 1 and text[0] < 32) {
        if (composing) return;
        const normal = translated.msgSend(usize, "modifierFlags", .{}) & ~@as(usize, 1 << 18);
        text = utf8(translated.msgSend(Object, "charactersByApplyingModifiers:", .{normal}));
        if (text.len == 1 and text[0] < 32) text = "";
    }
    if (text.len == 3) {
        const cp = std.unicode.utf8Decode(text) catch 0;
        if (cp >= 0xf700 and cp <= 0xf8ff) text = "";
    }
    key(state, event, pressAction(event), text, composing);
}

fn keyUp(_: Id, _: Sel, raw: Id) callconv(.c) void {
    const state = active orelse return;
    const event = Object.fromId(raw);
    sound(state, event, .up);
    key(state, event, .release, "", false);
}

fn flagsChanged(_: Id, _: Sel, raw: Id) callconv(.c) void {
    const state = active orelse return;
    const event = Object.fromId(raw);
    sound(state, event, .flags_changed);
    if (state.marked != 0) return;
    const held = mods(event.msgSend(usize, "modifierFlags", .{}));
    const down = switch (event.msgSend(u16, "keyCode", .{})) {
        0x39 => held.caps_lock,
        0x38 => held.shift,
        0x3c => held.shift and held.sides.shift == .right,
        0x3b => held.ctrl,
        0x3e => held.ctrl and held.sides.ctrl == .right,
        0x3a => held.alt,
        0x3d => held.alt and held.sides.alt == .right,
        0x37 => held.super,
        0x36 => held.super and held.sides.super == .right,
        else => return,
    };
    key(state, event, if (down) .press else .release, "", false);
}

fn insertText(_: Id, _: Sel, value: Id, _: Range) callconv(.c) void {
    const state = active orelse return;
    const text = utf8(plain(value));
    const composing = state.marked != 0 or (state.interpreting != null and state.composing);
    if (state.marked != 0) unmark(nil, null);
    state.committed = true;
    if (composing and text.len == 1 and text[0] < 32) return;
    const event = if (composing) null else state.interpreting;
    key(state, event, if (event) |e| pressAction(e) else .press, text, false);
}

fn setMarked(_: Id, _: Sel, value: Id, _: Range, _: Range) callconv(.c) void {
    const state = active orelse return;
    const str = plain(value);
    state.marked = str.msgSend(usize, "length", .{});
    const text = utf8(str);
    if (engine.ghostty_engine_preedit(state.session, text.ptr, text.len) != .ok) state.fail();
}

fn unmark(_: Id, _: Sel) callconv(.c) void {
    const state = active orelse return;
    state.marked = 0;
    if (engine.ghostty_engine_preedit(state.session, null, 0) != .ok) state.fail();
}

fn markedRange(_: Id, _: Sel) callconv(.c) Range {
    if (active) |state| if (state.marked > 0) return .{ .location = 0, .length = state.marked };
    return .{};
}

fn hasMarked(_: Id, _: Sel) callconv(.c) bool {
    return markedRange(nil, null).length != 0;
}

fn selectedRange(_: Id, _: Sel) callconv(.c) Range {
    return .{};
}

fn commandSelector(_: Id, _: Sel, _: Sel) callconv(.c) void {}

fn attributes(_: Id, _: Sel) callconv(.c) Id {
    return objc.getClass("NSArray").?.msgSend(Id, "array", .{});
}

fn substring(_: Id, _: Sel, _: Range, _: ?*Range) callconv(.c) Id {
    return nil;
}

fn pointIndex(_: Id, _: Sel, _: mac.graphics.Point) callconv(.c) usize {
    return std.math.maxInt(isize);
}

fn candidateRect(_: Id, _: Sel, range: Range, actual: ?*Range) callconv(.c) Rect {
    const state = active orelse return Rect.init(0, 0, 0, 0);
    if (actual) |out| out.* = range;
    var point: engine.ImePoint = undefined;
    engine.ghostty_engine_ime_point(state.session, &point);
    const height = state.view.msgSend(Rect, "bounds", .{}).size.height;
    const rect = Rect.init(point.x, height - point.y, point.width, point.height);
    const local = state.view.msgSend(Rect, "convertRect:toView:", .{ rect, nil });
    return state.window.msgSend(Rect, "convertRectToScreen:", .{local});
}

fn installInput(class: objc.Class) !void {
    class.replaceMethod("keyDown:", keyDown);
    class.replaceMethod("keyUp:", keyUp);
    class.replaceMethod("flagsChanged:", flagsChanged);
    const protocol = objc.getProtocol("NSTextInputClient") orelse return error.NoTextInput;
    _ = objc.c.class_addProtocol(class.value, protocol.value);
    inline for (.{
        .{ "insertText:replacementRange:", insertText },
        .{ "setMarkedText:selectedRange:replacementRange:", setMarked },
        .{ "unmarkText", unmark },
        .{ "markedRange", markedRange },
        .{ "selectedRange", selectedRange },
        .{ "hasMarkedText", hasMarked },
        .{ "doCommandBySelector:", commandSelector },
        .{ "validAttributesForMarkedText", attributes },
        .{ "attributedSubstringForProposedRange:actualRange:", substring },
        .{ "firstRectForCharacterRange:actualRange:", candidateRect },
        .{ "characterIndexForPoint:", pointIndex },
    }) |method| {
        const selector = objc.sel(method[0]).value;
        const yes: objc.c.BOOL = if (objc.c.BOOL == bool) true else 1;
        const desc = objc.c.protocol_getMethodDescription(protocol.value, selector, yes, yes);
        if (desc.types == null) return error.NoInputSignature;
        const implementation = method[1];
        _ = objc.c.class_replaceMethod(class.value, selector, @ptrCast(&implementation), desc.types);
    }
}

fn sendTestKey(state: *Window, code: u16, chars: []const u8) void {
    const event = objc.getClass("NSEvent").?.msgSend(Object,
        "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:",
        .{ @as(usize, 10), mac.graphics.Point{ .x = 0, .y = 0 }, @as(usize, 0), @as(f64, 1),
            state.window.msgSend(isize, "windowNumber", .{}), nil, string(chars), string(chars), false, code });
    state.view.msgSend(void, "keyDown:", .{event});
}

fn testSelection(state: *Window) !void {
    const row = state.view.msgSend(Rect, "bounds", .{}).size.height - 12;
    inline for (.{ .{ "mouseDown:", 1, 5 }, .{ "mouseDragged:", 6, 400 }, .{ "mouseUp:", 2, 400 } }) |step| {
        const event = objc.getClass("NSEvent").?.msgSend(Object,
            "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:",
            .{ @as(usize, step[1]), Point{ .x = step[2], .y = row }, @as(usize, 0), @as(f64, 1),
                state.window.msgSend(isize, "windowNumber", .{}), nil, @as(isize, 1), @as(isize, 1), @as(f32, 1) });
        state.view.msgSend(void, step[0], .{event});
    }
    const selected = state.view.msgSend(Object, "accessibilitySelectedText", .{});
    if (!std.mem.eql(u8, utf8(selected), "AppKit-PTY-OK")) return error.Selection;
    state.view.msgSend(void, "copy:", .{nil});
    const copied = state.board.msgSend(Object, "stringForType:", .{string("public.utf8-plain-text")});
    if (!std.mem.eql(u8, utf8(copied), "AppKit-PTY-OK")) return error.Copy;
}

fn viewClass() !objc.Class {
    const name = "GhosttyTerminalView";
    if (objc.getClass(name)) |class| return class;
    const class = objc.allocateClassPair(objc.getClass("NSView").?, name) orelse return error.ViewClass;
    errdefer objc.disposeClassPair(class);
    class.replaceMethod("acceptsFirstResponder", accepts);
    try installInput(class);
    inline for (.{ "mouseMoved:", "mouseDragged:", "rightMouseDragged:", "otherMouseDragged:",
        "mouseDown:", "mouseUp:", "rightMouseDown:", "rightMouseUp:", "otherMouseDown:", "otherMouseUp:" }) |name_|
        class.replaceMethod(name_, pointer);
    class.replaceMethod("scrollWheel:", scroll);
    class.replaceMethod("resetCursorRects", resetCursor);
    class.replaceMethod("isAccessibilityElement", accepts);
    class.replaceMethod("accessibilityRole", role);
    class.replaceMethod("accessibilityValue", accessibleText);
    class.replaceMethod("accessibilitySelectedText", accessibleText);
    class.replaceMethod("accessibilityVisibleCharacterRange", visibleRange);
    class.replaceMethod("accessibilityNumberOfCharacters", characterCount);
    class.replaceMethod("accessibilityStringForRange:", rangeText);
    inline for (.{ "copy:", "paste:", "larger:", "smaller:", "actualSize:" }) |action| {
        if (!class.addMethod(action, menuAction)) return error.MenuAction;
    }
    inline for (.{
        .{ "windowDidResize:", resized },
        .{ "windowDidChangeBackingProperties:", resized },
        .{ "windowDidChangeScreen:", displayChanged },
        .{ "windowDidChangeOcclusionState:", visibilityChanged },
        .{ "windowDidBecomeKey:", focused },
        .{ "windowDidResignKey:", focused },
        .{ "windowWillClose:", closed },
    }) |method| {
        if (!class.addMethod(method[0], method[1])) return error.WindowDelegate;
    }
    objc.registerClassPair(class);
    return class;
}

fn options(command: []const [*:0]const u8, comptime check: bool) engine.Options {
    const resources = objc.getClass("NSBundle").?.msgSend(Object, "mainBundle", .{}).msgSend(Object, "resourcePath", .{});
    const database = resources.msgSend(Object, "stringByAppendingPathComponent:", .{string("terminfo")});
    const argv = if (command.len == 0) &[_][*:0]const u8{ "/bin/sh", "-c", "exec ~/.local/bin/ish" } else command;
    return .{
        .abi_version = engine.abi_version,
        .width = 960,
        .height = 640,
        .scale = 1,
        .argv = argv.ptr,
        .argc = argv.len,
        .terminfo = if (check) null else database.msgSend(?[*:0]const u8, "fileSystemRepresentation", .{}),
        .sound = !check,
        .crt_effect = true,
        .native_layer = true,
        .wakeup = wake,
        .userdata = null,
    };
}

pub fn showConfig(alloc: std.mem.Allocator, writer: *std.Io.Writer) !void {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    var config = try engine.hostConfig(alloc, &options(&.{}, false));
    defer config.deinit();
    const formatter: @import("../config.zig").FileFormatter = .{ .alloc = alloc, .config = &config };
    try formatter.format(writer);
}

pub const Effect = struct {
    metal: ?[:0]const u8 = null,
    animation: @import("../config.zig").CustomShaderAnimation = .true,
};

pub fn run(command: []const [*:0]const u8, effect: Effect, comptime check: bool) !void {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const app = objc.getClass("NSApplication").?.msgSend(Object, "sharedApplication", .{});
    _ = app.msgSend(bool, "setActivationPolicy:", .{@as(isize, if (check) 1 else 0)});
    var opts = options(command, check);
    if (effect.metal) |source| {
        opts.crt_effect = false;
        opts.metal_source = source.ptr;
    }
    opts.shader_animation = @intCast(@intFromEnum(effect.animation));
    const frame = Rect.init(0, 0, @floatFromInt(opts.width), @floatFromInt(opts.height));
    const window = objc.getClass("NSWindow").?.msgSend(Object, "alloc", .{}).msgSend(
        Object, "initWithContentRect:styleMask:backing:defer:", .{ frame, @as(usize, 15), @as(usize, 2), false },
    );
    window.msgSend(void, "setReleasedWhenClosed:", .{false});
    defer window.release();
    const view = (try viewClass()).msgSend(Object, "alloc", .{}).msgSend(Object, "initWithFrame:", .{frame});
    defer view.release();
    const scale = window.msgSend(f64, "backingScaleFactor", .{});
    opts.width = pixels(frame.size.width, scale);
    opts.height = pixels(frame.size.height, scale);
    opts.scale = @floatCast(scale);
    var session: ?*engine.Engine = null;
    if (check) {
        var bad = opts;
        bad.abi_version = 6;
        if (engine.ghostty_engine_new(&bad, &session) != .invalid_argument or session != null)
            return error.StaleAbiAccepted;
        bad = opts;
        bad.shader_animation = 3;
        if (engine.ghostty_engine_new(&bad, &session) != .invalid_argument or session != null)
            return error.InvalidAnimationAccepted;
        bad = opts;
        bad.crt_effect = true;
        bad.metal_source = "custom";
        if (engine.ghostty_engine_new(&bad, &session) != .invalid_argument or session != null)
            return error.ConflictingEffects;
        bad.crt_effect = false;
        for ([_][*:0]const u8{ "", "\xff" }) |source| {
            bad.metal_source = source;
            if (engine.ghostty_engine_new(&bad, &session) != .invalid_argument or session != null)
                return error.InvalidShaderAccepted;
        }
    }
    if (engine.ghostty_engine_new(&opts, &session) != .ok) return error.EngineInit;
    defer engine.ghostty_engine_free(session.?);
    const board = objc.getClass("NSPasteboard").?.msgSend(Object, if (check) "pasteboardWithUniqueName" else "generalPasteboard", .{});
    defer if (check) board.msgSend(void, "releaseGlobally", .{});
    const bell: ?Object = if (check) null else objc.getClass("NSSound").?.msgSend(Object, "alloc", .{}).msgSend(
        Object, "initWithContentsOfFile:byReference:", .{ string("/System/Library/Sounds/Glass.aiff"), true });
    defer if (bell) |value| value.release();
    var state: Window = .{ .app = app, .window = window, .view = view, .session = session.?,
        .board = board, .bell = bell, .interactive = !check };
    const layer = Object.fromId(engine.ghostty_engine_layer(state.session) orelse return error.MissingLayer);
    active = &state;
    defer {
        active = null;
        window.msgSend(void, "setDelegate:", .{nil});
        window.msgSend(void, "orderOut:", .{nil});
        view.msgSend(void, "setLayer:", .{nil});
    }
    view.msgSend(void, "setLayer:", .{layer});
    view.msgSend(void, "setWantsLayer:", .{true});
    window.msgSend(void, "setContentView:", .{view});
    window.msgSend(void, "setDelegate:", .{view});
    window.msgSend(void, "setAcceptsMouseMovedEvents:", .{true});
    menu(app);
    if (!window.msgSend(bool, "makeFirstResponder:", .{view})) return error.FirstResponder;
    state.resize();
    displayChanged(nil, null, nil);
    if (check) {
        if (view.msgSend(Id, "layer", .{}) != layer.value) return error.LayerMismatch;
        if (engine.ghostty_engine_focus(state.session, false) != .ok or
            engine.ghostty_engine_focus(state.session, true) != .ok) return error.Focus;
        var initial: engine.Snapshot = undefined;
        engine.ghostty_engine_snapshot(state.session, &initial);
        window.msgSend(void, "setContentSize:", .{mac.graphics.Size{ .width = 600, .height = 400 }});
        var after: engine.Snapshot = undefined;
        engine.ghostty_engine_snapshot(state.session, &after);
        if (after.columns >= initial.columns or after.rows >= initial.rows) return error.Resize;
        view.msgSend(void, "larger:", .{nil});
        var zoomed: engine.Snapshot = undefined;
        engine.ghostty_engine_snapshot(state.session, &zoomed);
        if (zoomed.cell_height <= after.cell_height) return error.Zoom;
        view.msgSend(void, "actualSize:", .{nil});
        engine.ghostty_engine_snapshot(state.session, &zoomed);
        if (zoomed.cell_height != after.cell_height) return error.ResetZoom;
        sendTestKey(&state, 0, "a");
        view.msgSend(void, "setMarkedText:selectedRange:replacementRange:", .{ string("draft📝"), Range{}, Range{} });
        if (view.msgSend(Range, "markedRange", .{}).length != 7) return error.MarkedRange;
        const candidate = view.msgSend(Rect, "firstRectForCharacterRange:actualRange:", .{ Range{}, nil });
        if (candidate.size.height <= 0) return error.CandidatePosition;
        view.msgSend(void, "insertText:replacementRange:", .{ string("λ"), Range{} });
        if (view.msgSend(bool, "hasMarkedText", .{})) return error.StalePreedit;
        state.copy(string("unsafe\n"));
        view.msgSend(void, "paste:", .{nil});
        state.copy(string("pasted"));
        view.msgSend(void, "paste:", .{nil});
        sendTestKey(&state, 36, "\r");
    } else {
        window.msgSend(void, "center", .{});
        window.msgSend(void, "makeKeyAndOrderFront:", .{nil});
        app.msgSend(void, "activateIgnoringOtherApps:", .{true});
        window.msgSend(void, "toggleFullScreen:", .{nil});
    }
    wake(null);
    if (!state.stopped) app.msgSend(void, "run", .{});
    if (state.failed) return error.EngineFailure;
    if (check) {
        const text = view.msgSend(Object, "accessibilityValue", .{});
        if (std.mem.indexOf(u8, utf8(text), "AppKit-PTY-OK") == null) return error.WrongOutput;
        if (view.msgSend(Id, "accessibilityStringForRange:", .{Range{}}) != null) return error.InvalidRange;
        try testSelection(&state);
    }
}
