const std = @import("std");
const Allocator = std.mem.Allocator;
const posix = std.posix;
const linux = std.os.linux;
const libc = std.c;
const wayland = @import("wayland");
const wl = wayland.client.wl;
const xdg = wayland.client.xdg;
const wp = wayland.client.wp;
const zwp = wayland.client.zwp;

const shm_format = @import("shm_format.zig");
const seat_mod = @import("seat.zig");
const Seat = seat_mod.Seat;
const SeatEvents = seat_mod.SeatEvents;
const Clipboard = @import("clipboard.zig").Clipboard;
const text_input = @import("text_input.zig");
const TextInput = text_input.TextInput;

const log = std.log.scoped(.wayland);

pub const Globals = struct {
    compositor: ?*wl.Compositor = null,
    shm: ?*wl.Shm = null,
    shm_formats: shm_format.Advertised = .{},
    wm_base: ?*xdg.WmBase = null,
    seat: ?*wl.Seat = null,
    seat_name: ?u32 = null,
    data_device_manager: ?*wl.DataDeviceManager = null,
    data_device_manager_name: ?u32 = null,
    fractional_manager: ?*wp.FractionalScaleManagerV1 = null,
    viewporter: ?*wp.Viewporter = null,
    text_input_manager: ?*zwp.TextInputManagerV3 = null,
    text_input_manager_name: ?u32 = null,

    pub fn deinit(self: *Globals) void {
        _ = self;
    }
};

pub const OutputInfo = struct {
    output: *wl.Output,
    name: u32,
    scale: i32 = 1,
};

