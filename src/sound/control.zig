//! Runtime mute control over a local Unix-domain socket. Mute policy lives in
//! mute.zig.
//!
//! One request per connection: "GMU1" and one command byte, followed by a
//! write-side shutdown. The response is "GMU1" and ASCII '0' or '1'. The worker
//! blocks in poll, and every transaction has one absolute deadline.
const std = @import("std");
const builtin = @import("builtin");
const c = std.c;
const linux = std.os.linux;
const testing = std.testing;
const Allocator = std.mem.Allocator;
pub const mute = @import("mute.zig");

const log = std.log.scoped(.sound);
const is_linux = builtin.os.tag == .linux;

const default_prefix = "/tmp/ghostty-mute-";
const magic = "GMU1";
const io_timeout_ms = 750;
const discovery_timeout_ms = 2000;
const path_cap = @typeInfo(@FieldType(c.sockaddr.un, "path")).array.len;

const Path = [path_cap:0]u8;

const Error = error{
    AccessDenied,
    AddressInUse,
    Canceled,
    ConnectionRefused,
    InvalidReply,
    NameTooLong,
    NotFound,
    PathExists,
    PeerClosed,
    PendingConnect,
    PermissionDenied,
    SystemError,
    TimedOut,
    WouldBlock,
};

/// The result of a libc call, or the error that errno names.
fn check(result: anytype) Error!usize {
    return switch (c.errno(result)) {
        .SUCCESS => @intCast(result),
        .ACCES => error.AccessDenied,
        .ADDRINUSE => error.AddressInUse,
        .AGAIN, .INTR => error.WouldBlock,
        .CONNREFUSED => error.ConnectionRefused,
        .EXIST => error.PathExists,
        .INPROGRESS => error.PendingConnect,
        .NOENT => error.NotFound,
        .CONNRESET, .PIPE => error.PeerClosed,
        .PERM => error.PermissionDenied,
        else => |errno| {
            log.warn("runtime mute control: {t}", .{errno});
            return error.SystemError;
        },
    };
}

fn nowMs() i64 {
    var now: c.timespec = undefined;
    // Fails only for a clock that does not exist.
    std.debug.assert(c.clock_gettime(.MONOTONIC, &now) == 0);
    return @as(i64, now.sec) * 1000 + @divTrunc(now.nsec, 1_000_000);
}

/// Waits until `fd` has one of `events`. A readable `cancel` cancels the wait.
fn waitReady(fd: c.fd_t, events: i16, cancel: ?c.fd_t, deadline: i64) Error!void {
    var fds = [_]c.pollfd{
        .{ .fd = fd, .events = events, .revents = 0 },
        // poll ignores a negative descriptor.
        .{ .fd = cancel orelse -1, .events = c.POLL.IN, .revents = 0 },
    };
    while (true) {
        const remaining = deadline - nowMs();
        if (remaining <= 0) return error.TimedOut;
        const ready = check(c.poll(&fds, fds.len, @intCast(remaining))) catch |err| switch (err) {
            error.WouldBlock => continue,
            else => return err,
        };
        if (ready == 0) return error.TimedOut;
        if (fds[1].revents != 0) return error.Canceled;
        // A hangup is useful: recv must see the end, not wait for the deadline.
        if (fds[0].revents & (events | c.POLL.HUP | c.POLL.ERR) != 0) return;
        return error.SystemError;
    }
}

fn configure(fd: c.fd_t) Error!void {
    const nonblock: u32 = @bitCast(c.O{ .NONBLOCK = true });
    const fd_flags = try check(c.fcntl(fd, c.F.GETFD));
    _ = try check(c.fcntl(fd, c.F.SETFD, @as(c_int, @intCast(fd_flags | c.FD_CLOEXEC))));
    const flags = try check(c.fcntl(fd, c.F.GETFL));
    _ = try check(c.fcntl(fd, c.F.SETFL, @as(c_int, @intCast(flags | nonblock))));
}

/// Makes a write to a vanished peer return an error where send has no flag for
/// that.
fn refuseSignals(fd: c.fd_t) Error!void {
    if (is_linux) return;
    const yes: c_int = 1;
    _ = try check(c.setsockopt(fd, c.SOL.SOCKET, c.SO.NOSIGPIPE, &yes, @sizeOf(c_int)));
}

