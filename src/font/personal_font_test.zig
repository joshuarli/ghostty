//! Pins what the embedded personal font draws: cell metrics, glyph bitmaps
//! and their placement at several sizes and scales.
//!
//! The embedded backend's bitmaps are pinned. FreeType drew the same ones.
//! CoreText belongs to the operating system and may change its rasterizer, so
//! only metrics and coverage are pinned for it.
const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const Config = @import("../config.zig").Config;
const font = @import("main.zig");
const terminal = @import("../terminal/main.zig");

const DesiredSize = font.face.DesiredSize;

/// The codepoints drawn from the font's outlines. The font also has some of the
/// box drawing and Powerline codepoints, but those are always sprites.
const covered = [_][2]u21{
    .{ 0x20, 0x7E },
    .{ 0xA0, 0xFF },
    .{ 0x401, 0x401 },
    .{ 0x410, 0x44F },
    .{ 0x451, 0x451 },
    .{ 0x2022, 0x2022 },
    .{ 0x2026, 0x2026 },
    .{ 0x2039, 0x203A },
    .{ 0x2190, 0x2193 },
    .{ 0x25CB, 0x25CB },
    .{ 0x25CF, 0x25CF },
    .{ 0x2713, 0x2713 },
    .{ 0x2716, 0x2716 },
    .{ 0x276E, 0x276F },
};

const sizes = [_]DesiredSize{
    .{ .points = 9, .xdpi = 96, .ydpi = 96 },
    .{ .points = 13, .xdpi = 96, .ydpi = 96 },
    .{ .points = 13, .xdpi = 192, .ydpi = 192 },
    .{ .points = 15.5, .xdpi = 144, .ydpi = 144 },
    .{ .points = 20, .xdpi = 72, .ydpi = 72 },
};

const Pin = struct {
    /// Cell width, cell height and baseline in pixels.
    cell: [3]u32,
    /// Digest of all bitmaps and placements, by style.
    glyphs: std.EnumArray(font.Style, u64),
};

/// Taken while the font was still loaded through system font discovery.
const embedded_pins = [sizes.len]Pin{
    .{ .cell = .{ 6, 12, 3 }, .glyphs = .init(.{ .regular = 0x05941ea735739922, .bold = 0x4ed3a13ddd4c26ef, .italic = 0xf41f5f5efaefc699, .bold_italic = 0xf95ab6b469c030d6 }) },
    .{ .cell = .{ 9, 18, 3 }, .glyphs = .init(.{ .regular = 0x6e29cce2f9d6bbd8, .bold = 0x4f2ff86e42a2d969, .italic = 0xb2dac0ee91607b20, .bold_italic = 0x023d8668ee3b6a73 }) },
    .{ .cell = .{ 17, 36, 7 }, .glyphs = .init(.{ .regular = 0x4b940a201ea265e2, .bold = 0xfe534508232eef86, .italic = 0x61724a316956161d, .bold_italic = 0x5018e8d0a0440208 }) },
    .{ .cell = .{ 16, 32, 6 }, .glyphs = .init(.{ .regular = 0xa3140831b0ff48dc, .bold = 0xe59369ec771a144d, .italic = 0x1a15ae6c76c7dece, .bold_italic = 0x7bc1a0a6689e1f7a }) },
    .{ .cell = .{ 10, 21, 4 }, .glyphs = .init(.{ .regular = 0x27c1e84f24747756, .bold = 0x5ce70706040e1da3, .italic = 0xba27118b7c3ebaa8, .bold_italic = 0xbf4b2d903d0a8dae }) },
};

