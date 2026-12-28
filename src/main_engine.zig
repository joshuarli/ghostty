//! Static C ABI over the full terminal surface: PTY, terminal, input
//! encoding, fonts and renderer. XTTY links this as libghostty-engine.a.
//!
//! Contract:
//! - One engine per process. It installs process-wide state: SIGPIPE is
//!   ignored, the locale is set, and the environment is read.
//! - Every function runs on the thread that created the engine. Only the
//!   wakeup callback runs elsewhere, and it must not call the engine.
//! - Memory returned through a pointer belongs to the engine and stays
//!   valid until the call that returned it runs again or the engine is
//!   freed.
//! - Nothing unwinds across the boundary.

const std = @import("std");
const apprt = @import("apprt.zig");
const CoreApp = @import("App.zig");
const Config = @import("config.zig").Config;
const cli_args = @import("cli.zig").args;
const global = @import("global.zig");
const input = @import("input.zig");
const build_config = @import("build_config.zig");
const renderer = @import("renderer.zig");
const soundpkg = @import("sound.zig");
const host = apprt.host;

const log = std.log.scoped(.engine);

pub const std_options = @import("main_ghostty.zig").std_options;

/// Changes whenever a function signature or struct layout here changes.
pub const abi_version: u32 = 7;

pub const Status = enum(c_int) {
    ok = 0,
    invalid_argument = 1,
    already_exists = 2,
    failed = 3,
    /// The pasted text could run a command. Ask the user, then paste it again
    /// with confirmed set.
    unsafe_paste = 4,
};

pub const Options = extern struct {
    /// Must equal the version the caller was written against.
    abi_version: u32,
    /// Surface size in physical pixels.
    width: u32,
    height: u32,
    /// Physical pixels per logical pixel.
    scale: f32,
    /// Program and arguments. Copied. With an argc of zero the user's login
    /// shell runs, and argv may be null.
    argv: ?[*]const [*:0]const u8,
    argc: usize,
    /// A compiled terminfo database that describes xterm-ghostty. Programs
    /// see xterm-256color without one. Copied.
    terminfo: ?[*:0]const u8,
    /// Play key sounds and answer ghostty mute. The host plays the macOS bell.
    sound: bool,
    /// Draw the embedded CRT effect. Mutually exclusive with metal_source.
    crt_effect: bool,
    /// Optional UTF-8 Metal fragment program with the ShaderToy bindings and
    /// main0 entry point. Copied during creation. Metal targets only.
    metal_source: ?[*:0]const u8 = null,
    /// Draw into the layer that ghostty_engine_layer returns, and return no
    /// frames. Only the Metal renderer has one.
    native_layer: bool,
    /// Extra shader redraws: 0 disabled, 1 focused, 2 always.
    shader_animation: u8 = 1,
    wakeup: ?*const fn (?*anyopaque) callconv(.c) void,
    userdata: ?*anyopaque,
};

pub const Rect = extern struct { x: u32, y: u32, width: u32, height: u32 };

/// RGBA8, premultiplied, sRGB encoded, top row first, tightly packed.
pub const Frame = extern struct {
    pixels: [*]const u8,
    pixels_len: usize,
    width: u32,
    height: u32,
    revision: u64,
    /// Regions changed since revision - 1. Null means the whole frame.
    damage: ?[*]const Rect,
    damage_len: usize,
};

pub const Snapshot = extern struct {
    bells: u64,
    columns: u32,
    rows: u32,
    cell_width: u32,
    cell_height: u32,
    child_exited: bool,
    close_requested: bool,
    /// Answer with paste, using empty text when there is none.
    paste_requested: bool,
    /// A value of terminal.MouseShape.
    mouse_shape: c_int,
};

/// Where the input method should place its window: the middle of the bottom
/// edge of the cursor's cell, in logical pixels from the top left corner.
pub const ImePoint = extern struct { x: f64, y: f64, width: f64, height: f64 };

pub const Bytes = extern struct { ptr: ?[*]const u8, len: usize };

pub const Key = extern struct {
    /// Native keycode: macOS virtual keycode or XKB keycode.
    keycode: u32,
    /// 0 release, 1 press, 2 repeat.
    action: c_int,
    /// Bits of input.Mods.
    mods: u16,
    consumed_mods: u16,
    unshifted_codepoint: u32,
    text: ?[*]const u8,
    text_len: usize,
    composing: bool,
    /// Text that no single key produced, such as an input method commit.
    /// keycode is ignored.
    text_only: bool,
};