fn newSocket() Error!c.fd_t {
    const flags: c_uint = c.SOCK.STREAM |
        if (is_linux) c.SOCK.CLOEXEC | c.SOCK.NONBLOCK else 0;
    const fd: c.fd_t = @intCast(try check(c.socket(c.AF.UNIX, flags, 0)));
    errdefer _ = c.close(fd);
    try configure(fd);
    try refuseSignals(fd);
    return fd;
}

/// Refuses a peer that belongs to another user and, on Linux, a server that is
/// not `expected_pid`.
fn checkPeer(fd: c.fd_t, expected_pid: ?c.pid_t) Error!void {
    if (is_linux) {
        var peer: extern struct { pid: c.pid_t, uid: c.uid_t, gid: c.gid_t } = undefined;
        var size: c.socklen_t = @sizeOf(@TypeOf(peer));
        _ = try check(c.getsockopt(fd, c.SOL.SOCKET, c.SO.PEERCRED, &peer, &size));
        if (peer.uid != c.geteuid()) return error.AccessDenied;
        if (expected_pid) |expected| {
            if (peer.pid != expected) return error.AccessDenied;
        }
    } else {
        const getpeereid = @extern(
            *const fn (c.fd_t, *c.uid_t, *c.gid_t) callconv(.c) c_int,
            .{ .name = "getpeereid" },
        );
        var uid: c.uid_t = undefined;
        var gid: c.gid_t = undefined;
        _ = try check(getpeereid(fd, &uid, &gid));
        if (uid != c.geteuid()) return error.AccessDenied;
    }
}

/// What the checks need to know about a path, without following a symlink.
const Entry = struct {
    device: u64,
    inode: u64,
    uid: u64,
    mode: u32,

    fn read(path: [*:0]const u8) Error!Entry {
        if (is_linux) {
            var st: linux.Statx = undefined;
            const mask: linux.STATX = .{ .TYPE = true, .MODE = true, .UID = true, .INO = true };
            switch (linux.errno(linux.statx(linux.AT.FDCWD, path, linux.AT.SYMLINK_NOFOLLOW, mask, &st))) {
                .SUCCESS => {},
                .NOENT => return error.NotFound,
                .ACCES => return error.AccessDenied,
                else => return error.SystemError,
            }
            return .{
                .device = @as(u64, st.dev_major) << 32 | st.dev_minor,
                .inode = st.ino,
                .uid = st.uid,
                .mode = st.mode,
            };
        }
        var st: c.Stat = undefined;
        _ = try check(c.fstatat(c.AT.FDCWD, path, &st, c.AT.SYMLINK_NOFOLLOW));
        return .{
            .device = @bitCast(@as(i64, st.dev)),
            .inode = st.ino,
            .uid = st.uid,
            .mode = st.mode,
        };
    }

    fn sameFile(self: Entry, other: Entry) bool {
        return self.device == other.device and self.inode == other.inode;
    }

    /// Whether the entry is of the given type, ours and private.
    fn isPrivate(self: Entry, kind: u32, permissions: u32) bool {
        return self.mode & c.S.IFMT == kind and
            self.uid == c.geteuid() and
            self.mode & 0o777 == permissions;
    }
};

/// The private directory that holds the endpoints of every process of the user.
fn directory(path: *Path, prefix: []const u8, create: bool) Error![:0]const u8 {
    if (c.geteuid() != c.getuid() or c.getegid() != c.getgid())
        return error.PermissionDenied;
    const dir = std.fmt.bufPrintSentinel(path, "{s}{d}", .{ prefix, c.geteuid() }, 0) catch
        return error.NameTooLong;
    if (create) _ = check(c.mkdir(dir, 0o700)) catch |err| switch (err) {
        error.PathExists => {},
        else => return err,
    };
    if (!(try Entry.read(dir)).isPrivate(c.S.IFDIR, 0o700)) return error.AccessDenied;
    return dir;
}

fn endpoint(path: *Path, dir: []const u8, process: c.pid_t) Error![:0]const u8 {
    return std.fmt.bufPrintSentinel(path, "{s}/{d}.sock", .{ dir, process }, 0) catch
        error.NameTooLong;
}

fn checkEndpoint(path: [:0]const u8) Error!void {
    if (!(try Entry.read(path)).isPrivate(c.S.IFSOCK, 0o600)) return error.AccessDenied;
}

