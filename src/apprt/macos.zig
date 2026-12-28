const std = @import("std");
const objc = @import("objc");
const mac = @import("macos");
const engine = @import("../main_engine.zig");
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
    if (title.ptr) |ptr| state.window.msgSend(void, "setTitle:", .{string(ptr[0..title.len])});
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

fn viewClass() !objc.Class {
    const name = "GhosttyTerminalView";
    if (objc.getClass(name)) |class| return class;
    const class = objc.allocateClassPair(objc.getClass("NSView").?, name) orelse return error.ViewClass;
    class.replaceMethod("acceptsFirstResponder", accepts);
    class.replaceMethod("windowDidResize:", resized);
    class.replaceMethod("windowDidChangeBackingProperties:", resized);
    class.replaceMethod("windowDidChangeScreen:", displayChanged);
    class.replaceMethod("windowDidChangeOcclusionState:", visibilityChanged);
    class.replaceMethod("windowDidBecomeKey:", focused);
    class.replaceMethod("windowDidResignKey:", focused);
    class.replaceMethod("windowWillClose:", closed);
    objc.registerClassPair(class);
    return class;
}

pub fn run(command: []const [*:0]const u8, comptime check: bool) !void {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const app = objc.getClass("NSApplication").?.msgSend(Object, "sharedApplication", .{});
    _ = app.msgSend(bool, "setActivationPolicy:", .{@as(isize, if (check) 1 else 0)});
    const frame = Rect.init(0, 0, 960, 640);
    const window = objc.getClass("NSWindow").?.msgSend(Object, "alloc", .{}).msgSend(
        Object, "initWithContentRect:styleMask:backing:defer:", .{ frame, @as(usize, 15), @as(usize, 2), false },
    );
    window.msgSend(void, "setReleasedWhenClosed:", .{false});
    defer window.release();
    const view = (try viewClass()).msgSend(Object, "alloc", .{}).msgSend(Object, "initWithFrame:", .{frame});
    defer view.release();
    const scale = window.msgSend(f64, "backingScaleFactor", .{});
    const resources = objc.getClass("NSBundle").?.msgSend(Object, "mainBundle", .{}).msgSend(Object, "resourcePath", .{});
    const database = resources.msgSend(Object, "stringByAppendingPathComponent:", .{string("terminfo")});
    var session: ?*engine.Engine = null;
    if (engine.ghostty_engine_new(&.{
        .abi_version = engine.abi_version,
        .width = pixels(frame.size.width, scale),
        .height = pixels(frame.size.height, scale),
        .scale = @floatCast(scale),
        .argv = command.ptr,
        .argc = command.len,
        .terminfo = if (check) null else database.msgSend(?[*:0]const u8, "fileSystemRepresentation", .{}),
        .sound = !check,
        .crt_effect = true,
        .native_layer = true,
        .wakeup = wake,
        .userdata = null,
    }, &session) != .ok) return error.EngineInit;
    defer engine.ghostty_engine_free(session.?);
    var state: Window = .{ .app = app, .window = window, .view = view, .session = session.? };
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
    if (!window.msgSend(bool, "makeFirstResponder:", .{view})) return error.FirstResponder;
    state.resize();
    displayChanged(nil, null, nil);
    if (check) {
        if (view.msgSend(Id, "layer", .{}) != layer.value) return error.LayerMismatch;
        var initial: engine.Snapshot = undefined;
        engine.ghostty_engine_snapshot(state.session, &initial);
        window.msgSend(void, "setContentSize:", .{mac.graphics.Size{ .width = 600, .height = 400 }});
        var after: engine.Snapshot = undefined;
        engine.ghostty_engine_snapshot(state.session, &after);
        if (after.columns >= initial.columns or after.rows >= initial.rows) return error.Resize;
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
        const text = engine.ghostty_engine_text(state.session, @backingInt(engine.TextKind.screen));
        const bytes = text.ptr orelse return error.NoOutput;
        if (std.mem.indexOf(u8, bytes[0..text.len], "AppKit-PTY-OK") == null) return error.WrongOutput;
    }
}
