const std = @import("std");
const apprt = @import("../../apprt.zig");
const CoreSurface = @import("../../Surface.zig");
const ApprtApp = @import("App.zig");
const renderer = @import("../../renderer.zig");
const global = @import("../../global.zig");
const input = @import("../../input.zig");
const Window = @import("window.zig").Window;
const text_input = @import("text_input.zig");

const log = std.log.scoped(.wayland);

pub const Surface = @This();

app: *ApprtApp,
core_surface: CoreSurface,
window: ?*Window,
title: ?[:0]const u8,
size: apprt.SurfaceSize,
content_scale: apprt.ContentScale,
cursor_pos: apprt.CursorPos,
pending_frame: ?renderer.Renderer.ExportedFrame,
refused: ?RefusedPaste = null,
reading_paste: bool = false,
repeating_key: bool = false,

const RefusedPaste = struct {
    text: []const u8,
    expires_ms: i64,

    fn matches(self: RefusedPaste, text: []const u8, now_ms: i64) bool {
        return now_ms < self.expires_ms and std.mem.eql(u8, self.text, text);
    }
};

fn nowMs() i64 {
    return std.Io.Timestamp.now(global.io(), .awake).toMilliseconds();
}

fn clearRefusal(self: *Surface) void {
    const refused = self.refused orelse return;
    self.app.core_app.alloc.free(refused.text);
    self.refused = null;
    if (self.window) |win| win.toplevel.setTitle(self.title orelse "Ghostty");
}

pub fn pasteTimeout(self: *Surface) i32 {
    const refused = self.refused orelse return -1;
    const remaining = refused.expires_ms - nowMs();
    if (remaining > 0) return @intCast(remaining);
    self.clearRefusal();
    return -1;
}

pub fn init(self: *Surface, app: *ApprtApp) !void {
    self.* = .{
        .app = app,
        .core_surface = undefined,
        .window = null,
        .title = null,
        .size = .{ .width = 800, .height = 600 },
        .content_scale = .{ .x = 1, .y = 1 },
        .cursor_pos = .{ .x = -1, .y = -1 },
        .pending_frame = null,
    };
    try app.core_app.addSurface(self);
    errdefer app.core_app.deleteSurface(self);

    if (app.conn) |conn| {
        const win = try Window.create(
            app.core_app.alloc,
            conn,
            "com.mitchellh.ghostty",
            "Ghostty",
        );
        self.window = win;
        self.size = .{ .width = win.pixelWidth(), .height = win.pixelHeight() };
    }
    errdefer if (self.window) |win| {
        win.destroy();
        self.window = null;
    };

    var config = try apprt.surface.newConfig(
        app.core_app,
        &app.config,
        .window,
    );
    defer config.deinit();

    try self.core_surface.init(
        app.core_app.alloc,
        &config,
        app.core_app,
        app,
        self,
    );
    self.core_surface.reportPresentationHealth(.unhealthy);
    if (self.window) |win| {
        self.updateSize(win.pixelWidth(), win.pixelHeight());
    }
}

pub fn deinit(self: *Surface) void {
    self.clearRefusal();
    if (self.app.conn) |conn| {
        if (conn.clipboardState()) |clipboard| clipboard.cancel(self);
    }
    if (self.pending_frame) |frame| frame.deinit();
    self.pending_frame = null;
    if (self.title) |v| self.app.core_app.alloc.free(v);
    self.title = null;
    if (self.window) |win| {
        win.destroy();
        self.window = null;
    }
    self.app.core_app.deleteSurface(self);
    self.core_surface.deinit();
}

pub fn core(self: *Surface) *CoreSurface {
    return &self.core_surface;
}

pub fn rtApp(self: *Surface) *ApprtApp {
    return self.app;
}

pub fn close(self: *Surface, process_active: bool) void {
    _ = process_active;
    self.app.closeSurface(self);
}

pub fn getTitle(self: *Surface) ?[:0]const u8 {
    return self.title;
}

pub fn getContentScale(self: *const Surface) !apprt.ContentScale {
    return self.content_scale;
}

pub fn getSize(self: *const Surface) !apprt.SurfaceSize {
    return self.size;
}

pub fn getCursorPos(self: *const Surface) !apprt.CursorPos {
    return self.cursor_pos;
}

pub fn supportsClipboard(
    self: *const Surface,
    clipboard_type: apprt.Clipboard,
) bool {
    if (clipboard_type != .standard) return false;
    const conn = self.app.conn orelse return false;
    return conn.clipboardState() != null;
}