fn address(path: [:0]const u8) c.sockaddr.un {
    var addr: c.sockaddr.un = std.mem.zeroes(c.sockaddr.un);
    addr.family = c.AF.UNIX;
    @memcpy(addr.path[0..path.len], path);
    if (@hasField(c.sockaddr.un, "len")) addr.len = @sizeOf(c.sockaddr.un);
    return addr;
}

fn bindTo(fd: c.fd_t, path: [:0]const u8) Error!void {
    const addr = address(path);
    _ = try check(c.bind(fd, @ptrCast(&addr), @sizeOf(c.sockaddr.un)));
}

fn connectTo(path: [:0]const u8, process: c.pid_t, deadline: i64) Error!c.fd_t {
    try checkEndpoint(path);
    const fd = try newSocket();
    errdefer _ = c.close(fd);
    const addr = address(path);
    _ = check(c.connect(fd, @ptrCast(&addr), @sizeOf(c.sockaddr.un))) catch |err| switch (err) {
        error.PendingConnect, error.WouldBlock => {
            try waitReady(fd, c.POLL.OUT, null, deadline);
            var pending: c_int = 0;
            var size: c.socklen_t = @sizeOf(c_int);
            _ = try check(c.getsockopt(fd, c.SOL.SOCKET, c.SO.ERROR, &pending, &size));
            if (pending == @intFromEnum(c.E.CONNREFUSED)) return error.ConnectionRefused;
            if (pending != 0) return error.SystemError;
        },
        else => return err,
    };
    try checkPeer(fd, process);
    return fd;
}

fn sendAll(fd: c.fd_t, data: []const u8, cancel: ?c.fd_t, deadline: i64) Error!void {
    const flags: u32 = if (is_linux) c.MSG.NOSIGNAL else 0;
    var rest = data;
    while (rest.len > 0) {
        try waitReady(fd, c.POLL.OUT, cancel, deadline);
        const n = check(c.send(fd, rest.ptr, rest.len, flags)) catch |err| switch (err) {
            error.WouldBlock => continue,
            else => return err,
        };
        rest = rest[n..];
    }
}

/// Reads until `buffer` is full or the peer has sent everything.
fn receive(fd: c.fd_t, buffer: []u8, cancel: ?c.fd_t, deadline: i64) Error![]u8 {
    var used: usize = 0;
    while (used < buffer.len) {
        try waitReady(fd, c.POLL.IN, cancel, deadline);
        const n = check(c.recv(fd, buffer[used..].ptr, buffer.len - used, 0)) catch |err| switch (err) {
            error.WouldBlock => continue,
            else => return err,
        };
        if (n == 0) break;
        used += n;
    }
    return buffer[0..used];
}