test "personal font glyphs" {
    const alloc = testing.allocator;

    var set = try font.SharedGridSet.init(alloc);
    defer set.deinit();
    var config = try Config.default(alloc);
    defer config.deinit();
    const derived = font.SharedGridSet.DerivedConfig.init(&config);

    for (sizes, embedded_pins) |size, pin| {
        const key, const grid = try set.ref(&derived, size);
        defer set.deref(key);

        try testing.expectEqual(pin.cell, .{
            grid.metrics.cell_width,
            grid.metrics.cell_height,
            grid.metrics.cell_baseline,
        });
        for (std.enums.values(font.Style)) |style| {
            const actual = try digest(grid, style);
            if (font.options.backend == .embedded) {
                try testing.expectEqual(pin.glyphs.get(style), actual);
            }
        }
    }
}

fn digest(grid: *font.SharedGrid, style: font.Style) !u64 {
    const alloc = testing.allocator;
    var hasher: std.hash.XxHash64 = .init(0);
    for (covered) |range| {
        var cp = range[0];
        while (cp <= range[1]) : (cp += 1) {
            const index = (try grid.getIndex(alloc, cp, style, null)).?;
            try testing.expectEqual(null, index.special());
            const face = try grid.resolver.collection.getFace(index);
            const render = try grid.renderGlyph(
                alloc,
                index,
                face.glyphIndex(cp).?,
                .{ .grid_metrics = grid.metrics },
            );
            try testing.expectEqual(font.Presentation.text, render.presentation);

            const glyph = render.glyph;
            hasher.update(std.mem.asBytes(&[_]u32{
                cp,
                glyph.width,
                glyph.height,
                @bitCast(glyph.offset_x),
                @bitCast(glyph.offset_y),
            }));
            const atlas = &grid.atlas_grayscale;
            for (0..glyph.height) |y| {
                const start = (glyph.atlas_y + y) * atlas.size + glyph.atlas_x;
                hasher.update(atlas.data[start..][0..glyph.width]);
            }
        }
    }
    return hasher.final();
}

/// Shapes one row of text with the default configuration.
const Row = struct {
    set: font.SharedGridSet,
    key: font.SharedGridSet.Key,
    grid: *font.SharedGrid,
    shaper: font.Shaper,
    state: terminal.RenderState,

    /// A glyph as the renderer gets it.
    const Glyph = struct {
        col: u16,
        /// The codepoint for a sprite, otherwise the font's glyph index.
        glyph: u32,
        sprite: bool,
    };

    fn init(self: *Row, alloc: Allocator, text: []const u8) !void {
        self.set = try .init(alloc);
        errdefer self.set.deinit();
        var config = try Config.default(alloc);
        defer config.deinit();
        const derived = font.SharedGridSet.DerivedConfig.init(&config);
        self.key, self.grid = try self.set.ref(&derived, sizes[1]);
        self.shaper = try .init(alloc, .{});
        errdefer self.shaper.deinit();

        var t = try terminal.Terminal.init(testing.io, alloc, .{ .cols = 20, .rows = 2 });
        defer t.deinit(alloc);
        var stream = t.vtStream();
        defer stream.deinit();
        stream.nextSlice("\x1b[?2027h");
        stream.nextSlice(text);

        self.state = .empty;
        errdefer self.state.deinit(alloc);
        try self.state.update(alloc, &t);
    }

    fn deinit(self: *Row, alloc: Allocator) void {
        self.state.deinit(alloc);
        self.shaper.deinit();
        self.set.deref(self.key);
        self.set.deinit();
    }

    fn glyphs(self: *Row, buf: []Glyph) ![]Glyph {
        var len: usize = 0;
        var it = self.shaper.runIterator(.{
            .grid = self.grid,
            .cells = self.state.row_data.get(0).cells.slice(),
        });
        while (try it.next(testing.allocator)) |run| {
            for (try self.shaper.shape(run)) |cell| {
                buf[len] = .{
                    .col = run.offset + cell.x,
                    .glyph = cell.glyph_index,
                    .sprite = run.font_index.special() != null,
                };
                len += 1;
            }
        }
        return buf[0..len];
    }

    fn glyphIndex(self: *Row, cp: u32) !u32 {
        const face = try self.grid.resolver.collection.getFace(.{});
        return face.glyphIndex(cp).?;
    }
};

