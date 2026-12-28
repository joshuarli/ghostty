//! The tables of the embedded font.

const std = @import("std");
const bytes = @import("../embedded.zig").glasstty_soft;

pub const units_per_em = 1000;
pub const max_points = readInt(u16, table("maxp") + 6);
pub const max_contours = readInt(u16, table("maxp") + 8);
pub const glyph_count = readInt(u16, table("maxp") + 4);

pub const ascender = readInt(i16, table("hhea") + 4);
pub const descender = readInt(i16, table("hhea") + 6);
pub const line_gap = readInt(i16, table("hhea") + 8);
pub const underline_position = readInt(i16, table("post") + 8);
pub const underline_thickness = readInt(i16, table("post") + 10);
pub const strikethrough_thickness = readInt(i16, table("OS/2") + 26);
pub const strikethrough_position = readInt(i16, table("OS/2") + 28);

const cmap = table("cmap");
const glyf = table("glyf");
const hmtx = table("hmtx");
const loca = table("loca");
const advance_count = readInt(u16, table("hhea") + 34);

comptime {
    // The loader below reads only this form of 'head' and 'loca'.
    std.debug.assert(readInt(u16, table("head") + 18) == units_per_em);
    std.debug.assert(readInt(u16, table("head") + 50) == 0);
    // Later versions of 'OS/2' have the heights of capital and small letters.
    std.debug.assert(readInt(u16, table("OS/2")) == 1);
    // The font does not ask for the vertical metrics in 'OS/2'.
    std.debug.assert(readInt(u16, table("OS/2") + 62) & (1 << 7) == 0);
}

pub fn readInt(comptime T: type, offset: usize) T {
    return std.mem.readInt(T, bytes[offset..][0..@sizeOf(T)], .big);
}

pub fn table(comptime tag: *const [4]u8) comptime_int {
    comptime {
        for (0..readInt(u16, 4)) |i| {
            const record = 12 + 16 * i;
            if (std.mem.eql(u8, bytes[record..][0..4], tag)) return readInt(u32, record + 8);
        }
        @compileError("the embedded font has no table " ++ tag);
    }
}

const Segment = struct { first: u16, last: u16, delta: u16 };

/// The segments of the 'cmap' subtable for Unicode (format 4).
const segments = segments: {
    @setEvalBranchQuota(10_000);
    for (0..readInt(u16, cmap + 2)) |i| {
        const record = cmap + 4 + 8 * i;
        if (readInt(u32, record) != 0x0003_0001) continue;
        const start = cmap + readInt(u32, record + 4);
        std.debug.assert(readInt(u16, start) == 4);
        const len = readInt(u16, start + 6) / 2;
        var result: [len]Segment = undefined;
        for (&result, 0..) |*segment, j| {
            // Without range offsets, a glyph is its codepoint plus a delta.
            std.debug.assert(readInt(u16, start + 16 + 6 * len + 2 * j) == 0);
            segment.* = .{
                .last = readInt(u16, start + 14 + 2 * j),
                .first = readInt(u16, start + 16 + 2 * len + 2 * j),
                .delta = readInt(u16, start + 16 + 4 * len + 2 * j),
            };
        }
        break :segments result;
    }
    unreachable;
};

pub fn glyphIndex(cp: u32) ?u16 {
    for (segments) |segment| {
        if (cp > segment.last) continue;
        if (cp < segment.first) return null;
        const glyph = @as(u16, @intCast(cp)) +% segment.delta;
        return if (glyph == 0) null else glyph;
    }
    return null;
}

/// The advance width in font units.
pub fn advance(glyph: u16) u16 {
    return readInt(u16, hmtx + 4 * @as(usize, @min(glyph, advance_count - 1)));
}

/// The distance from the origin to the left edge of the glyph in font units.
pub fn bearing(glyph: u16) i16 {
    return readInt(i16, if (glyph < advance_count)
        hmtx + 4 * @as(usize, glyph) + 2
    else
        hmtx + 4 * advance_count + 2 * @as(usize, glyph - advance_count));
}

/// The 'glyf' entry, or null for a glyph without outlines.
pub fn entry(glyph: u16) ?[]const u8 {
    const start = 2 * @as(usize, readInt(u16, loca + 2 * @as(usize, glyph)));
    const end = 2 * @as(usize, readInt(u16, loca + 2 * @as(usize, glyph) + 2));
    return if (start == end) null else bytes[glyf + start .. glyf + end];
}

test glyphIndex {
    const testing = std.testing;
    try testing.expectEqual(33, glyphIndex(' ').?);
    try testing.expectEqual(514, glyphIndex(0xE0B3).?);
    try testing.expectEqual(null, glyphIndex(0x0304));
    try testing.expectEqual(null, glyphIndex(0xFFFF));
    try testing.expectEqual(null, glyphIndex(0x1F600));
}