pub const Engine = struct {
    core_app: *CoreApp,
    app: host.App,
    surface: host.Surface,
    frame: ?renderer.Renderer.ExportedFrame = null,
    damage: std.ArrayList(Rect) = .empty,
    copied: ?[:0]const u8 = null,
    text: ?[:0]const u8 = null,

    fn create(opts: *const Options) !*Engine {
        const alloc = global.alloc();
        const self = try alloc.create(Engine);
        errdefer alloc.destroy(self);

        const core_app = try CoreApp.create(alloc);
        errdefer core_app.destroy();

        self.* = .{ .core_app = core_app, .app = undefined, .surface = undefined };
        {
            var config = try hostConfig(alloc, opts);
            errdefer config.deinit();
            const source = if (opts.metal_source) |ptr|
                try config.arenaAlloc().dupeSentinel(u8, std.mem.span(ptr), 0)
            else
                null;
            self.app.init(core_app, config, if (opts.wakeup) |func| .{
                .func = func,
                .userdata = opts.userdata,
            } else null, opts.sound);
            self.app.metal_source = source;
        }
        errdefer self.app.terminate();

        try self.surface.init(
            &self.app,
            .{ .width = opts.width, .height = opts.height },
            .{ .x = opts.scale, .y = opts.scale },
            !opts.native_layer,
        );
        return self;
    }

    fn destroy(self: *Engine) void {
        const alloc = global.alloc();
        self.surface.deinit();
        if (self.frame) |frame| frame.deinit();
        self.damage.deinit(alloc);
        if (self.copied) |text| alloc.free(text);
        if (self.text) |text| alloc.free(text);
        self.app.terminate();
        self.core_app.destroy();
        alloc.destroy(self);
    }
};

/// The compiled defaults, the embedded theme and the command. Nothing is read
/// from the user's files, so the same build and command behave the same
/// everywhere. Every value goes through the argument parser because the config
/// rebuilds itself by replaying arguments.
pub fn hostConfig(gpa: std.mem.Allocator, opts: *const Options) !Config {
    var config = try Config.default(gpa);
    errdefer config.deinit();

    var theme: std.Io.Reader = .fixed(@embedFile("personal_theme"));
    var theme_lines: cli_args.LineIterator = .init(&theme);
    try config.loadIter(gpa, &theme_lines);

    var args: std.ArrayList([]const u8) = .empty;
    defer args.deinit(gpa);
    try args.appendSlice(gpa, &.{
        "--shell-integration=none",
        // The host decides when to close.
        "--wait-after-command=true",
        // A host that collects frames owns their pacing, and expects the
        // colors programs asked for rather than their Display P3 values.
        if (opts.native_layer) "--window-vsync=true" else "--window-vsync=false",
        if (opts.native_layer) "--window-colorspace=srgb" else "--window-colorspace=display-p3",
        if (opts.crt_effect) "--crt-effect=true" else "--crt-effect=false",
        switch (opts.shader_animation) {
            0 => "--custom-shader-animation=false",
            1 => "--custom-shader-animation=true",
            2 => "--custom-shader-animation=always",
            else => return error.InvalidAnimation,
        },
    });
    const terminfo: ?[]const u8 = if (opts.terminfo) |dir|
        try std.fmt.allocPrint(gpa, "--env=TERMINFO={s}", .{dir})
    else
        null;
    defer if (terminfo) |arg| gpa.free(arg);
    if (terminfo) |arg| try args.appendSlice(gpa, &.{ "--env=TERM=xterm-ghostty", arg });
    if (opts.argc > 0) {
        try args.append(gpa, "-e");
        for (opts.argv.?[0..opts.argc]) |arg| try args.append(gpa, std.mem.span(arg));
    }
    var iter = cli_args.sliceIterator(args.items);
    try config.loadIter(gpa, &iter);

    try config.finalize();
    if (!config._diagnostics.empty()) {
        for (config._diagnostics.items()) |diag| log.err("config {s}: {s}", .{ diag.key, diag.message });
        return error.InvalidConfig;
    }
    return config;
}

var live: std.atomic.Value(bool) = .init(false);
var program_name = "xtty".*;
var program_argv = [_][*:0]u8{&program_name};

export fn ghostty_engine_abi_version() u32 {
    return abi_version;
}

