const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

pub const Format = enum {
    gray,
    gray_alpha,
    rgb,
    rgba,

    pub fn bytesPerPixel(self: Format) usize {
        return switch (self) {
            .gray => 1,
            .gray_alpha => 2,
            .rgb => 3,
            .rgba => 4,
        };
    }
};

/// Convert whole pixels to a new RGBA buffer.
pub fn toRgba(alloc: Allocator, format: Format, src: []const u8) Allocator.Error![]u8 {
    switch (format) {
        inline else => |f| {
            const n = comptime f.bytesPerPixel();
            assert(src.len % n == 0);
            const dst = try alloc.alloc(u8, src.len / n * 4);
            const from: []const [n]u8 = @ptrCast(src);
            const to: [][4]u8 = @ptrCast(dst);
            for (to, from) |*d, s| d.* = switch (f) {
                .gray => .{ s[0], s[0], s[0], 255 },
                .gray_alpha => .{ s[0], s[0], s[0], s[1] },
                .rgb => .{ s[0], s[1], s[2], 255 },
                .rgba => s,
            };
            return dst;
        },
    }
}

/// Composite `src` over `dst` in place. Both are straight (non-premultiplied)
/// alpha RGBA of the same length. A transparent destination pixel takes the
/// source pixel exactly; everything else is composited with 16 bits per
/// channel.
pub fn compositeOver(dst: []u8, src: []const u8) void {
    assert(dst.len == src.len);
    const to: [][4]u8 = @ptrCast(dst);
    const from: []const [4]u8 = @ptrCast(src);
    for (to, from) |*d, s| {
        if (d[3] == 0) {
            d.* = s;
            continue;
        }

        const max = 0xFFFF;
        const src_alpha = widen(s[3]);
        const dst_alpha = widen(d[3]);
        const keep = max - src_alpha;
        const alpha = src_alpha + dst_alpha * keep / max;
        for (d[0..3], s[0..3]) |*d_channel, s_channel| {
            const premultiplied = widen(d_channel.*) * dst_alpha / max;
            const channel = (widen(s_channel) * src_alpha + premultiplied * keep) / max;
            d_channel.* = @truncate(channel * max / alpha >> 8);
        }
        d[3] = @intCast(alpha >> 8);
    }
}

fn widen(channel: u8) u32 {
    return @as(u32, channel) * 0x101;
}

test "toRgba" {
    const testing = std.testing;
    for ([_]struct { Format, []const u8, []const u8 }{
        .{ .gray, &.{ 7, 8 }, &.{ 7, 7, 7, 255, 8, 8, 8, 255 } },
        .{ .gray_alpha, &.{ 7, 100, 8, 200 }, &.{ 7, 7, 7, 100, 8, 8, 8, 200 } },
        .{ .rgb, &.{ 1, 2, 3, 4, 5, 6 }, &.{ 1, 2, 3, 255, 4, 5, 6, 255 } },
        .{ .rgba, &.{ 1, 2, 3, 4 }, &.{ 1, 2, 3, 4 } },
        .{ .rgb, &.{}, &.{} },
    }) |case| {
        const format, const src, const expected = case;
        const rgba = try toRgba(testing.allocator, format, src);
        defer testing.allocator.free(rgba);
        try testing.expectEqualSlices(u8, expected, rgba);
    }
}

test "compositeOver" {
    // 50% white over opaque black, opaque over anything, transparent
    // source over anything, and anything over a transparent
    // destination (exact source passthrough).
    var dst = [_]u8{
        0,  0,  0,  255,
        10, 20, 30, 40,
        10, 20, 30, 40,
        0,  0,  0,  0,
    };
    compositeOver(&dst, &.{
        255, 255, 255, 128,
        100, 110, 120, 255,
        100, 110, 120, 0,
        200, 100, 50,  128,
    });
    try std.testing.expectEqualSlices(u8, &.{
        128, 128, 128, 255,
        100, 110, 120, 255,
        10,  20,  30,  40,
        200, 100, 50,  128,
    }, &dst);
}