pub fn clipboardRequest(
    self: *Surface,
    clipboard_type: apprt.Clipboard,
    state: apprt.ClipboardRequest,
) !apprt.ClipboardReadResult {
    if (clipboard_type != .standard) return .unsupported;

    const conn = self.app.conn orelse return .unsupported;
    const clipboard = conn.clipboardState() orelse return .unsupported;

    switch (state) {
        .paste => {
            if (self.repeating_key or self.reading_paste) return .unavailable;
            const result = try clipboard.read(state, self, clipboardReadComplete);
            self.reading_paste = result == .started;
            return result;
        },
        .osc_52_read => return clipboard.read(state, self, clipboardReadComplete),
        .list => {
            const mimes = clipboard.list() orelse return .unavailable;
            const alloc = self.app.core_app.alloc;
            const available = try alloc.alloc([]const u8, mimes.len);
            defer alloc.free(available);
            for (mimes, available) |mime, *out| out.* = mime;

            self.core_surface.completeClipboardRequest(state, .{
                .available = available,
                .confirmed = true,
            }) catch |err| {
                log.warn("complete paste event failed err={}", .{err});
                return .unavailable;
            };
            return .started;
        },
        .kitty_read, .kitty_write, .osc_52_write => return .unsupported,
    }
}

pub fn setClipboard(
    self: *Surface,
    clipboard_type: apprt.Clipboard,
    contents: []const apprt.ClipboardContent,
    confirm: bool,
) !void {
    if (clipboard_type != .standard) return;
    if (confirm) return error.UnauthorizedPaste;

    const conn = self.app.conn orelse return error.NoWaylandConnection;
    const clipboard = conn.clipboardState() orelse return error.ClipboardUnavailable;
    try clipboard.set(contents, conn.serial());
}

fn clipboardReadComplete(
    ud: ?*anyopaque,
    req: apprt.ClipboardRequest,
    data: [:0]const u8,
) void {
    const self: *Surface = @ptrCast(@alignCast(ud orelse return));
    const confirmed = if (req == .paste) paste: {
        self.reading_paste = false;
        const refused = self.refused orelse break :paste false;
        defer self.clearRefusal();
        break :paste refused.matches(data, nowMs());
    } else false;
    self.core_surface.completeClipboardRequest(req, .{
        .contents = &.{.{ .mime = "text/plain", .data = data }},
        .confirmed = confirmed,
    }) catch |err| {
        if (err == error.UnsafePaste and req == .paste) {
            self.refused = .{
                .text = self.app.core_app.alloc.dupe(u8, data) catch return,
                .expires_ms = nowMs() + 5000,
            };
            if (self.window) |win| win.toplevel.setTitle("This text could run a command. Paste again to confirm.");
            return;
        }
        log.warn("complete clipboard read failed err={}", .{err});
    };
}

pub fn handleKey(self: *Surface, event: input.KeyEvent) bool {
    self.repeating_key = event.action == .repeat;
    defer self.repeating_key = false;
    const effect = self.core_surface.keyCallback(event) catch |err| {
        log.warn("key callback failed err={}", .{err});
        return false;
    };
    return switch (effect) {
        .closed => true,
        .ignored => false,
        .consumed => true,
    };
}

pub fn handlePreedit(self: *Surface, text: ?[]const u8) void {
    self.core_surface.preeditCallback(text) catch |err| {
        log.warn("preedit failed err={}", .{err});
    };
}

pub fn handleCommit(self: *Surface, text: []const u8) void {
    self.core_surface.preeditCallback(null) catch |err| {
        log.warn("preedit clear failed err={}", .{err});
    };
    _ = self.core_surface.keyCallback(.{
        .action = .press,
        .key = .unidentified,
        .mods = .{},
        .consumed_mods = .{},
        .composing = false,
        .utf8 = text,
    }) catch |err| {
        log.warn("commit failed err={}", .{err});
    };
}

pub fn imeCursorRect(self: *Surface) text_input.Rect {
    const point = self.core_surface.imePoint();
    const top = @floor(point.y - point.height);
    const bottom = @ceil(point.y);
    return .{
        .x = @intFromFloat(@floor(point.x)),
        .y = @intFromFloat(top),
        .width = 1,
        .height = @intFromFloat(@max(1, bottom - top)),
    };
}

pub fn handleMouseButton(
    self: *Surface,
    action: input.MouseButtonState,
    button: input.MouseButton,
    mods: input.Mods,
) bool {
    return self.core_surface.mouseButtonCallback(action, button, mods) catch |err| {
        log.warn("mouse button failed err={}", .{err});
        return false;
    };
}

