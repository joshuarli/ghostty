//! The application runs every screen without retained history. These tests hold
//! that contract over random output and resizes. The pinned digests come from
//! the tag `oracle/2026-12-26` running this same file.

const std = @import("std");
const testing = std.testing;
const ScreenSet = @import("ScreenSet.zig");
const Terminal = @import("Terminal.zig");

const Step = union(enum) {
    output: []const u8,
    resize: struct { cols: u16, rows: u16 },
};

/// Writes one random step. Output is a mix of text, line movement, scrolling,
/// margins, erases and screen switches: every path that can push a row off the
/// top of the active area.
fn randomStep(random: std.Random, buf: []u8, allow_resize: bool) !Step {
    if (allow_resize and random.uintLessThan(u8, 8) == 0) return .{ .resize = .{
        .cols = random.intRangeAtMost(u16, 1, 100),
        .rows = random.intRangeAtMost(u16, 1, 40),
    } };

    var writer: std.Io.Writer = .fixed(buf);
    for (0..random.intRangeAtMost(usize, 1, 24)) |_| {
        const n = random.intRangeAtMost(u16, 1, 45);
        switch (random.uintLessThan(u8, 20)) {
            0...5 => for (0..n) |_| try writer.writeByte(random.intRangeAtMost(u8, ' ', '~')),
            6...9 => try writer.writeAll("\r\n"),
            10 => for (0..n) |_| try writer.writeByte('\n'),
            11 => try writer.writeAll("世界e\u{301}🙂"),
            12 => try writer.print("\x1b[{d};{d}H", .{ n, random.intRangeAtMost(u16, 1, 110) }),
            13 => try writer.print("\x1b[{d}{c}", .{ n, "STLM"[random.uintLessThan(usize, 4)] }),
            14 => try writer.print("\x1b[{d}J", .{random.uintLessThan(u8, 4)}),
            15 => try writer.print("\x1b[{d};{d}r", .{ random.intRangeAtMost(u16, 1, 10), n }),
            16 => try writer.writeAll("\x1b[r"),
            17 => try writer.writeAll(if (random.boolean()) "\x1b[?1049h" else "\x1b[?1049l"),
            18 => try writer.print("\x1b[4{d}m\x1bM", .{random.uintLessThan(u8, 8)}),
            19 => try writer.writeAll("\x1bD\x1bE"),
            else => unreachable,
        }
    }
    return .{ .output = writer.buffered() };
}

fn expectNoHistory(t: *Terminal) !void {
    for ([_]ScreenSet.Key{ .primary, .alternate }) |key| {
        const screen = t.screens.get(key) orelse continue;
        try testing.expectEqual(@as(usize, screen.pages.rows), screen.pages.total_rows);
        try testing.expect(screen.pages.getBottomRight(.history) == null);
    }
}

fn runSeed(seed: u64) !u64 {
    const alloc = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();

    var t: Terminal = try .init(testing.io, alloc, .{
        .cols = 80,
        .rows = 24,
        .max_scrollback_bytes = 0,
    });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();

    var digest: std.hash.XxHash64 = .init(0);
    var buf: [8192]u8 = undefined;
    for (0..200) |_| {
        switch (try randomStep(random, &buf, true)) {
            .output => |bytes| stream.nextSlice(bytes),
            .resize => |s| try t.resize(alloc, .{ .cols = s.cols, .rows = s.rows }),
        }
        try expectNoHistory(&t);

        const text = try t.plainString(alloc);
        defer alloc.free(text);
        const cursor = t.screens.active.cursor;
        digest.update(text);
        digest.update(std.mem.asBytes(&[_]u16{ cursor.x, cursor.y }));
    }
    return digest.final();
}

test "no history: random output and resizes match the oracle" {
    const expected = [_]u64{
        0x6ccc5dbf9970f15e,
        0x82cbeaac8efe7f7f,
        0x7504cc16fe522773,
        0x64a82d718499e44f,
        0xe95df458ebdc5091,
        0x24fe87509c9feb39,
        0xe82ea94c618cbb94,
        0xddff08089bd8a7ac,
        0x5a8a218b119bf836,
        0x6192bd254a2becf1,
        0x38a264d6e498d77b,
        0x3d5c4708599276bd,
        0x83532b436676fec5,
        0x73605ed1b5220e13,
        0x68a75bec091ef144,
        0x23aa8e16a119c212,
    };
    for (expected, 0..) |digest, seed| try testing.expectEqual(digest, try runSeed(seed));
}

test "no history: active area equals a terminal that keeps history" {
    const alloc = testing.allocator;
    var saw_history = false;
    for (100..116) |seed| {
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        var without: Terminal = try .init(testing.io, alloc, .{
            .cols = 80,
            .rows = 24,
            .max_scrollback_bytes = 0,
        });
        defer without.deinit(alloc);
        var with: Terminal = try .init(testing.io, alloc, .{
            .cols = 80,
            .rows = 24,
            .max_scrollback_bytes = null,
        });
        defer with.deinit(alloc);
        var without_stream = without.vtStream();
        defer without_stream.deinit();
        var with_stream = with.vtStream();
        defer with_stream.deinit();

        var buf: [8192]u8 = undefined;
        for (0..200) |_| {
            const step = try randomStep(random, &buf, false);
            without_stream.nextSlice(step.output);
            with_stream.nextSlice(step.output);
            try expectNoHistory(&without);

            const actual = try without.plainString(alloc);
            defer alloc.free(actual);
            const expected = try with.plainString(alloc);
            defer alloc.free(expected);
            try testing.expectEqualStrings(expected, actual);
            if (with.screens.active.pages.total_rows > 24) saw_history = true;
            try testing.expectEqual(with.screens.active.cursor.x, without.screens.active.cursor.x);
            try testing.expectEqual(with.screens.active.cursor.y, without.screens.active.cursor.y);
        }
    }
    // The comparison means nothing unless history actually accumulated.
    try testing.expect(saw_history);
}

/// Bytes of page memory after each of several rounds of output that fills pages.
fn pageMemory(alloc: std.mem.Allocator, max_scrollback_bytes: ?usize, resize: bool) ![3]usize {
    var t: Terminal = try .init(testing.io, alloc, .{
        .cols = 80,
        .rows = 24,
        .max_scrollback_bytes = max_scrollback_bytes,
    });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();

    var used: [3]usize = undefined;
    for (&used) |*bytes| {
        if (resize) try t.resize(alloc, .{ .cols = 33, .rows = 60 });
        for (0..400) |_| stream.nextSlice("世界e\u{301}🙂 the quick brown fox\r\n");
        if (resize) try t.resize(alloc, .{ .cols = 80, .rows = 24 });
        bytes.* = t.screens.active.pages.page_size;
    }
    return used;
}

test "no history: sustained output and resizes keep the page memory constant" {
    const alloc = testing.allocator;
    for ([_]bool{ false, true }) |resize| {
        const without = try pageMemory(alloc, 0, resize);
        for (without[1..]) |bytes| try testing.expectEqual(without[0], bytes);
        // The comparison means nothing unless the output is enough to fill pages.
        const with = try pageMemory(alloc, null, resize);
        try testing.expect(with[2] > with[0]);
    }
}