pub const Server = struct {
    listener: c.fd_t,
    /// A pipe whose readable end tells the worker to leave.
    stop_pipe: [2]c.fd_t,
    path: Path,
    path_len: usize,
    /// The socket file, so that shutdown never removes a replacement.
    entry: Entry,
    state: *mute.State,
    thread: std.Thread,

    fn endpointPath(self: *const Server) [:0]const u8 {
        return self.path[0..self.path_len :0];
    }

    /// Everything but the worker thread.
    fn open(self: *Server, prefix: []const u8, state: *mute.State) Error!void {
        self.state = state;
        var dir_buffer: Path = undefined;
        const dir = try directory(&dir_buffer, prefix, true);
        const path = try endpoint(&self.path, dir, c.getpid());
        self.path_len = path.len;
        try removeStale(path);

        self.listener = try newSocket();
        errdefer _ = c.close(self.listener);
        try bindTo(self.listener, path);
        self.entry = try .read(path);
        errdefer self.removeEndpoint();
        _ = try check(c.chmod(path, 0o600));
        _ = try check(c.listen(self.listener, 16));

        if (is_linux) {
            _ = try check(c.pipe2(&self.stop_pipe, .{ .CLOEXEC = true, .NONBLOCK = true }));
        } else {
            _ = try check(c.pipe(&self.stop_pipe));
            errdefer for (self.stop_pipe) |fd| {
                _ = c.close(fd);
            };
            for (self.stop_pipe) |fd| try configure(fd);
        }
    }

    fn close(self: *Server) void {
        _ = c.close(self.listener);
        for (self.stop_pipe) |fd| _ = c.close(fd);
        self.removeEndpoint();
    }

    fn removeEndpoint(self: *Server) void {
        const path = self.endpointPath();
        const current = Entry.read(path) catch return;
        if (current.sameFile(self.entry)) _ = c.unlink(path);
    }

    /// Accepts clients until the stop pipe becomes readable.
    fn run(self: *Server) void {
        var fds = [_]c.pollfd{
            .{ .fd = self.listener, .events = c.POLL.IN, .revents = 0 },
            .{ .fd = self.stop_pipe[0], .events = c.POLL.IN, .revents = 0 },
        };
        while (true) {
            _ = check(c.poll(&fds, fds.len, -1)) catch |err| switch (err) {
                error.WouldBlock => continue,
                else => return,
            };
            if (fds[1].revents != 0 or fds[0].revents & c.POLL.IN == 0) return;
            const client: c.fd_t = @intCast(check(if (is_linux)
                c.accept4(self.listener, null, null, c.SOCK.CLOEXEC | c.SOCK.NONBLOCK)
            else
                c.accept(self.listener, null, null)) catch |err| switch (err) {
                error.WouldBlock => continue,
                else => return,
            });
            defer _ = c.close(client);
            // A client that misbehaves or leaves gets no answer.
            self.serve(client) catch {};
        }
    }

    fn serve(self: *Server, client: c.fd_t) Error!void {
        try configure(client);
        try refuseSignals(client);
        try checkPeer(client, null);
        const deadline = nowMs() + io_timeout_ms;
        // One byte more than a request, so that a longer one is noticed.
        var buffer: [magic.len + 2]u8 = undefined;
        const received = try receive(client, &buffer, self.stop_pipe[0], deadline);
        if (received.len != magic.len + 1 or !std.mem.startsWith(u8, received, magic)) return;
        const command = std.enums.fromInt(mute.Command, received[magic.len]) orelse return;
        const reply = magic ++ if (self.state.apply(command)) "1" else "0";
        try sendAll(client, reply, self.stop_pipe[0], deadline);
    }
};

/// Removes a dead socket of ours with this process's PID. Leaves a live
/// listener, a symlink, an ordinary file or another user's endpoint alone.
fn removeStale(path: [:0]const u8) Error!void {
    const previous = Entry.read(path) catch |err| switch (err) {
        error.NotFound => return,
        else => return err,
    };
    if (connectTo(path, c.getpid(), nowMs() + io_timeout_ms)) |fd| {
        _ = c.close(fd);
        return error.AddressInUse;
    } else |err| if (err != error.ConnectionRefused) return err;
    if (!(try Entry.read(path)).sameFile(previous)) return error.AddressInUse;
    _ = try check(c.unlink(path));
}

/// The state must remain at this address until stop() and all sound outputs
/// borrowing it have completed. Failure disables only CLI control, not sound.
pub fn start(state: *mute.State) ?*Server {
    return startIn(default_prefix, state) catch |err| {
        log.warn("runtime mute control unavailable: {t}", .{err});
        return null;
    };
}

fn startIn(prefix: []const u8, state: *mute.State) (Error || Allocator.Error || std.Thread.SpawnError)!*Server {
    const server = try std.heap.c_allocator.create(Server);
    errdefer std.heap.c_allocator.destroy(server);
    try server.open(prefix, state);
    errdefer server.close();
    server.thread = try .spawn(.{}, Server.run, .{server});
    return server;
}

/// Joins the control thread, so the state may be destroyed afterwards.
pub fn stop(server: ?*Server) void {
    const s = server orelse return;
    // A full pipe already holds a byte that stops the worker.
    while (c.errno(c.write(s.stop_pipe[1], "\x01", 1)) == .INTR) {}
    s.thread.join();
    s.close();
    std.heap.c_allocator.destroy(s);
}

pub fn pid() u31 {
    return @intCast(c.getpid());
}

