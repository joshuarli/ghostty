//! Static C ABI over the full terminal surface: PTY, terminal, input
//! encoding, fonts and renderer. XTTY links this as libghostty-engine.a.
//!
//! Contract:
//! - One engine per process. It installs process-wide state: SIGPIPE is
//!   ignored, the locale is set, and the environment is read.
//! - Every function runs on the thread that created the engine. Only the
//!   wakeup callback runs elsewhere, and it must not call the engine.
//! - Memory returned through a pointer belongs to the engine and stays
//!   valid until the next take_frame or destroy.
//! - Nothing unwinds across the boundary.

const std = @import("std");
const builtin = @import("builtin");
const apprt = @import("apprt.zig");
const CoreApp = @import("App.zig");
const Config = @import("config.zig").Config;
const cli_args = @import("cli.zig").args;
const global = @import("global.zig");
const input = @import("input.zig");
const renderer = @import("renderer.zig");
const host = apprt.host;

const log = std.log.scoped(.engine);

pub const std_options = @import("main_ghostty.zig").std_options;

/// Changes whenever a function signature or struct layout here changes.
pub const abi_version: u32 = 1;

pub const Status = enum(c_int) {
    ok = 0,
    invalid_argument = 1,
    already_exists = 2,
    failed = 3,
};

pub const Options = extern struct {
    /// Must equal the version the caller was written against.
    abi_version: u32,
    /// Surface size in physical pixels.
    width: u32,
    height: u32,
    /// Physical pixels per logical pixel.
    scale: f32,
    /// Program and arguments. Copied.
    argv: [*]const [*:0]const u8,
    argc: usize,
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

pub const State = extern struct {
    bells: u64,
    columns: u32,
    rows: u32,
    cell_width: u32,
    cell_height: u32,
    child_exited: bool,
    close_requested: bool,
};

pub const Key = extern struct {
    /// Position in input.Key.
    key: c_int,
    /// 0 release, 1 press, 2 repeat.
    action: c_int,
    /// Bits of input.Mods.
    mods: u16,
    consumed_mods: u16,
    unshifted_codepoint: u32,
    text: ?[*]const u8,
    text_len: usize,
    composing: bool,
};

pub const Engine = struct {
    core_app: *CoreApp,
    app: host.App,
    surface: host.Surface,
    frame: ?renderer.Renderer.ExportedFrame = null,
    damage: std.ArrayList(Rect) = .empty,

    fn create(opts: *const Options) !*Engine {
        const alloc = global.alloc();
        const self = try alloc.create(Engine);
        errdefer alloc.destroy(self);

        const core_app = try CoreApp.create(alloc);
        errdefer core_app.destroy();

        self.* = .{ .core_app = core_app, .app = undefined, .surface = undefined };
        {
            var config = try hostConfig(alloc, opts.argv[0..opts.argc]);
            errdefer config.deinit();
            self.app.init(core_app, config, if (opts.wakeup) |func| .{
                .func = func,
                .userdata = opts.userdata,
            } else null);
        }
        errdefer self.app.terminate();

        try self.surface.init(
            &self.app,
            .{ .width = opts.width, .height = opts.height },
            .{ .x = opts.scale, .y = opts.scale },
        );
        return self;
    }

    fn destroy(self: *Engine) void {
        const alloc = global.alloc();
        self.surface.deinit();
        if (self.frame) |frame| frame.deinit();
        self.damage.deinit(alloc);
        self.app.terminate();
        self.core_app.destroy();
        alloc.destroy(self);
    }
};

/// The compiled defaults, the embedded theme and the command. Nothing is read
/// from the user's files, so the same build and command behave the same
/// everywhere. Every value goes through the argument parser because the config
/// rebuilds itself by replaying arguments.
fn hostConfig(gpa: std.mem.Allocator, argv: []const [*:0]const u8) !Config {
    var config = try Config.default(gpa);
    errdefer config.deinit();

    var theme: std.Io.Reader = .fixed(@embedFile("personal_theme"));
    var theme_lines: cli_args.LineIterator = .init(&theme);
    try config.loadIter(gpa, &theme_lines);

    var args: std.ArrayList([]const u8) = .empty;
    defer args.deinit(gpa);
    try args.appendSlice(gpa, &.{
        "--theme=",
        "--shell-integration=none",
        // The host decides when to close.
        "--wait-after-command=true",
        // The host presents frames, so it owns pacing.
        "--window-vsync=false",
        "-e",
    });
    for (argv) |arg| try args.append(gpa, std.mem.span(arg));
    var iter = cli_args.sliceIterator(args.items);
    try config.loadIter(gpa, &iter);

    try config.finalize();
    if (!config._diagnostics.empty()) return error.InvalidConfig;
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
    for ([_]type{ Options, Rect, Frame, State, Key }) |T| {
        values = values ++ [_]u32{@sizeOf(T)};
        for (std.meta.fieldNames(T)) |name| values = values ++ [_]u32{@offsetOf(T, name)};
    }
    break :layout values;
};

export fn ghostty_engine_layout(len: *usize) [*]const u32 {
    len.* = layout.len;
    return layout.ptr;
}

export fn ghostty_engine_new(opts: *const Options, out: *?*Engine) Status {
    out.* = null;
    if (opts.abi_version != abi_version or
        opts.width == 0 or opts.height == 0 or opts.argc == 0 or
        !(std.math.isFinite(opts.scale) and opts.scale > 0)) return .invalid_argument;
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

export fn ghostty_engine_free(engine: *Engine) void {
    engine.destroy();
    global.deinit();
    live.store(false, .release);
}

/// Process pending engine messages. Call after each wakeup.
export fn ghostty_engine_tick(engine: *Engine) Status {
    engine.core_app.tick() catch |err| {
        log.err("tick failed err={}", .{err});
        return .failed;
    };
    return .ok;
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

export fn ghostty_engine_state(engine: *Engine, out: *State) void {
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
    };
}

export fn ghostty_engine_resize(engine: *Engine, width: u32, height: u32, scale: f32) Status {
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

export fn ghostty_engine_focus(engine: *Engine, focused: bool) Status {
    engine.core_app.focusEvent(focused);
    engine.surface.core_surface.focusCallback(focused) catch |err| {
        log.err("focus failed err={}", .{err});
        return .failed;
    };
    return .ok;
}

export fn ghostty_engine_key(engine: *Engine, key: *const Key) Status {
    const text: []const u8 = if (key.text) |ptr| ptr[0..key.text_len] else "";
    const event: input.KeyEvent = .{
        .action = std.enums.fromInt(input.Action, key.action) orelse return .invalid_argument,
        .key = std.enums.fromInt(input.Key, key.key) orelse return .invalid_argument,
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

/// Parse bytes as if the child had written them.
export fn ghostty_engine_feed(engine: *Engine, bytes: [*]const u8, len: usize) void {
    if (len == 0) return;
    engine.surface.core_surface.io.processOutput(bytes[0..len]);
}

comptime {
    _ = @import("quirks_memset.zig");
}