const missing: u32 = @backingInt(font.Sprite.missing_glyph);

test "a grapheme the font lacks is one missing glyph" {
    const alloc = testing.allocator;
    var buf: [32]Row.Glyph = undefined;

    const Case = struct { text: []const u8, col_after: u16 };
    for ([_]Case{
        .{ .text = "\u{0101}", .col_after = 1 }, // Latin letter
        .{ .text = "\u{05D0}", .col_after = 1 }, // Hebrew
        .{ .text = "\u{F023}", .col_after = 1 }, // Nerd Font symbol
        .{ .text = "\u{FFFD}", .col_after = 1 }, // replacement character
        .{ .text = "a\u{0304}", .col_after = 1 }, // mark the font lacks
        .{ .text = "\u{0915}\u{093F}", .col_after = 2 }, // Devanagari cluster
        .{ .text = "\u{6F22}", .col_after = 2 }, // CJK
        .{ .text = "\u{1F600}", .col_after = 2 }, // emoji
        .{ .text = "\u{1F44D}\u{1F3FD}", .col_after = 2 }, // skin tone
        .{ .text = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", .col_after = 2 }, // ZWJ sequence
    }) |case| {
        errdefer std.debug.print("text: {s}\n", .{case.text});
        const text = try std.mem.concat(alloc, u8, &.{ case.text, "x" });
        defer alloc.free(text);

        var row: Row = undefined;
        try row.init(alloc, text);
        defer row.deinit(alloc);
        try testing.expectEqualSlices(Row.Glyph, &.{
            .{ .col = 0, .glyph = missing, .sprite = true },
            .{ .col = case.col_after, .glyph = try row.glyphIndex('x'), .sprite = false },
        }, try row.glyphs(&buf));
    }
}

test "invisible codepoints and presentation selectors draw nothing extra" {
    const alloc = testing.allocator;
    var buf: [32]Row.Glyph = undefined;

    const Case = struct { text: []const u8, base: u21 };
    for ([_]Case{
        .{ .text = "\u{2713}\u{FE0F}", .base = 0x2713 }, // emoji style check mark
        .{ .text = "\u{2713}\u{FE0E}", .base = 0x2713 }, // text style check mark
        .{ .text = "a\u{200D}", .base = 'a' }, // zero width joiner
        .{ .text = "a\u{2060}", .base = 'a' }, // word joiner
        .{ .text = "\u{2003}", .base = ' ' }, // em space
        .{ .text = "\u{3000}", .base = ' ' }, // ideographic space
    }) |case| {
        errdefer std.debug.print("base: U+{X}\n", .{case.base});
        var row: Row = undefined;
        try row.init(alloc, case.text);
        defer row.deinit(alloc);
        const glyphs = try row.glyphs(&buf);
        try testing.expect(glyphs.len >= 1);
        try testing.expectEqual(
            Row.Glyph{ .col = 0, .glyph = try row.glyphIndex(case.base), .sprite = false },
            glyphs[0],
        );
        for (glyphs) |glyph| try testing.expect(!glyph.sprite);
    }
}

test "the missing glyph stays inside its cells" {
    const alloc = testing.allocator;
    var row: Row = undefined;
    try row.init(alloc, "");
    defer row.deinit(alloc);

    const metrics = row.grid.metrics;
    for ([_]u2{ 1, 2 }) |cells| {
        const render = try row.grid.renderCodepoint(alloc, 0x6F22, .regular, null, .{
            .grid_metrics = metrics,
            .cell_width = cells,
        });
        const gap = 2 * @max(1, metrics.cell_width / 8);
        try testing.expectEqual(metrics.cell_width * cells - gap, render.glyph.width);
        try testing.expect(render.glyph.offset_x > 0);
        try testing.expect(render.glyph.height < metrics.cell_height);
    }
}