fn transact(dir: []const u8, process: c.pid_t, command: mute.Command, deadline: i64) Error!bool {
    var path_buffer: Path = undefined;
    const fd = try connectTo(try endpoint(&path_buffer, dir, process), process, deadline);
    defer _ = c.close(fd);
    try sendAll(fd, magic ++ [_]u8{@intFromEnum(command)}, null, deadline);
    _ = try check(c.shutdown(fd, c.SHUT.WR));
    var buffer: [magic.len + 1]u8 = undefined;
    const reply = try receive(fd, &buffer, null, deadline);
    if (std.mem.eql(u8, reply, magic ++ "1")) return true;
    if (std.mem.eql(u8, reply, magic ++ "0")) return false;
    return error.InvalidReply;
}

fn parsePid(text: []const u8) ?c.pid_t {
    for (text) |byte| if (!std.ascii.isDigit(byte)) return null;
    const value = std.fmt.parseInt(u31, text, 10) catch return null;
    return if (value == 0) null else value;
}

/// Sends a command to a running Ghostty and returns whether it is muted
/// afterwards. A target PID of zero means the one this shell runs in, or else
/// the only one there is. Fills `diagnostic` on failure.
pub fn request(target_pid: u31, command: mute.Command, diagnostic: []u8) error{IPCFailed}!bool {
    const inherited = if (c.getenv("GHOSTTY_MUTE_PID")) |value| std.mem.span(value) else null;
    return requestIn(default_prefix, inherited, target_pid, command, diagnostic);
}

const not_running = "no running Ghostty with runtime mute support; rebuild and restart Ghostty";

fn requestIn(
    prefix: []const u8,
    inherited: ?[]const u8,
    target_pid: u31,
    command: mute.Command,
    diagnostic: []u8,
) error{IPCFailed}!bool {
    var target: ?c.pid_t = if (target_pid == 0) null else target_pid;
    if (target == null) if (inherited) |text| {
        target = parsePid(text) orelse
            return fail(diagnostic, "invalid GHOSTTY_MUTE_PID; use --pid=PID or unset it", .{});
    };
    var dir_buffer: Path = undefined;
    const dir = directory(&dir_buffer, prefix, false) catch |err| switch (err) {
        error.NotFound => return fail(diagnostic, not_running, .{}),
        else => return fail(diagnostic, "cannot use private mute directory: {t}", .{err}),
    };
    const process = target orelse try discover(dir, diagnostic);
    return transact(dir, process, command, nowMs() + io_timeout_ms) catch |err|
        fail(diagnostic, "mute request to Ghostty pid {d} failed: {t} (not retried)", .{ process, err });
}

/// The only process that answers.
fn discover(dir: [:0]const u8, diagnostic: []u8) error{IPCFailed}!c.pid_t {
    const entries = c.opendir(dir) orelse
        return fail(diagnostic, "cannot discover Ghostty", .{});
    defer _ = c.closedir(entries);
    const deadline = nowMs() + discovery_timeout_ms;
    var found: ?c.pid_t = null;
    while (c.readdir(entries)) |entry| {
        const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
        const stem = std.mem.cutSuffix(u8, name, ".sock") orelse continue;
        const candidate = parsePid(stem) orelse continue;
        const now = nowMs();
        if (now >= deadline)
            return fail(diagnostic, "Ghostty discovery timed out; use --pid=PID", .{});
        _ = transact(dir, candidate, .status, @min(now + io_timeout_ms, deadline)) catch |err| switch (err) {
            error.NotFound, error.ConnectionRefused => continue,
            else => return fail(
                diagnostic,
                "cannot verify Ghostty pid {d}: {t}; use --pid=PID",
                .{ candidate, err },
            ),
        };
        if (found) |other| return fail(
            diagnostic,
            "multiple Ghostty instances ({d}, {d}); use --pid=PID",
            .{ other, candidate },
        );
        found = candidate;
    }
    return found orelse fail(diagnostic, not_running, .{});
}

fn fail(diagnostic: []u8, comptime format: []const u8, args: anytype) error{IPCFailed} {
    var writer: std.Io.Writer = .fixed(diagnostic);
    // A message that does not fit is cut.
    writer.print(format ++ "\x00", args) catch {};
    return error.IPCFailed;
}

