const std = @import("std");
const apprt = @import("../../apprt.zig");
const CoreSurface = @import("../../Surface.zig");
const App = @import("App.zig");
const renderer = @import("../../renderer.zig");
const global = @import("../../global.zig");

const log = std.log.scoped(.host);

pub const Surface = @This();

app: *App,
core_surface: CoreSurface,
title: ?[:0]const u8,
size: apprt.SurfaceSize,
content_scale: apprt.ContentScale,
cursor_pos: apprt.CursorPos,
close_requested: bool,

pub fn init(
    self: *Surface,
    app: *App,
    size: apprt.SurfaceSize,
    content_scale: apprt.ContentScale,
) !void {
    self.* = .{
        .app = app,
        .core_surface = undefined,
        .title = null,
        .size = size,
        .content_scale = content_scale,
        .cursor_pos = .{ .x = -1, .y = -1 },
        .close_requested = false,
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

pub fn supportsClipboard(_: *const Surface, _: apprt.Clipboard) bool {
    return false;
}

pub fn clipboardRequest(
    _: *Surface,
    _: apprt.Clipboard,
    _: apprt.ClipboardRequest,
) !apprt.ClipboardReadResult {
    return .unsupported;
}

pub fn setClipboard(
    _: *Surface,
    _: apprt.Clipboard,
    _: []const apprt.ClipboardContent,
    _: bool,
) !void {
    return error.ClipboardUnavailable;
}

pub fn defaultTermioEnv(_: *Surface) !std.process.Environ.Map {
    return try global.environMap();
}

pub fn redrawInspector(_: *Surface) void {}

pub fn renderDeviceOptions(_: *Surface) !renderer.Device.Options {
    return .{};
}

pub fn resize(
    self: *Surface,
    size: apprt.SurfaceSize,
    content_scale: apprt.ContentScale,
) !void {
    if (!std.meta.eql(self.content_scale, content_scale)) {
        self.content_scale = content_scale;
        try self.core_surface.contentScaleCallback(content_scale);
    }
    if (!std.meta.eql(self.size, size)) {
        self.size = size;
        try self.core_surface.sizeCallback(size);
    }
}