pub fn handleScroll(self: *Surface, xoff: f64, yoff: f64, mods: input.ScrollMods) void {
    self.core_surface.scrollCallback(xoff, yoff, mods) catch |err| {
        log.warn("scroll failed err={}", .{err});
    };
}

pub fn handleCursor(self: *Surface, x: f64, y: f64, mods: input.Mods) void {
    const scale = self.content_scale;
    const pos: apprt.CursorPos = .{
        .x = @floatCast(x * scale.x),
        .y = @floatCast(y * scale.y),
    };
    self.cursor_pos = pos;
    self.core_surface.cursorPosCallback(pos, mods) catch |err| {
        log.warn("cursor failed err={}", .{err});
    };
}

pub fn handleFocus(self: *Surface, focused: bool) void {
    if (!focused) {
        self.clearRefusal();
        if (self.app.conn) |conn| {
            if (conn.clipboardState()) |clipboard| clipboard.cancel(self);
        }
        self.reading_paste = false;
    }
    self.core_surface.focusCallback(focused) catch |err| {
        log.warn("focus failed err={}", .{err});
    };
}

pub fn defaultTermioEnv(self: *Surface) !std.process.Environ.Map {
    _ = self;
    return try global.environMap();
}

pub fn renderDeviceOptions(self: *Surface) !renderer.Device.Options {
    _ = self;
    return .{};
}

pub fn setTitle(self: *Surface, title: [:0]const u8) void {
    const alloc = self.app.core_app.alloc;
    if (self.title) |v| alloc.free(v);
    self.title = alloc.dupeSentinel(u8, title, 0) catch null;
    if (self.refused == null) {
        if (self.window) |win| win.toplevel.setTitle(self.title orelse "Ghostty");
    }
}

test "paste confirmation requires identical bytes before expiry" {
    const refusal: RefusedPaste = .{ .text = "echo hello\n", .expires_ms = 5000 };
    try std.testing.expect(refusal.matches("echo hello\n", 4999));
    try std.testing.expect(!refusal.matches("echo goodbye\n", 4999));
    try std.testing.expect(!refusal.matches("echo hello\n", 5000));
}

pub fn updateSize(self: *Surface, width: u32, height: u32) void {
    if (self.size.width == width and self.size.height == height) return;
    self.size = .{ .width = width, .height = height };
    self.core_surface.sizeCallback(self.size) catch |err| {
        log.err("size callback failed err={}", .{err});
    };
}

pub fn present(self: *Surface) void {
    const win = self.window orelse return;
    if (win.closed) {
        self.app.running = false;
        return;
    }
    win.refreshScale();
    if (win.pixelWidth() != self.size.width or win.pixelHeight() != self.size.height) {
        self.updateSize(win.pixelWidth(), win.pixelHeight());
    }
    const s: f64 = win.scale();
    if (@abs(s - self.content_scale.x) > 0.001) {
        self.content_scale = .{ .x = @floatCast(s), .y = @floatCast(s) };
        self.core_surface.contentScaleCallback(self.content_scale) catch |err| {
            log.warn("content scale failed err={}", .{err});
        };
    }

    if (self.pending_frame) |frame| {
        self.presentFrame(frame) catch |err| switch (err) {
            error.FramePending, error.BufferBusy => return,
            else => {
                log.warn("shm present failed err={}", .{err});
                frame.deinit();
                self.pending_frame = null;
                return;
            },
        };
        frame.deinit();
        self.pending_frame = null;
    }

    const frame = self.core_surface.renderer.takeFrame() orelse return;
    self.presentFrame(frame) catch |err| switch (err) {
        error.FramePending, error.BufferBusy => {
            self.pending_frame = frame;
            return;
        },
        else => {
            log.warn("shm present failed err={}", .{err});
            frame.deinit();
            return;
        },
    };
    frame.deinit();
}

fn presentFrame(self: *Surface, frame: renderer.Renderer.ExportedFrame) !void {
    const win = self.window orelse return error.NoWindow;
    switch (frame) {
        .memory => |mem| {
            if (comptime @hasField(@TypeOf(mem), "damage")) {
                try win.presentMemory(
                    mem.pixels,
                    mem.width,
                    mem.height,
                    .top_down,
                    mem.damage,
                    mem.revision,
                );
            } else {
                try win.presentMemory(mem.pixels, mem.width, mem.height, .bottom_up, null, 0);
            }
        },
        .dmabuf => {
            self.core_surface.reportPresentationHealth(.unhealthy);
            return error.UnsupportedFrame;
        },
    }
}
