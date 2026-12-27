const std = @import("std");
const build_config = @import("../../build_config.zig");
const apprt = @import("../../apprt.zig");
const CoreSurface = @import("../../Surface.zig");
const App = @import("App.zig");
const renderer = @import("../../renderer.zig");
const global = @import("../../global.zig");
const input = @import("../../input.zig");
const isTextMime = @import("../../terminal/main.zig").clipboard.isTextMime;

pub const Surface = @This();

app: *App,
core_surface: CoreSurface,
title: ?[:0]const u8,
size: apprt.SurfaceSize,
content_scale: apprt.ContentScale,
/// The host collects finished frames instead of showing the renderer's layer.
export_frames: bool,
cursor_pos: apprt.CursorPos,
close_requested: bool,

/// Text the terminal copied and the host has not collected yet.
copied: ?[:0]const u8,

/// The user asked to paste. The host answers with the clipboard's text.
paste_requested: bool,

pub fn init(
    self: *Surface,
    app: *App,
    size: apprt.SurfaceSize,
    content_scale: apprt.ContentScale,
    export_frames: bool,
) !void {
    self.* = .{
        .app = app,
        .core_surface = undefined,
        .title = null,
        .size = size,
        .content_scale = content_scale,
        .export_frames = export_frames,
        .cursor_pos = .{ .x = -1, .y = -1 },
        .close_requested = false,
        .copied = null,
        .paste_requested = false,
    };
    try app.core_app.addSurface(self);
    errdefer app.core_app.deleteSurface(self);

    var config = try apprt.surface.newConfig(app.core_app, &app.config, .window);
    defer config.deinit();
    try self.core_surface.init(app.core_app.alloc, &config, app.core_app, app, self);
}

pub fn deinit(self: *Surface) void {
    self.app.core_app.deleteSurface(self);
    self.core_surface.deinit();
    if (self.title) |v| self.app.core_app.alloc.free(v);
    if (self.copied) |v| self.app.core_app.alloc.free(v);
}

pub fn core(self: *Surface) *CoreSurface {
    return &self.core_surface;
}

pub fn rtApp(self: *Surface) *App {
    return self.app;
}

/// The host destroys the engine; the core may still be using this surface.
pub fn close(self: *Surface, _: bool) void {
    self.close_requested = true;
}

pub fn cgroup(_: *Surface) ?[]const u8 {
    return null;
}

pub fn getTitle(self: *Surface) ?[:0]const u8 {
    return self.title;
}

pub fn setTitle(self: *Surface, title: [:0]const u8) void {
    const alloc = self.app.core_app.alloc;
    const copy = alloc.dupeSentinel(u8, title, 0) catch return;
    if (self.title) |v| alloc.free(v);
    self.title = copy;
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

pub fn supportsClipboard(_: *const Surface, clipboard: apprt.Clipboard) bool {
    return clipboard == .standard;
}

/// Only the user can start a paste. A program's request to read the
/// clipboard is refused because the host has no way to ask for permission.
pub fn clipboardRequest(
    self: *Surface,
    clipboard: apprt.Clipboard,
    request: apprt.ClipboardRequest,
) !apprt.ClipboardReadResult {
    if (clipboard != .standard) return .unsupported;
    switch (request) {
        .paste => self.paste_requested = true,
        .kitty_write => self.core_surface.completeClipboardRequest(request, .{}) catch |err| switch (err) {
            error.UnauthorizedPaste => self.core_surface.denyClipboardRequest(request),
            else => return err,
        },
        .osc_52_read, .kitty_read, .list, .osc_52_write => return .unsupported,
    }
    return .started;
}

pub fn setClipboard(
    self: *Surface,
    clipboard: apprt.Clipboard,
    contents: []const apprt.ClipboardContent,
    confirm: bool,
) !void {
    if (clipboard != .standard or confirm) return error.ClipboardUnavailable;
    const text = for (contents) |content| {
        if (isTextMime(content.mime)) break content.data;
    } else return error.ClipboardUnavailable;

    const alloc = self.app.core_app.alloc;
    const copy = try alloc.dupeSentinel(u8, text, 0);
    if (self.copied) |v| alloc.free(v);
    self.copied = copy;
}

pub fn defaultTermioEnv(_: *Surface) !std.process.Environ.Map {
    return try global.environMap();
}

pub fn redrawInspector(_: *Surface) void {}

pub fn renderDeviceOptions(_: *Surface) !renderer.Device.Options {
    return .{};
}

/// The text on screen. The caller owns the result.
pub fn visibleText(self: *Surface, alloc: std.mem.Allocator) !?[:0]const u8 {
    const core_surface = &self.core_surface;
    core_surface.renderer_state.mutex.lockUncancelable(global.io());
    defer core_surface.renderer_state.mutex.unlock(global.io());
    const pages = &core_surface.renderer_state.terminal.screens.active.pages;
    const end = pages.getBottomRight(.viewport) orelse return null;
    const text = try core_surface.dumpTextLocked(alloc, .init(pages.getTopLeft(.viewport), end, false));
    return text.text;
}

pub fn mouseMove(self: *Surface, pos: apprt.CursorPos, mods: input.Mods) !void {
    // macOS reports motion without movement when the title changes.
    if (std.meta.eql(self.cursor_pos, pos)) return;
    self.cursor_pos = pos;
    try self.core_surface.cursorPosCallback(pos, mods);
}

pub fn resize(
    self: *Surface,
    size: apprt.SurfaceSize,
    content_scale: apprt.ContentScale,
) !void {
    if (comptime build_config.renderer == .metal) {
        if (self.export_frames) self.core_surface.renderer.api.setLayerSize(size, content_scale);
    }
    if (!std.meta.eql(self.content_scale, content_scale)) {
        self.content_scale = content_scale;
        try self.core_surface.contentScaleCallback(content_scale);
    }
    if (!std.meta.eql(self.size, size)) {
        self.size = size;
        try self.core_surface.sizeCallback(size);
    }
}