/// The Wayland connection. It is initialized in place because the
/// registry listener keeps a pointer to it for the connection's lifetime,
/// and it creates the seat at bind time so the seat's initial
/// capabilities event reaches a listener.
pub const Connection = struct {
    display: *wl.Display,
    registry: *wl.Registry,
    globals: Globals,
    outputs: std.ArrayListUnmanaged(*OutputInfo) = .empty,
    seat: ?*Seat,
    seat_events: SeatEvents,
    clipboard: ?Clipboard = null,
    ime: ?*TextInput = null,
    ime_events: text_input.ImeEvents,
    poll_fds: std.ArrayListUnmanaged(posix.pollfd) = .empty,
    wake_fd: posix.fd_t,
    alloc: Allocator,

    pub fn connect(
        self: *Connection,
        alloc: Allocator,
        seat_events: SeatEvents,
        ime_events: text_input.ImeEvents,
    ) !void {
        {
            const display = try wl.Display.connect(null);
            errdefer display.disconnect();
            const registry = try display.getRegistry();
            errdefer registry.destroy();
            const wake_fd = libc.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
            if (wake_fd < 0) return error.EventFdFailed;
            self.* = .{
                .display = display,
                .registry = registry,
                .globals = .{},
                .seat = null,
                .seat_events = seat_events,
                .ime_events = ime_events,
                .wake_fd = wake_fd,
                .alloc = alloc,
            };
        }
        errdefer self.disconnect();
        self.registry.setListener(*Connection, onRegistryEvent, self);
        try roundtrip(self);
        try roundtrip(self);
        if (self.globals.compositor == null) return error.NoCompositor;
        if (self.globals.shm == null) return error.NoShm;
        if (shm_format.Format.select(self.globals.shm_formats) == null) return error.NoShmFormat;
        if (self.globals.wm_base == null) return error.NoXdgWmBase;
    }

    pub fn disconnect(self: *Connection) void {
        self.deinitTextInput();
        if (self.clipboard) |*clipboard| {
            clipboard.deinit();
            self.clipboard = null;
        }
        if (self.seat) |st| st.deinit();
        self.seat = null;
        for (self.outputs.items) |info| {
            info.output.release();
            self.alloc.destroy(info);
        }
        self.outputs.deinit(self.alloc);
        if (self.globals.wm_base) |v| v.destroy();
        if (self.globals.seat) |v| v.release();
        if (self.globals.data_device_manager) |v| v.destroy();
        if (self.globals.text_input_manager) |v| v.destroy();
        if (self.globals.shm) |v| v.destroy();
        if (self.globals.compositor) |v| v.destroy();
        if (self.globals.fractional_manager) |v| v.destroy();
        if (self.globals.viewporter) |v| v.destroy();
        self.registry.destroy();
        self.display.disconnect();
        _ = libc.close(self.wake_fd);
        self.poll_fds.deinit(self.alloc);
        self.globals.deinit();
    }

    /// Wake a `wait` in progress. Safe to call from any thread.
    pub fn wake(self: *Connection) void {
        const one: u64 = 1;
        _ = libc.write(self.wake_fd, std.mem.asBytes(&one), @sizeOf(u64));
    }

    /// Dispatch queued events, then block until the compositor sends more,
    /// `wake` is called, or `timeout_ms` passes, and dispatch what arrived.
    /// Fails when the compositor connection is lost.
    pub fn wait(self: *Connection, timeout_ms: i32) !void {
        while (!self.display.prepareRead()) {
            if (self.display.dispatchPending() != .SUCCESS) return error.DispatchFailed;
        }
        var timeout = timeout_ms;
        if (self.seat) |seat| if (seat.repeatTimeoutMs()) |repeat_ms| {
            timeout = if (timeout < 0) repeat_ms else @min(timeout, repeat_ms);
        };
        const events: i16 = switch (self.display.flush()) {
            .SUCCESS => linux.POLL.IN,
            // The socket is full. Return once the rest can be sent.
            .AGAIN => linux.POLL.IN | linux.POLL.OUT,
            else => {
                self.display.cancelRead();
                return error.FlushFailed;
            },
        };
        self.poll_fds.clearRetainingCapacity();
        try self.poll_fds.append(self.alloc, .{
            .fd = self.display.getFd(),
            .events = events,
            .revents = 0,
        });
        try self.poll_fds.append(self.alloc, .{
            .fd = self.wake_fd,
            .events = linux.POLL.IN,
            .revents = 0,
        });
        if (self.clipboard) |*clipboard| {
            try clipboard.appendPollFds(self.alloc, &self.poll_fds);
        }
        _ = posix.poll(self.poll_fds.items, timeout) catch |err| {
            self.display.cancelRead();
            return err;
        };
        if (self.poll_fds.items[0].revents & linux.POLL.IN != 0) {
            if (self.display.readEvents() != .SUCCESS) return error.ReadFailed;
        } else {
            self.display.cancelRead();
            if (self.poll_fds.items[0].revents & (linux.POLL.HUP | linux.POLL.ERR) != 0) return error.ConnectionLost;
        }
        if (self.poll_fds.items[1].revents & linux.POLL.IN != 0) {
            var count: u64 = 0;
            _ = libc.read(self.wake_fd, std.mem.asBytes(&count), @sizeOf(u64));
        }
        if (self.display.dispatchPending() != .SUCCESS) return error.DispatchFailed;
        if (self.seat) |seat| seat.tickRepeat();
        if (self.clipboard) |*clipboard| clipboard.service();
    }

    pub fn flush(self: *Connection) void {
        _ = self.display.flush();
    }

    pub fn clipboardState(self: *Connection) ?*Clipboard {
        if (self.clipboard) |*clipboard| return clipboard;
        return null;
    }

    pub fn serial(self: *const Connection) u32 {
        return if (self.seat) |seat| seat.last_serial else 0;
    }

    pub fn refreshInputMethod(self: *Connection) void {
        if (self.ime) |ime| ime.refreshCursorRect();
    }

    fn deinitTextInput(self: *Connection) void {
        const ime = self.ime orelse return;
        self.ime = null;
        ime.destroy();
    }

    fn initTextInput(self: *Connection) !void {
        if (self.ime != null) return;
        const manager = self.globals.text_input_manager orelse return;
        const seat = self.globals.seat orelse return;
        self.ime = try TextInput.create(self.alloc, manager, seat, self.ime_events);
    }

    fn initClipboard(self: *Connection) !void {
        if (self.clipboard != null) return;
        const manager = self.globals.data_device_manager orelse return;
        const seat = self.seat orelse return;

        self.clipboard = .{
            .alloc = self.alloc,
            .manager = manager,
            .seat = seat,
        };
        if (self.clipboard) |*clipboard| {
            clipboard.init() catch |err| {
                self.clipboard = null;
                return err;
            };
        }
    }
};

fn roundtrip(conn: *Connection) !void {
    const e = conn.display.roundtrip();
    if (e != .SUCCESS) return error.RoundtripFailed;
}

fn onRegistryEvent(
    registry: *wl.Registry,
    event: wl.Registry.Event,
    conn: *Connection,
) void {
    switch (event) {
        .global => |g| {
            bindGlobal(conn, registry, g.name, g.interface, g.version) catch |err| {
                log.warn("bind {s} failed err={}", .{ g.interface, err });
            };
        },
        .global_remove => |g| {
            for (conn.outputs.items, 0..) |info, i| {
                if (info.name != g.name) continue;
                info.output.release();
                conn.alloc.destroy(info);
                _ = conn.outputs.swapRemove(i);
                break;
            }
            if (conn.globals.seat_name == @as(?u32, g.name)) {
                conn.deinitTextInput();
                if (conn.clipboard) |*clipboard| {
                    clipboard.deinit();
                    conn.clipboard = null;
                }
                if (conn.seat) |st| {
                    st.deinit();
                    conn.seat = null;
                }
                if (conn.globals.seat) |v| {
                    v.release();
                    conn.globals.seat = null;
                }
                conn.globals.seat_name = null;
            }
            if (conn.globals.text_input_manager_name == @as(?u32, g.name)) {
                conn.deinitTextInput();
                if (conn.globals.text_input_manager) |v| {
                    v.destroy();
                    conn.globals.text_input_manager = null;
                }
                conn.globals.text_input_manager_name = null;
            }
            if (conn.globals.data_device_manager_name == @as(?u32, g.name)) {
                if (conn.clipboard) |*clipboard| {
                    clipboard.deinit();
                    conn.clipboard = null;
                }
                if (conn.globals.data_device_manager) |v| {
                    v.destroy();
                    conn.globals.data_device_manager = null;
                }
                conn.globals.data_device_manager_name = null;
            }
        },
    }
}

