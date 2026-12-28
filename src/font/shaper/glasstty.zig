const std = @import("std");
const Allocator = std.mem.Allocator;
const font = @import("../main.zig");
const global = @import("../../global.zig");
const glasstty = @import("../glasstty.zig");
const marks = glasstty.marks;

/// Shaper for the embedded font. The font has no layout tables, so every
/// codepoint is one glyph and there are no features to configure. Only
/// combining marks need work.
pub const Shaper = struct {
    alloc: Allocator,

    /// The shaping result.
    cell_buf: std.ArrayList(font.shape.Cell) = .empty,

    /// The text of the run, and the cell of each codepoint.
    codepoints: std.ArrayList(u32) = .empty,
    clusters: std.ArrayList(u32) = .empty,

    /// The normalized text of one cell.
    normalized: std.ArrayList(u32) = .empty,

    /// The options are for fonts with layout tables.
    pub fn init(alloc: Allocator, opts: font.shape.Options) !Shaper {
        _ = opts;
        return .{ .alloc = alloc };
    }

    pub fn deinit(self: *Shaper) void {
        self.cell_buf.deinit(self.alloc);
        self.codepoints.deinit(self.alloc);
        self.clusters.deinit(self.alloc);
        self.normalized.deinit(self.alloc);
    }

    pub fn endFrame(self: *const Shaper) void {
        _ = self;
    }

    /// Returns an iterator that returns one text run at a time for the
    /// given terminal row. Note that text runs are only valid one at a time
    /// for a Shaper struct since they share state.
    ///
    /// The selection must be a row-only selection (height = 1). See
    /// Selection.containedRow. The run iterator will ONLY look at X values
    /// and assume the y value matches.
    pub fn runIterator(
        self: *Shaper,
        opts: font.shape.RunOptions,
    ) font.shape.RunIterator {
        return .init(.{ .shaper = self }, opts);
    }

    /// Shape the given text run. The text run must be the immediately previous
    /// text run that was iterated since the text run does share state with the
    /// Shaper struct.
    ///
    /// The return value is only valid until the next shape call is called.
    pub fn shape(self: *Shaper, run: font.shape.TextRun) ![]const font.shape.Cell {
        self.cell_buf.clearRetainingCapacity();
        try self.cell_buf.ensureTotalCapacity(self.alloc, self.codepoints.items.len);

        // A sprite's glyph index is its codepoint.
        if (run.font_index.special() != null) {
            for (self.codepoints.items, self.clusters.items) |cp, cluster| {
                self.cell_buf.appendAssumeCapacity(.{ .x = @intCast(cluster), .glyph_index = cp });
            }
            return self.cell_buf.items;
        }

        const scale = scale: {
            run.grid.lock.lockSharedUncancelable(global.io());
            defer run.grid.lock.unlockShared(global.io());
            const face = try run.grid.resolver.collection.getFace(run.font_index);
            break :scale face.scale();
        };

        try self.shapeText(scale);
        return self.cell_buf.items;
    }

    pub fn shapeText(self: *Shaper, scale: glasstty.Outline.Scale) !void {
        const clusters = self.clusters.items;
        var start: usize = 0;
        while (start < clusters.len) {
            var end = start + 1;
            while (end < clusters.len and clusters[end] == clusters[start]) end += 1;
            try self.shapeCell(self.codepoints.items[start..end], @intCast(clusters[start]), scale);
            start = end;
        }
    }

    fn shapeCell(self: *Shaper, text: []const u32, cell: u16, scale: glasstty.Outline.Scale) !void {
        self.normalized.clearRetainingCapacity();
        try marks.normalize(self.alloc, &self.normalized, text);
        // Normalization can split a letter and its mark.
        try self.cell_buf.ensureUnusedCapacity(self.alloc, self.normalized.items.len);

        var pen: i32 = 0;
        var stack: ?marks.Stack = null;
        for (self.normalized.items) |cp| {
            const glyph = glasstty.data.glyphIndex(cp).?;
            if (marks.isMark(cp)) {
                self.append(cell, glyph, pen, if (stack) |*s| s.add(cp, glyph) else .{ .x = 0, .y = 0 });
                continue;
            }

            // A soft hyphen is not drawn.
            const hidden = cp == 0xAD;
            const width = scaledAdvance(glyph, scale);
            const advance = if (hidden) 0 else width;
            stack = .init(glyph, scale, .{ .width = width, .advance = advance });
            self.append(
                cell,
                if (hidden) glasstty.data.glyphIndex(' ').? else glyph,
                pen,
                .{ .x = 0, .y = 0 },
            );
            pen += pixels(advance);
        }
    }

    /// The advance without hinting in 26.6 pixels. It is rounded twice, to
    /// 16.16 and to 26.6, like FreeType's.
    fn scaledAdvance(glyph: u16, scale: glasstty.Outline.Scale) i32 {
        const advance = glasstty.fixed.mulDiv(glasstty.data.advance(glyph), scale.x, 64);
        return (advance + 512) >> 10;
    }

    fn append(self: *Shaper, cell: u16, glyph: u16, pen: i32, offset: glasstty.Outline.Vector) void {
        self.cell_buf.appendAssumeCapacity(.{
            .x = cell,
            .x_offset = @intCast(pen + pixels(offset.x)),
            .y_offset = @intCast(pixels(offset.y)),
            .glyph_index = glyph,
        });
    }

    fn pixels(v: i32) i32 {
        return (v + 32) >> 6;
    }

    /// The hooks for RunIterator.
    pub const RunIteratorHook = struct {
        shaper: *Shaper,

        pub fn prepare(self: RunIteratorHook) void {
            self.shaper.codepoints.clearRetainingCapacity();
            self.shaper.clusters.clearRetainingCapacity();
        }

        pub fn addCodepoint(self: RunIteratorHook, cp: u32, cluster: u32) !void {
            try self.shaper.codepoints.append(self.shaper.alloc, cp);
            try self.shaper.clusters.append(self.shaper.alloc, cluster);
        }

        pub fn finalize(self: RunIteratorHook) void {
            _ = self;
        }
    };
};