/// A private directory of endpoints, so that tests never meet a real Ghostty.
const Sandbox = struct {
    prefix_buffer: [64]u8,
    prefix_len: usize,

    fn init() !Sandbox {
        const S = struct {
            var next: std.atomic.Value(u32) = .init(0);
        };
        var self: Sandbox = undefined;
        const name = try std.fmt.bufPrint(&self.prefix_buffer, "/tmp/ghostty-mute-test-{d}-{d}-", .{
            c.getpid(), S.next.fetchAdd(1, .monotonic),
        });
        self.prefix_len = name.len;
        return self;
    }

    fn deinit(self: *const Sandbox) void {
        var path: Path = undefined;
        const dir = directory(&path, self.prefix(), false) catch return;
        _ = c.rmdir(dir);
    }

    fn prefix(self: *const Sandbox) []const u8 {
        return self.prefix_buffer[0..self.prefix_len];
    }

    fn dirPath(self: *const Sandbox, path: *Path) ![:0]const u8 {
        return directory(path, self.prefix(), true);
    }

    fn send(self: *const Sandbox, target: u31, command: mute.Command) !bool {
        var diagnostic: [256]u8 = undefined;
        return requestIn(self.prefix(), null, target, command, &diagnostic) catch |err| {
            std.debug.print("{s}\n", .{std.mem.sliceTo(&diagnostic, 0)});
            return err;
        };
    }

    fn expectFailure(self: *const Sandbox, inherited: ?[]const u8, message: []const u8) !void {
        var diagnostic: [256]u8 = undefined;
        try testing.expectError(
            error.IPCFailed,
            requestIn(self.prefix(), inherited, 0, .toggle, &diagnostic),
        );
        const text = std.mem.sliceTo(&diagnostic, 0);
        testing.expect(std.mem.find(u8, text, message) != null) catch |err| {
            std.debug.print("expected {s} in: {s}\n", .{ message, text });
            return err;
        };
    }
};

/// Leaves a socket file that nothing listens on.
fn createDeadSocket(path: [:0]const u8) !void {
    const fd = try newSocket();
    defer _ = c.close(fd);
    try bindTo(fd, path);
    _ = try check(c.chmod(path, 0o600));
}

fn expectAbsent(path: [:0]const u8) !void {
    try testing.expectError(error.NotFound, Entry.read(path));
}

test "sound: mute request reaches the state and is acknowledged" {
    const sandbox: Sandbox = try .init();
    defer sandbox.deinit();
    try sandbox.expectFailure(null, "no running Ghostty");

    var state: mute.State = .{};
    const server = try startIn(sandbox.prefix(), &state);
    defer stop(server);
    try testing.expect(!try sandbox.send(0, .status));
    try testing.expect(try sandbox.send(0, .toggle));
    try testing.expect(state.snapshot().muted);
    try testing.expect(try sandbox.send(pid(), .on));
    try testing.expect(!try sandbox.send(pid(), .off));
    try testing.expect(!try sandbox.send(pid(), .off));
    try testing.expectEqual(2, state.snapshot().generation);

    try checkEndpoint(server.endpointPath());
    const nonblock: u32 = @bitCast(c.O{ .NONBLOCK = true });
    for ([_]c.fd_t{ server.listener, server.stop_pipe[0], server.stop_pipe[1] }) |fd| {
        try testing.expect(try check(c.fcntl(fd, c.F.GETFD)) & c.FD_CLOEXEC != 0);
        try testing.expect(try check(c.fcntl(fd, c.F.GETFL)) & nonblock != 0);
    }
}

test "sound: mute server ignores malformed requests" {
    const sandbox: Sandbox = try .init();
    defer sandbox.deinit();
    var state: mute.State = .{};
    const server = try startIn(sandbox.prefix(), &state);
    defer stop(server);

    for ([_][]const u8{ "", "GMU1", "BAD!\x01", "GMU1\xff", "GMU1\x01x", "GMU1\x01xxxx" }) |data| {
        const deadline = nowMs() + 1000;
        const fd = try connectTo(server.endpointPath(), c.getpid(), deadline);
        defer _ = c.close(fd);
        // The server may close as soon as it has seen too much.
        sendAll(fd, data, null, deadline) catch |err| try testing.expectEqual(error.PeerClosed, err);
        _ = c.shutdown(fd, c.SHUT.WR);
        var reply: [8]u8 = undefined;
        const received = receive(fd, &reply, null, deadline) catch |err| switch (err) {
            error.PeerClosed => "",
            else => return err,
        };
        try testing.expectEqualStrings("", received);
    }
    try testing.expectEqual(0, state.snapshot().generation);
}