/// For each struct below in order: its size, then the offset of each field.
/// Callers compare this with their own declarations.
const layout = layout: {
    var values: []const u32 = &.{};
    for ([_]type{ Options, Rect, Frame, Snapshot, ImePoint, Bytes, Key }) |T| {
        values = values ++ [_]u32{@sizeOf(T)};
        for (std.meta.fieldNames(T)) |name| values = values ++ [_]u32{@offsetOf(T, name)};
    }
    break :layout values;
};

export fn ghostty_engine_layout(len: *usize) [*]const u32 {
    len.* = layout.len;
    return layout.ptr;
}

pub export fn ghostty_engine_new(opts: *const Options, out: *?*Engine) Status {
    out.* = null;
    if (opts.abi_version != abi_version or
        opts.shader_animation > 2 or
        (opts.native_layer and build_config.renderer != .metal) or
        opts.width == 0 or opts.height == 0 or
        (opts.argc > 0 and opts.argv == null) or
        !(std.math.isFinite(opts.scale) and opts.scale > 0)) return .invalid_argument;
    if (opts.metal_source) |ptr| {
        if (build_config.renderer != .metal or opts.crt_effect or ptr[0] == 0 or
            !std.unicode.utf8ValidateSlice(std.mem.span(ptr))) return .invalid_argument;
    }
    if (live.swap(true, .acq_rel)) return .already_exists;

    global.init(.{ .c = .{
        .argc = program_argv.len,
        .argv = &program_argv,
        .environ = .{ .block = .{ .slice = std.c.environ[0..env_len: {
            var len: usize = 0;
            while (std.c.environ[len]) |_| : (len += 1) {}
            break :env_len len;
        } :null] } },
    } }) catch {
        live.store(false, .release);
        return .failed;
    };
    out.* = Engine.create(opts) catch |err| {
        log.err("engine creation failed err={}", .{err});
        global.deinit();
        live.store(false, .release);
        return .failed;
    };
    return .ok;
}

pub export fn ghostty_engine_free(engine: *Engine) void {
    engine.destroy();
    global.deinit();
    live.store(false, .release);
}

/// Process pending engine messages. Call after each wakeup.
pub export fn ghostty_engine_tick(engine: *Engine) Status {
    if (engine.app.metal_failed.load(.acquire)) return .failed;
    engine.core_app.tick() catch |err| {
        log.err("tick failed err={}", .{err});
        return .failed;
    };
    return .ok;
}

/// The CALayer the engine draws into, for the host to put into a view. Null
/// without native_layer. The engine keeps a reference until it is freed.
pub export fn ghostty_engine_layer(engine: *Engine) ?*anyopaque {
    if (comptime build_config.renderer != .metal) return null;
    if (engine.surface.export_frames) return null;
    return engine.surface.core_surface.renderer.api.layer.layer.value;
}

/// Follow the refresh rate of the display with this CGDirectDisplayID.
pub export fn ghostty_engine_display(engine: *Engine, display: u32) void {
    if (comptime build_config.renderer != .metal) return;
    const thread = &engine.surface.core_surface.renderer_thread;
    _ = thread.mailbox.push(global.io(), .{ .macos_display_id = display }, .{ .forever = {} });
    thread.wakeup.notify() catch |err| log.warn("display change not delivered err={}", .{err});
}

/// Take the newest completed frame. Returns false, leaving the previous frame
/// valid, when none completed since the last call.
export fn ghostty_engine_take_frame(engine: *Engine, out: *Frame) bool {
    const taken = engine.surface.core_surface.renderer.takeFrame() orelse return false;
    if (engine.frame) |old| old.deinit();
    engine.frame = taken;
    const mem = taken.memory;

    engine.damage.clearRetainingCapacity();
    const damaged = if (mem.damage) |rects| damaged: {
        engine.damage.ensureTotalCapacity(global.alloc(), rects.len) catch break :damaged false;
        for (rects) |rect| engine.damage.appendAssumeCapacity(.{
            .x = rect.x,
            .y = rect.y,
            .width = rect.width,
            .height = rect.height,
        });
        break :damaged true;
    } else false;

    out.* = .{
        .pixels = mem.pixels.ptr,
        .pixels_len = mem.pixels.len,
        .width = mem.width,
        .height = mem.height,
        .revision = mem.revision,
        .damage = if (damaged) engine.damage.items.ptr else null,
        .damage_len = if (damaged) engine.damage.items.len else 0,
    };
    return true;
}