fn bindGlobal(
    conn: *Connection,
    registry: *wl.Registry,
    name: u32,
    iface: [*:0]const u8,
    version: u32,
) !void {
    const span = std.mem.span(iface);
    if (std.mem.eql(u8, span, "wl_compositor")) {
        if (conn.globals.compositor != null) return;
        conn.globals.compositor = try registry.bind(
            name,
            wl.Compositor,
            @min(version, 6),
        );
    } else if (std.mem.eql(u8, span, "wl_output")) {
        if (version < 2) return;
        const info = try conn.alloc.create(OutputInfo);
        errdefer conn.alloc.destroy(info);
        const output = try registry.bind(name, wl.Output, @min(version, 3));
        errdefer output.release();
        info.* = .{ .output = output, .name = name };
        try conn.outputs.append(conn.alloc, info);
        output.setListener(*OutputInfo, onOutputEvent, info);
    } else if (std.mem.eql(u8, span, "wl_shm")) {
        if (conn.globals.shm != null) return;
        const shm = try registry.bind(name, wl.Shm, @min(version, 1));
        shm.setListener(*Globals, onShmEvent, &conn.globals);
        conn.globals.shm = shm;
    } else if (std.mem.eql(u8, span, "xdg_wm_base")) {
        if (conn.globals.wm_base != null) return;
        const wm: *xdg.WmBase = try registry.bind(
            name,
            xdg.WmBase,
            @min(version, 6),
        );
        wm.setListener(*xdg.WmBase, onWmBaseEvent, wm);
        conn.globals.wm_base = wm;
    } else if (std.mem.eql(u8, span, "wl_seat")) {
        if (conn.globals.seat != null) return;
        const wl_seat: *wl.Seat = try registry.bind(name, wl.Seat, @min(version, 9));
        conn.globals.seat = wl_seat;
        conn.globals.seat_name = name;
        conn.seat = try Seat.init(conn.alloc, wl_seat, conn.seat_events);
        try conn.initClipboard();
        try conn.initTextInput();
    } else if (std.mem.eql(u8, span, "wl_data_device_manager")) {
        if (conn.globals.data_device_manager != null) return;
        conn.globals.data_device_manager = try registry.bind(
            name,
            wl.DataDeviceManager,
            @min(version, 3),
        );
        conn.globals.data_device_manager_name = name;
        try conn.initClipboard();
    } else if (std.mem.eql(u8, span, "wp_fractional_scale_manager_v1")) {
        if (conn.globals.fractional_manager != null) return;
        conn.globals.fractional_manager = try registry.bind(
            name,
            wp.FractionalScaleManagerV1,
            @min(version, 1),
        );
    } else if (std.mem.eql(u8, span, "zwp_text_input_manager_v3")) {
        if (conn.globals.text_input_manager != null) return;
        conn.globals.text_input_manager = try registry.bind(
            name,
            zwp.TextInputManagerV3,
            @min(version, 1),
        );
        conn.globals.text_input_manager_name = name;
        try conn.initTextInput();
    } else if (std.mem.eql(u8, span, "wp_viewporter")) {
        if (conn.globals.viewporter != null) return;
        conn.globals.viewporter = try registry.bind(
            name,
            wp.Viewporter,
            @min(version, 1),
        );
    }
}

fn onOutputEvent(_: *wl.Output, event: wl.Output.Event, info: *OutputInfo) void {
    switch (event) {
        .scale => |s| info.scale = s.factor,
        else => {},
    }
}

fn onShmEvent(_: *wl.Shm, event: wl.Shm.Event, globals: *Globals) void {
    switch (event) {
        .format => |f| switch (f.format) {
            .abgr8888 => globals.shm_formats.abgr8888 = true,
            .argb8888 => globals.shm_formats.argb8888 = true,
            else => {},
        },
    }
}

fn onWmBaseEvent(
    wm: *xdg.WmBase,
    event: xdg.WmBase.Event,
    data: *xdg.WmBase,
) void {
    _ = data;
    switch (event) {
        .ping => |p| wm.pong(p.serial),
    }
}

pub fn outputScale(conn: *const Connection, output: *wl.Output) ?i32 {
    for (conn.outputs.items) |info| {
        if (info.output == output) return info.scale;
    }
    return null;
}