test "sound: mute server accepts split requests and survives vanished clients" {
    const sandbox: Sandbox = try .init();
    defer sandbox.deinit();
    var state: mute.State = .{};
    const server = try startIn(sandbox.prefix(), &state);
    defer stop(server);
    const deadline = nowMs() + 5000;

    const frame = magic ++ [_]u8{@intFromEnum(mute.Command.on)};
    {
        const fd = try connectTo(server.endpointPath(), c.getpid(), deadline);
        defer _ = c.close(fd);
        for (frame) |byte| try sendAll(fd, &.{byte}, null, deadline);
        _ = try check(c.shutdown(fd, c.SHUT.WR));
        var reply: [8]u8 = undefined;
        try testing.expectEqualStrings("GMU11", try receive(fd, &reply, null, deadline));
    }
    {
        const fd = try connectTo(server.endpointPath(), c.getpid(), deadline);
        defer _ = c.close(fd);
        try sendAll(fd, frame, null, deadline);
        _ = try check(c.shutdown(fd, c.SHUT.WR));
    }
    try testing.expect(!try sandbox.send(pid(), .off));
}

test "sound: mute server loses no concurrent toggle" {
    const sandbox: Sandbox = try .init();
    defer sandbox.deinit();
    var state: mute.State = .{};
    const server = try startIn(sandbox.prefix(), &state);
    defer stop(server);

    const Client = struct {
        fn run(box: *const Sandbox, failed: *std.atomic.Value(bool)) void {
            for (0..17) |_| {
                _ = box.send(pid(), .toggle) catch failed.store(true, .monotonic);
            }
        }
    };
    var failed: std.atomic.Value(bool) = .init(false);
    {
        var threads: [8]std.Thread = undefined;
        var started: usize = 0;
        defer for (threads[0..started]) |thread| thread.join();
        for (&threads) |*thread| {
            thread.* = try .spawn(.{}, Client.run, .{ &sandbox, &failed });
            started += 1;
        }
    }
    try testing.expect(!failed.load(.monotonic));
    try testing.expectEqual(8 * 17, state.snapshot().generation);
}

test "sound: mute request picks its process" {
    const sandbox: Sandbox = try .init();
    defer sandbox.deinit();
    var state: mute.State = .{};
    const server = try startIn(sandbox.prefix(), &state);
    defer stop(server);

    // A second server for this process must not take the endpoint.
    try testing.expectError(error.AddressInUse, startIn(sandbox.prefix(), &state));
    try testing.expect(!try sandbox.send(0, .status));

    var ready: [2]c.fd_t = undefined;
    _ = try check(c.pipe(&ready));
    defer _ = c.close(ready[0]);
    const child: c.pid_t = @intCast(try check(c.fork()));
    if (child == 0) {
        // Only system calls here, because the fork has one thread of many.
        var other: Server = undefined;
        var other_state: mute.State = .{};
        other.open(sandbox.prefix(), &other_state) catch c._exit(1);
        _ = c.write(ready[1], "R", 1);
        other.run();
        c._exit(1);
    }
    _ = c.close(ready[1]);
    var byte: [1]u8 = undefined;
    const child_ready = c.read(ready[0], &byte, 1);
    {
        defer {
            _ = c.kill(child, .KILL);
            var status: c_int = undefined;
            _ = c.waitpid(child, &status, 0);
        }
        try testing.expectEqual(1, child_ready);

        try sandbox.expectFailure(null, "multiple Ghostty instances");
        try testing.expectEqual(0, state.snapshot().generation);
        try testing.expect(try sandbox.send(@intCast(child), .on));
        try testing.expect(!state.snapshot().muted);

        var text: [16]u8 = undefined;
        var diagnostic: [256]u8 = undefined;
        const own = try std.fmt.bufPrint(&text, "{d}", .{pid()});
        try testing.expect(try requestIn(sandbox.prefix(), own, 0, .on, &diagnostic));
        try testing.expect(state.snapshot().muted);
        // An explicit PID wins over the inherited one.
        try testing.expect(!try requestIn(sandbox.prefix(), "-1", pid(), .off, &diagnostic));
        try sandbox.expectFailure("2147483647", "2147483647");
        try sandbox.expectFailure("-1", "invalid GHOSTTY_MUTE_PID");
    }

    // The killed process left its socket behind. A client ignores it and does
    // not remove it.
    try testing.expect(!try sandbox.send(0, .status));
    var dir_buffer: Path = undefined;
    var path_buffer: Path = undefined;
    const stale = try endpoint(&path_buffer, try sandbox.dirPath(&dir_buffer), child);
    try checkEndpoint(stale);
    _ = try check(c.unlink(stale));
}