pub export fn ghostty_engine_snapshot(engine: *Engine, out: *Snapshot) void {
    const surface = &engine.surface;
    const size = surface.core_surface.size;
    const grid = size.grid();
    out.* = .{
        .bells = engine.app.bells,
        .columns = grid.columns,
        .rows = grid.rows,
        .cell_width = size.cell.width,
        .cell_height = size.cell.height,
        .child_exited = surface.core_surface.child_exited,
        .close_requested = surface.close_requested or engine.app.quit_requested,
        .paste_requested = surface.paste_requested,
        .mouse_shape = @backingInt(engine.app.mouse_shape),
    };
}

pub const TextKind = enum(c_int) { screen = 0, selection = 1 };

/// The visible text, or the selected text, for accessibility. Reading it
/// blocks the terminal, so do not poll it. Null when nothing is selected.
pub export fn ghostty_engine_text(engine: *Engine, kind: c_int) Bytes {
    const none: Bytes = .{ .ptr = null, .len = 0 };
    const which = std.enums.fromInt(TextKind, kind) orelse return none;
    const alloc = global.alloc();
    const text = switch (which) {
        .screen => engine.surface.visibleText(alloc),
        .selection => engine.surface.core_surface.selectionString(alloc),
    } catch |err| {
        log.warn("reading text failed err={}", .{err});
        return none;
    };
    if (engine.text) |old| alloc.free(old);
    engine.text = text;
    const bytes = text orelse return none;
    return .{ .ptr = bytes.ptr, .len = bytes.len };
}

/// The title the program set. Null until it sets one.
pub export fn ghostty_engine_title(engine: *Engine) Bytes {
    const title = engine.surface.title orelse return .{ .ptr = null, .len = 0 };
    return .{ .ptr = title.ptr, .len = title.len };
}

pub export fn ghostty_engine_resize(engine: *Engine, width: u32, height: u32, scale: f32) Status {
    if (width == 0 or height == 0 or !(std.math.isFinite(scale) and scale > 0)) return .invalid_argument;
    engine.surface.resize(
        .{ .width = width, .height = height },
        .{ .x = scale, .y = scale },
    ) catch |err| {
        log.err("resize failed err={}", .{err});
        return .failed;
    };
    return .ok;
}

pub export fn ghostty_engine_focus(engine: *Engine, focused: bool) Status {
    engine.core_app.focusEvent(focused);
    if (engine.app.sound) |sound| sound.setFocused(focused);
    engine.surface.core_surface.focusCallback(focused) catch |err| {
        log.err("focus failed err={}", .{err});
        return .failed;
    };
    return .ok;
}

pub export fn ghostty_engine_key(engine: *Engine, key: *const Key) Status {
    const text: []const u8 = if (key.text_len == 0) "" else (key.text orelse return .invalid_argument)[0..key.text_len];
    const event: input.KeyEvent = .{
        .action = std.enums.fromInt(input.Action, key.action) orelse return .invalid_argument,
        .key = if (key.text_only) .unidentified else physicalKey(key.keycode),
        .mods = @bitCast(key.mods),
        .consumed_mods = @bitCast(key.consumed_mods),
        .composing = key.composing,
        .utf8 = text,
        .unshifted_codepoint = std.math.cast(u21, key.unshifted_codepoint) orelse return .invalid_argument,
    };
    if (!std.unicode.utf8ValidateSlice(text)) return .invalid_argument;
    _ = engine.surface.core_surface.keyCallback(event) catch |err| {
        log.err("key failed err={}", .{err});
        return .failed;
    };
    return .ok;
}

/// Report a physical key for its sound, before anything can consume the event.
/// keycode is native. action is a value of sound.Action, and flags are the raw
/// macOS event flags, which only the flags_changed action reads.
pub export fn ghostty_engine_sound_key(engine: *Engine, keycode: u32, action: c_int, repeat: bool, flags: u64) void {
    const sound = engine.app.sound orelse return;
    const code = input.keycodes.macKeycode(physicalKey(keycode)) orelse return;
    sound.key(code, std.enums.fromInt(soundpkg.Action, action) orelse return, repeat, flags);
}

/// Whether any part of the window can be seen. Rendering pauses while not.
pub export fn ghostty_engine_visible(engine: *Engine, visible: bool) Status {
    engine.surface.core_surface.occlusionCallback(visible) catch |err| {
        log.err("visibility failed err={}", .{err});
        return .failed;
    };
    return .ok;
}

