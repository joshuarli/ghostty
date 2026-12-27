const std = @import("std");
const Allocator = std.mem.Allocator;
const args = @import("args.zig");
const Action = @import("ghostty.zig").Action;
const Config = @import("../config.zig").Config;
const crash = @import("../crash/dir.zig");
const global = @import("../global.zig");

pub const Options = struct {
    pub fn deinit(self: Options) void {
        _ = self;
    }

    /// Enables "-h" and "--help" to work.
    pub fn help(self: Options) !void {
        _ = self;
        return Action.help_error;
    }
};

/// List existing local crash reports without uploading them.
pub fn run(alloc_gpa: Allocator) !u8 {
    // Use an arena for the whole command to avoid manual memory management.
    var arena = std.heap.ArenaAllocator.init(alloc_gpa);
    defer arena.deinit();
    const alloc = arena.allocator();

    var opts: Options = .{};
    defer opts.deinit();

    {
        var iter = try args.argsIterator(alloc_gpa, global.args());
        defer iter.deinit();
        try args.parse(Options, alloc_gpa, &opts, &iter);
    }

    var buffer: [1024]u8 = undefined;
    var stdout_file: std.Io.File = .stdout();
    var stdout_writer = stdout_file.writer(global.io(), &buffer);
    const stdout = &stdout_writer.interface;

    var environ_map = try global.environMap();
    defer environ_map.deinit();
    const result = runInner(global.io(), alloc, &environ_map, &stdout_file, stdout);
    stdout.flush() catch {};
    return result;
}

fn runInner(
    io: std.Io,
    alloc: Allocator,
    environ_map: *const std.process.Environ.Map,
    stdout_file: *std.Io.File,
    stdout: *std.Io.Writer,
) !u8 {
    const crash_dir = try crash.defaultDir(io, alloc, environ_map);
    var reports: std.ArrayList(crash.Report) = .empty;
    errdefer reports.deinit(alloc);

    var it = try crash_dir.iterator(io);
    defer it.deinit(io);
    while (try it.next(io)) |report| try reports.append(alloc, .{
        .name = try alloc.dupe(u8, report.name),
        .mtime = report.mtime,
    });

    // If we have no reports, then we're done. If we have a tty then we
    // print a message, otherwise we do nothing.
    if (reports.items.len == 0) {
        if (try stdout_file.isTty(global.io())) {
            try stdout.writeAll("No crash reports! 👻\n");
        }
        return 0;
    }

    std.mem.sort(crash.Report, reports.items, {}, lt);

    const now = std.Io.Timestamp.now(io, .real).toNanoseconds();
    for (reports.items) |report| {
        var buf: [128]u8 = undefined;
        const since = try formatAge(&buf, now - report.mtime);
        try stdout.print("{s} ({s})\n", .{ report.name, since });
    }

    return 0;
}

fn lt(_: void, lhs: crash.Report, rhs: crash.Report) bool {
    return lhs.mtime > rhs.mtime;
}

/// The result may borrow buf until its next write.
fn formatAge(buf: []u8, age_ns: i128) ![]const u8 {
    if (age_ns < std.time.ns_per_s) return "now";
    const age = Config.Duration{
        .duration = std.math.cast(u64, age_ns) orelse return "age unavailable",
    };
    return std.mem.print(buf, "{f} ago", .{age.round(std.time.ns_per_s)});
}

test "local crash report age at the first second" {
    var buf: [128]u8 = undefined;
    for ([_]i128{ -1, 0, std.time.ns_per_s - 1 }) |age| {
        try std.testing.expectEqualStrings("now", try formatAge(&buf, age));
    }
    try std.testing.expectEqualStrings("1s ago", try formatAge(&buf, std.time.ns_per_s));
    try std.testing.expectEqualStrings("age unavailable", try formatAge(&buf, std.math.maxInt(u64) + 1));
}
