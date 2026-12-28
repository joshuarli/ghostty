//! Combining marks. The font has accented letters and a few marks, but no
//! layout tables that say how they go together. See ../glasstty.zig for the
//! origin.

const std = @import("std");
const data = @import("data.zig");
const Outline = @import("Outline.zig");

/// Where a mark goes, in the order in which marks are applied to a base.
const Position = enum { attached_below, above };

/// Null for everything that is not a mark of this font.
fn positionOf(cp: u32) ?Position {
    return switch (cp) {
        0x327 => .attached_below,
        0x300...0x303, 0x308, 0x30A => .above,
        else => null,
    };
}

pub fn isMark(cp: u32) bool {
    return positionOf(cp) != null;
}

/// The letters that the font has with a mark.
const Composition = struct { base: u21, mark: u21, composed: u21 };
const compositions = compositions: {
    const letters = .{
        .{ 0x300, "AÀEÈIÌOÒUÙaàeèiìoòuù" },
        .{ 0x301, "AÁEÉIÍOÓUÚYÝaáeéiíoóuúyý" },
        .{ 0x302, "AÂEÊIÎOÔUÛaâeêiîoôuû" },
        .{ 0x303, "AÃNÑOÕaãnñoõ" },
        .{ 0x308, "AÄEËIÏOÖUÜaäeëiïoöuüyÿЕЁеё" },
        .{ 0x30A, "AÅaå" },
        .{ 0x327, "CÇcç" },
    };
    @setEvalBranchQuota(10_000);
    var result: []const Composition = &.{};
    for (letters) |entry| {
        const mark, const text = entry;
        var it = std.unicode.Utf8View.initComptime(text).iterator();
        while (it.nextCodepoint()) |base| {
            const composition: Composition = .{ .base = base, .mark = mark, .composed = it.nextCodepoint().? };
            std.debug.assert(data.glyphIndex(composition.composed) != null);
            result = result ++ .{composition};
        }
    }
    break :compositions result;
};

fn compose(base: u32, mark: u32) ?u32 {
    for (compositions) |c| if (c.base == base and c.mark == mark) return c.composed;
    return null;
}

fn decompose(cp: u32) ?Composition {
    for (compositions) |c| if (c.composed == cp) return c;
    return null;
}

/// Append the text of a cell with its marks in their canonical order and
/// combined with their letter where the font has the combination.
pub fn normalize(
    alloc: std.mem.Allocator,
    result: *std.ArrayList(u32),
    text: []const u32,
) std.mem.Allocator.Error!void {
    var i: usize = 0;
    while (i < text.len) {
        const cp = text[i];
        i += 1;
        const start = i;
        while (i < text.len and isMark(text[i])) i += 1;
        if (i == start) {
            try result.append(alloc, cp);
            continue;
        }

        const base = result.items.len;
        if (decompose(cp)) |c| {
            try result.appendSlice(alloc, &.{ c.base, c.mark });
        } else try result.append(alloc, cp);
        try result.appendSlice(alloc, text[start..i]);

        const marks = result.items[base + 1 ..];
        // The limit keeps the cost of a long sequence down.
        if (marks.len <= 32) std.sort.insertion(u32, marks, {}, appliesBefore);

        var len: usize = 0;
        for (marks) |mark| {
            // A mark is blocked by a mark in the same position before it.
            const blocked = len > 0 and !appliesBefore({}, marks[len - 1], mark);
            if (!blocked) if (compose(result.items[base], mark)) |composed| {
                result.items[base] = composed;
                continue;
            };
            marks[len] = mark;
            len += 1;
        }
        result.shrinkRetainingCapacity(base + 1 + len);
    }
}

fn appliesBefore(_: void, a: u32, b: u32) bool {
    return @backingInt(positionOf(a).?) < @backingInt(positionOf(b).?);
}

/// Stacks marks on a base glyph. All distances are 26.6 pixels.
pub const Stack = struct {
    scale: Outline.Scale,
    horizontal: Horizontal,
    /// The vertical extent of the base glyph.
    base: Extent,
    /// The same with the marks so far that have the same position.
    current: Extent,
    position: ?Position,

    const Extent = struct { bottom: i32, top: i32 };

    /// The width to center the marks in, and how far the pen moved.
    const Horizontal = struct { width: i32, advance: i32 };

    pub fn init(glyph: u16, scale: Outline.Scale, horizontal: Horizontal) Stack {
        const outline: Outline = .loadScaled(glyph, scale);
        const box = outline.controlBox();
        const extent: Extent = .{ .bottom = box.y_min, .top = box.y_max };
        return .{
            .scale = scale,
            .horizontal = horizontal,
            .base = extent,
            .current = extent,
            .position = null,
        };
    }

    /// Add a mark. Returns its offset from the pen after the base.
    pub fn add(self: *Stack, cp: u32, glyph: u16) Outline.Vector {
        const position = positionOf(cp).?;
        if (self.position != position) {
            self.position = position;
            self.current = self.base;
        }

        const outline: Outline = .loadScaled(glyph, self.scale);
        const mark = outline.controlBox();
        const height = mark.y_max - mark.y_min;
        const extent = &self.current;
        const y = switch (position) {
            .above => y: {
                extent.top += gap(self.scale);
                var y = extent.top - mark.y_min;
                // Marks above the letter shift down by half of the distance
                // at most.
                if (y <= 0) {
                    const correction = @divTrunc(-y, 2);
                    extent.top += correction;
                    y += correction;
                }
                extent.top += height;
                break :y y;
            },
            .attached_below => y: {
                var y = extent.bottom - mark.y_max;
                // Marks below the letter do not shift up.
                if (y > 0) {
                    extent.bottom -= y;
                    y = 0;
                }
                extent.bottom -= height;
                break :y y;
            },
        };
        return .{
            .x = @divTrunc(self.horizontal.width - (mark.x_max - mark.x_min), 2) - mark.x_min -
                self.horizontal.advance,
            .y = y,
        };
    }

    /// 1/16 em.
    fn gap(scale: Outline.Scale) i32 {
        const em: i32 = @intCast((@as(i64, scale.y) * data.units_per_em + 0x8000) >> 16);
        return @divTrunc(em, 16);
    }
};

test normalize {
    const testing = std.testing;
    const alloc = testing.allocator;
    const cases = [_][2][]const u32{
        .{ &.{'a'}, &.{'a'} },
        .{ &.{ 'a', 0x301 }, &.{0xE1} },
        .{ &.{0xE1}, &.{0xE1} },
        // The first mark that has a combination is used.
        .{ &.{ 0xE1, 0x308 }, &.{ 0xE1, 0x308 } },
        .{ &.{ 'q', 0x301, 0x327 }, &.{ 'q', 0x327, 0x301 } },
        .{ &.{ 'c', 0x301, 0x327 }, &.{ 0xE7, 0x301 } },
        // Every base has its own marks.
        .{ &.{ 0x25B6, 0xA9, 0x301 }, &.{ 0x25B6, 0xA9, 0x301 } },
        .{ &.{ 0x415, 0x308 }, &.{0x401} },
        // Not possible in a cell, but it must not crash.
        .{ &.{ 0x301, 0x301 }, &.{ 0x301, 0x301 } },
    };
    var result: std.ArrayList(u32) = .empty;
    defer result.deinit(alloc);
    for (cases) |case| {
        result.clearRetainingCapacity();
        try normalize(alloc, &result, case[0]);
        try testing.expectEqualSlices(u32, case[1], result.items);
    }
}