fn physicalKey(keycode: u32) input.Key {
    for (input.keycodes.entries) |entry| {
        if (entry.native == keycode) return entry.key;
    }
    return .unidentified;
}

/// The modifiers to use when translating a key press to text. This removes
/// Option on macOS when it acts as Alt.
pub export fn ghostty_engine_translation_mods(engine: *Engine, mods: u16) u16 {
    const all: input.Mods = @bitCast(mods);
    return @bitCast(all.translation(
        engine.surface.core_surface.config.macos_option_as_alt orelse
            engine.app.keyboardLayout().detectOptionAsAlt(),
    ));
}

/// Show uncommitted input method text at the cursor. Empty text clears it.
pub export fn ghostty_engine_preedit(engine: *Engine, text: ?[*]const u8, len: usize) Status {
    const bytes: ?[]const u8 = if (len == 0) null else (text orelse return .invalid_argument)[0..len];
    if (bytes) |v| if (!std.unicode.utf8ValidateSlice(v)) return .invalid_argument;
    engine.surface.core_surface.preeditCallback(bytes) catch |err| {
        log.err("preedit failed err={}", .{err});
        return .failed;
    };
    return .ok;
}

pub export fn ghostty_engine_ime_point(engine: *Engine, out: *ImePoint) void {
    const point = engine.surface.core_surface.imePoint();
    out.* = .{ .x = point.x, .y = point.y, .width = point.width, .height = point.height };
}

/// Position in physical pixels from the top left corner. Negative means the
/// pointer left the surface.
pub export fn ghostty_engine_mouse_move(engine: *Engine, x: f32, y: f32, mods: u16) Status {
    if (!std.math.isFinite(x) or !std.math.isFinite(y)) return .invalid_argument;
    engine.surface.mouseMove(.{ .x = x, .y = y }, @bitCast(mods)) catch |err| {
        log.err("mouse move failed err={}", .{err});
        return .failed;
    };
    return .ok;
}

/// button is a value of input.MouseButton.
pub export fn ghostty_engine_mouse_button(engine: *Engine, button: c_int, pressed: bool, mods: u16) Status {
    _ = engine.surface.core_surface.mouseButtonCallback(
        if (pressed) .press else .release,
        std.enums.fromInt(input.MouseButton, button) orelse return .invalid_argument,
        @bitCast(mods),
    ) catch |err| {
        log.err("mouse button failed err={}", .{err});
        return .failed;
    };
    return .ok;
}

/// Offsets are pixels when precise and wheel steps otherwise.
pub export fn ghostty_engine_scroll(engine: *Engine, x: f64, y: f64, precise: bool) Status {
    if (!std.math.isFinite(x) or !std.math.isFinite(y)) return .invalid_argument;
    engine.surface.core_surface.scrollCallback(x, y, .{ .precision = precise }) catch |err| {
        log.err("scroll failed err={}", .{err});
        return .failed;
    };
    return .ok;
}

/// Send clipboard text to the program and clear Snapshot.paste_requested.
pub export fn ghostty_engine_paste(engine: *Engine, text: ?[*]const u8, len: usize, confirmed: bool) Status {
    engine.surface.paste_requested = false;
    const bytes: []const u8 = if (len == 0) "" else (text orelse return .invalid_argument)[0..len];
    engine.surface.core_surface.completeClipboardRequest(.{ .paste = .standard }, .{
        .contents = &.{.{ .mime = "text/plain", .data = bytes }},
        .confirmed = confirmed,
    }) catch |err| switch (err) {
        error.UnsafePaste => return .unsafe_paste,
        else => {
            log.err("paste failed err={}", .{err});
            return .failed;
        },
    };
    return .ok;
}

/// Text the terminal copied since the last call. Null when there is none.
pub export fn ghostty_engine_take_copied(engine: *Engine) Bytes {
    const alloc = global.alloc();
    if (engine.copied) |old| alloc.free(old);
    engine.copied = engine.surface.copied;
    engine.surface.copied = null;
    const text = engine.copied orelse return .{ .ptr = null, .len = 0 };
    return .{ .ptr = text.ptr, .len = text.len };
}

/// Parse bytes as if the child had written them.
export fn ghostty_engine_feed(engine: *Engine, bytes: [*]const u8, len: usize) void {
    if (len == 0) return;
    engine.surface.core_surface.io.processOutput(bytes[0..len]);
}

comptime {
    _ = @import("quirks_memset.zig");
}