test "sound: mute server drops an incomplete request at its deadline" {
    const sandbox: Sandbox = try .init();
    defer sandbox.deinit();
    var state: mute.State = .{};
    const server = try startIn(sandbox.prefix(), &state);
    defer stop(server);

    const before = nowMs();
    const deadline = before + io_timeout_ms + 5000;
    const fd = try connectTo(server.endpointPath(), c.getpid(), deadline);
    defer _ = c.close(fd);
    var reply: [1]u8 = undefined;
    try testing.expectEqualStrings("", try receive(fd, &reply, null, deadline));
    try testing.expect(nowMs() - before >= io_timeout_ms - 50);
    try testing.expect(!try sandbox.send(pid(), .status));
}

test "sound: mute server stops during an incomplete request" {
    const sandbox: Sandbox = try .init();
    defer sandbox.deinit();
    var state: mute.State = .{};
    const server = try startIn(sandbox.prefix(), &state);
    var path_buffer: Path = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buffer, "{s}", .{server.endpointPath()}, 0);
    const fd = connectTo(path, c.getpid(), nowMs() + 1000) catch |err| {
        stop(server);
        return err;
    };
    defer _ = c.close(fd);
    const before = nowMs();
    stop(server);
    try testing.expect(nowMs() - before < io_timeout_ms);
    try expectAbsent(path);

    // The socket of a dead process with our PID does not block a new server.
    try createDeadSocket(path);
    for (0..3) |_| {
        const next = try startIn(sandbox.prefix(), &state);
        defer stop(next);
        try testing.expect(!try sandbox.send(pid(), .status));
    }
    try expectAbsent(path);
}

test "sound: mute control refuses unsafe paths" {
    const sandbox: Sandbox = try .init();
    defer sandbox.deinit();
    var state: mute.State = .{};
    var dir_buffer: Path = undefined;
    const dir = try sandbox.dirPath(&dir_buffer);

    _ = try check(c.chmod(dir, 0o755));
    try testing.expectError(error.AccessDenied, startIn(sandbox.prefix(), &state));
    try sandbox.expectFailure(null, "private mute directory");
    _ = try check(c.rmdir(dir));

    _ = try check(c.symlink("/tmp", dir));
    try testing.expectError(error.AccessDenied, startIn(sandbox.prefix(), &state));
    _ = try check(c.unlink(dir));

    _ = try sandbox.dirPath(&dir_buffer);
    var path_buffer: Path = undefined;
    const path = try endpoint(&path_buffer, dir, c.getpid());
    const flags: c.O = .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true };
    _ = c.close(@intCast(try check(c.open(path, flags, @as(c.mode_t, 0o600)))));
    try testing.expectError(error.AccessDenied, startIn(sandbox.prefix(), &state));
    _ = try Entry.read(path);
    _ = try check(c.unlink(path));
}

test "sound: mute server leaves a replacement endpoint" {
    const sandbox: Sandbox = try .init();
    defer sandbox.deinit();
    var state: mute.State = .{};
    const server = try startIn(sandbox.prefix(), &state);
    var path_buffer: Path = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buffer, "{s}", .{server.endpointPath()}, 0);
    var renamed_buffer: Path = undefined;
    const renamed = try std.fmt.bufPrintSentinel(&renamed_buffer, "{s}.old", .{path}, 0);
    {
        defer stop(server);
        _ = try check(c.rename(path, renamed));
        try createDeadSocket(path);
    }
    try checkEndpoint(path);
    _ = try check(c.unlink(path));
    _ = try check(c.unlink(renamed));
}

test "sound: mute control parses only positive decimal process IDs" {
    try testing.expectEqual(2147483647, parsePid("2147483647"));
    for ([_][]const u8{ "", "0", "+1", "-1", "1_0", "2147483648", "4294967297" }) |text| {
        try testing.expectEqual(null, parsePid(text));
    }
}
