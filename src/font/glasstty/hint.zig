//! FreeType's "light" autohinter. It moves the horizontal stems of letters
//! to the pixel grid and leaves the horizontal direction alone. Symbols get
//! the treatment that FreeType has for Chinese characters, which moves stems
//! in both directions. See ../glasstty.zig for the origin.
//!
//! Everything that FreeType derives from the font as a whole is a constant
//! here, because there is only one font.

const std = @import("std");
const Outline = @import("Outline.zig");
const data = @import("data.zig");
const fixed = @import("fixed.zig");

/// A group of glyphs that share their alignment zones. All distances are
/// in font units.
const Style = struct {
    /// Heights where the top and the bottom edges of glyphs line up.
    tops: []const i32,
    bottoms: []const i32,
    /// The height that must be a whole number of pixels.
    x_height: ?i32,
    stem_width: ?i32,
    edge_distance: i32,

    const latin: Style = .{
        .tops = &.{ 706, 506 },
        .bottoms = &.{ 44, -156 },
        .x_height = 506,
        .stem_width = 62,
        .edge_distance = 12,
    };

    const cyrillic: Style = .{
        .tops = &.{ 706, 506 },
        .bottoms = &.{ 44, -6 },
        .x_height = 506,
        .stem_width = 62,
        .edge_distance = 12,
    };

    const superscript: Style = .{
        .tops = &.{806},
        .bottoms = &.{344},
        .x_height = null,
        .stem_width = null,
        .edge_distance = 4,
    };
};

/// Null for box drawing, arrows and other symbols.
fn styleOf(glyph: u16) ?*const Style {
    return switch (glyph) {
        171, 179, 180, 186, 187 => &.superscript,
        33...128, 161...170, 172...178, 181...185, 188...256, 323...329, 503...506 => &.latin,
        257...322 => &.cyrillic,
        else => null,
    };
}

/// Accents and similar glyphs, which do not line up with letters.
fn isMark(glyph: u16) bool {
    return switch (glyph) {
        95...97, 127, 169...170, 175...177, 181, 185, 189...191, 323...329 => true,
        else => false,
    };
}

/// Load a glyph scaled to 26.6 pixels, with hinting.
pub fn load(glyph: u16, scale: Outline.Scale) Outline {
    var outline: Outline = .load(glyph);
    if (outline.point_count == 0) return outline;
    const style = styleOf(glyph) orelse {
        const unhinted = outline;
        hintSymbol(&unhinted, &outline, .horizontal, scale.x);
        hintSymbol(&unhinted, &outline, .vertical, scale.y);
        return outline;
    };

    const y_scale = if (style.x_height) |height| fitScale(height, scale.y) else scale.y;
    var hinter: Hinter = undefined;
    hinter.init(&outline, .vertical, y_scale);
    hinter.findSegments();
    hinter.linkSegments(style.stem_width);
    hinter.findEdges(style.edge_distance, y_scale);
    hinter.linkEdges();
    if (!isMark(glyph)) hinter.findZones(style, y_scale);
    hinter.alignEdges();
    hinter.alignEdgePoints();
    hinter.alignStrongPoints();
    hinter.alignWeakPoints();

    for (outline.slice(), hinter.points[0..outline.point_count]) |*point, hinted| {
        point.x = fixed.mulFix(point.x, scale.x);
        point.y = hinted.y;
    }
    return outline;
}

/// The direction that points are moved in.
const Axis = enum { horizontal, vertical };

fn hintSymbol(source: *const Outline, target: *Outline, axis: Axis, scale: i32) void {
    var hinter: Hinter = undefined;
    hinter.init(source, axis, scale);
    hinter.findSegments();
    hinter.linkSymbolSegments(scale);
    hinter.findSymbolEdges(scale);
    hinter.linkEdges();
    hinter.alignSymbolEdges(axis);
    hinter.shiftEdgePoints();
    hinter.alignStrongPoints();
    hinter.alignWeakPoints();
    for (target.slice(), hinter.points[0..source.point_count]) |*point, hinted| switch (axis) {
        .horizontal => point.x = hinted.y,
        .vertical => point.y = hinted.y,
    };
}

/// Change the scale so that the x-height is a whole number of pixels,
/// unless that makes the largest glyphs differ by two pixels or more.
fn fitScale(x_height: i32, scale: i32) i32 {
    const scaled = fixed.mulFix(x_height, scale);
    const fitted = (scaled + 40) & ~@as(i32, 63);
    if (scaled == fitted) return scale;
    const new = fixed.mulDiv(scale, fitted, scaled);
    const difference = @abs(fixed.mulFix(data.units_per_em, new - scale));
    return if (difference < 128) new else scale;
}

const Direction = enum {
    none,
    up,
    down,
    left,
    right,

    /// Null unless one coordinate changes 14 times more than the other.
    fn of(x: i32, y: i32) Direction {
        const direction: Direction, const long, const short = if (y >= x)
            if (y >= -x) .{ .up, y, x } else .{ .left, -x, y }
        else if (y >= -x) .{ .right, x, y } else .{ .down, -y, x };
        return if (long <= 14 * @as(i64, @abs(short))) .none else direction;
    }

    fn isHorizontal(self: Direction) bool {
        return self == .left or self == .right;
    }

    fn opposite(self: Direction) Direction {
        return switch (self) {
            .none => .none,
            .up => .down,
            .down => .up,
            .left => .right,
            .right => .left,
        };
    }
};

const Point = struct {
    /// The position in font units.
    fx: i32,
    fy: i32,
    /// The scaled height, and the height after hinting.
    oy: i32,
    y: i32,
    previous: u16,
    next: u16,
    /// The nearest points on the contour that are not too close or on a
    /// line with this point.
    before: u16,
    after: u16,
    in: Direction,
    out: Direction,
    /// A weak point does not influence the shape much. It is moved with
    /// the points around it.
    weak: bool,
    touched: bool,
    on_curve: bool,
};

/// A nearly horizontal part of a contour.
const Segment = struct {
    direction: Direction,
    first: u16,
    last: u16,
    extent: Extent,
    /// The other side of the stem, and how well it matches.
    link: ?u16,
    score: i32,
    /// The length that both sides of a symbol's stem have in common.
    overlap: i32,
    /// The segment that this one is a serif of.
    serif: ?u16,
    edge: ?u16,
    /// The next segment in the ring of segments on the same edge.
    next: u16,

    fn position(self: Segment) i32 {
        return (self.extent.y_min + self.extent.y_max) >> 1;
    }

    fn deviation(self: Segment) i32 {
        return (self.extent.y_max - self.extent.y_min) >> 1;
    }

    /// Use another segment as the other side of a symbol's stem if it is
    /// clearly closer, or about as close and longer.
    fn considerLink(self: *Segment, other: u16, width: i32, overlap: i32) void {
        if (width * 8 >= self.score * 9) return;
        if (width * 8 >= self.score * 7 and self.overlap >= overlap) return;
        self.score = width;
        self.overlap = overlap;
        self.link = other;
    }
};

const Extent = struct {
    y_min: i32,
    y_max: i32,
    x_min: i32,
    x_max: i32,

    fn init(point: Point) Extent {
        return .{ .y_min = point.fy, .y_max = point.fy, .x_min = point.fx, .x_max = point.fx };
    }

    fn include(self: *Extent, other: Extent) void {
        self.includeY(other);
        self.x_min = @min(self.x_min, other.x_min);
        self.x_max = @max(self.x_max, other.x_max);
    }

    fn includeY(self: *Extent, other: Extent) void {
        self.y_min = @min(self.y_min, other.y_min);
        self.y_max = @max(self.y_max, other.y_max);
    }
};

/// All segments at about the same height, sorted from bottom to top.
const Edge = struct {
    direction: Direction,
    /// The height in font units, scaled, and after hinting.
    font: i32,
    scaled: i32,
    fitted: i32,
    first: u16,
    last: u16,
    link: ?u16,
    serif: ?u16,
    /// The height of the alignment zone that the edge is in.
    zone: ?i32,
    done: bool,
    round: bool,
};

const Hinter = struct {
    points: [data.max_points]Point,
    point_count: u16,
    ends: []const u16,
    segments: [data.max_points]Segment,
    segment_count: u16,
    edges: [data.max_points]Edge,
    edge_count: u16,

    /// To move points horizontally, the outline is turned to the left.
    fn init(self: *Hinter, outline: *const Outline, axis: Axis, scale: i32) void {
        self.point_count = outline.point_count;
        self.ends = outline.ends[0..outline.contour_count];
        self.segment_count = 0;
        self.edge_count = 0;

        const points = &self.points;
        for (outline.constSlice(), 0..) |source, i| {
            const fx, const fy = switch (axis) {
                .horizontal => .{ -source.y, source.x },
                .vertical => .{ source.x, source.y },
            };
            const y = fixed.mulFix(fy, scale);
            points[i] = .{
                .fx = fx,
                .fy = fy,
                .oy = y,
                .y = y,
                .previous = @intCast(i -| 1),
                .next = @intCast(i + 1),
                .before = @intCast(i),
                .after = @intCast(i),
                .in = .none,
                .out = .none,
                .weak = false,
                .touched = false,
                .on_curve = source.on_curve,
            };
        }

        var first: u16 = 0;
        for (self.ends) |end| {
            points[first].previous = end;
            points[end].next = first;
            self.findDirections(first);
            first = end + 1;
        }
        self.findWeakPoints();
    }

    /// Two points closer than this are treated as one.
    const near = 20 * data.units_per_em / 2048;

    fn distance(self: *const Hinter, from: u16, to: u16) u32 {
        const a = self.points[from];
        const b = self.points[to];
        return @abs(b.fx - a.fx) + @abs(b.fy - a.fy);
    }

    fn findDirections(self: *Hinter, contour: u16) void {
        const points = &self.points;

        // Start at a point that is not close to its predecessor.
        var first = contour;
        var previous = points[contour].previous;
        while (previous != contour) {
            if (self.distance(previous, first) >= 2 * near - 1) break;
            first = previous;
            previous = points[previous].previous;
        }

        var current = first;
        var next = first;
        var x: i32 = 0;
        var y: i32 = 0;
        while (true) {
            const point = next;
            next = points[point].next;
            x += points[next].fx - points[point].fx;
            y += points[next].fy - points[point].fy;
            if (@abs(x) + @abs(y) < near) {
                points[next].weak = true;
            } else {
                points[current].after = next;
                points[next].before = current;
                const direction: Direction = .of(x, y);
                points[current].out = direction;
                current = points[current].next;
                while (current != next) : (current = points[current].next) {
                    points[current].in = direction;
                    points[current].out = direction;
                }
                points[next].in = direction;
                points[current].after = first;
                points[first].before = current;
                x = 0;
                y = 0;
            }
            if (next == first) break;
        }
    }

    fn findWeakPoints(self: *Hinter) void {
        const points = self.points[0..self.point_count];
        for (points) |*point| {
            if (point.weak or point.in != .none or point.out != .none) continue;
            // An inflection-free curve: both parts go to the same quadrant.
            const before = points[point.before];
            const after = points[point.after];
            if ((point.fx - before.fx) ^ (after.fx - point.fx) >= 0 and
                (point.fy - before.fy) ^ (after.fy - point.fy) >= 0) self.weaken(point);
        }
        for (points) |*point| {
            if (point.weak) continue;
            if (!point.on_curve) {
                point.weak = true;
            } else if (point.in == point.out) {
                if (point.out != .none) {
                    point.weak = true;
                } else {
                    const before = points[point.before];
                    const after = points[point.after];
                    if (isFlat(
                        point.fx - before.fx,
                        point.fy - before.fy,
                        after.fx - point.fx,
                        after.fy - point.fy,
                    )) self.weaken(point);
                }
            } else if (point.in == point.out.opposite()) {
                point.weak = true;
            }
        }
    }

    fn weaken(self: *Hinter, point: *Point) void {
        point.weak = true;
        self.points[point.before].after = point.after;
        self.points[point.after].before = point.before;
    }

    fn isFlat(in_x: i32, in_y: i32, out_x: i32, out_y: i32) bool {
        const direct = length(in_x + out_x, in_y + out_y);
        return length(in_x, in_y) + length(out_x, out_y) - direct < direct >> 4;
    }

    fn length(x: i32, y: i32) i32 {
        const long: i32 = @intCast(@max(@abs(x), @abs(y)));
        const short: i32 = @intCast(@min(@abs(x), @abs(y)));
        return long + (3 * short >> 3);
    }

    fn findSegments(self: *Hinter) void {
        const points = &self.points;
        var contour: u16 = 0;
        for (self.ends) |end| {
            var i = contour;
            contour = end + 1;

            // Do not start in the middle of a segment.
            if (points[end].out.isHorizontal() and points[i].out.isHorizontal()) {
                const start = i;
                while (true) {
                    i = points[i].previous;
                    if (!points[i].out.isHorizontal()) {
                        i = points[i].next;
                        break;
                    }
                    if (i == start) break;
                }
            }

            const last = i;
            var passed = false;
            var extent: ?Extent = null;
            var previous: ?struct { segment: *Segment, extent: Extent } = null;
            while (true) {
                if (extent) |*e| on_segment: {
                    e.include(.init(points[i]));
                    const segment = &self.segments[self.segment_count - 1];
                    if (points[i].out == segment.direction and i != last) break :on_segment;

                    const p = if (previous) |*p| p else {
                        segment.last = i;
                        segment.extent = e.*;
                        previous = .{ .segment = segment, .extent = e.* };
                        extent = null;
                        break :on_segment;
                    };
                    if (segment.first != p.segment.last) {
                        segment.last = i;
                        segment.extent = e.*;
                        previous = .{ .segment = segment, .extent = e.* };
                        extent = null;
                        break :on_segment;
                    }

                    // The segments share a point, so they become one.
                    if (points[p.segment.last].in == points[i].in) {
                        e.include(p.extent);
                        p.segment.last = i;
                        p.segment.extent = e.*;
                    } else if (p.extent.x_max - p.extent.x_min > e.x_max - e.x_min) {
                        p.extent.includeY(e.*);
                        p.segment.last = i;
                        p.segment.extent.y_min = p.extent.y_min;
                        p.segment.extent.y_max = p.extent.y_max;
                    } else {
                        e.includeY(p.extent);
                        segment.last = i;
                        segment.extent = e.*;
                        p.segment.* = segment.*;
                        p.extent = e.*;
                    }
                    self.segment_count -= 1;
                    extent = null;
                }

                if (i == last) {
                    if (passed) break;
                    passed = true;
                }
                if (extent == null and points[i].out.isHorizontal()) {
                    self.segments[self.segment_count] = .{
                        .direction = points[i].out,
                        .first = i,
                        .last = i,
                        .extent = .init(points[i]),
                        .link = null,
                        .score = 32000,
                        .overlap = 0,
                        .serif = null,
                        .edge = null,
                        .next = undefined,
                    };
                    self.segment_count += 1;
                    extent = .init(points[i]);
                }
                i = points[i].next;
            }
        }
    }

    /// Find the segments that are the two sides of a stem.
    fn linkSegments(self: *Hinter, stem_width: ?i32) void {
        const min_overlap = 8 * data.units_per_em / 2048;
        const overlap_score = 6000 * data.units_per_em / 2048;

        const segments = self.segments[0..self.segment_count];
        for (segments, 0..) |*bottom, i| {
            if (bottom.direction != .left) continue;
            for (segments, 0..) |*top, j| {
                const width = top.position() - bottom.position();
                if (top.direction != .right or width <= 0) continue;
                const overlap = @min(bottom.extent.x_max, top.extent.x_max) -
                    @max(bottom.extent.x_min, top.extent.x_min);
                if (overlap < min_overlap) continue;

                const demerit = if (stem_width) |standard| demerit: {
                    const excess = @divTrunc(width << 10, standard) - (1 << 10);
                    if (excess > 10000) break :demerit 32000;
                    break :demerit if (excess > 0) @divTrunc(excess * excess, 3000) else 0;
                } else width;
                const score = demerit + @divTrunc(overlap_score, overlap);
                if (score < bottom.score) {
                    bottom.score = score;
                    bottom.link = @intCast(j);
                }
                if (score < top.score) {
                    top.score = score;
                    top.link = @intCast(i);
                }
            }
        }

        // A segment whose partner has a better partner is a serif.
        for (segments, 0..) |*segment, i| {
            const link = segments[segment.link orelse continue].link;
            if (link != @as(u16, @intCast(i))) {
                segment.link = null;
                segment.serif = link;
            }
        }
    }

    fn linkSymbolSegments(self: *Hinter, scale: i32) void {
        const min_overlap = 8 * data.units_per_em / 2048;
        // Three pixels.
        const max_width = fixed.divFix(3 * 64, scale);

        const segments = self.segments[0..self.segment_count];
        for (segments, 0..) |*bottom, i| {
            if (bottom.direction != .left) continue;
            for (segments, 0..) |*top, j| {
                const width = top.position() - bottom.position();
                if (top.direction != .right or width < 0) continue;
                const overlap = @min(bottom.extent.x_max, top.extent.x_max) -
                    @max(bottom.extent.x_min, top.extent.x_min);
                if (overlap < min_overlap) continue;
                bottom.considerLink(@intCast(j), width, overlap);
                top.considerLink(@intCast(i), width, overlap);
            }
        }

        // Of two stems where one is inside the other, keep the better one.
        for (segments, 0..) |*outer, i| {
            const outer_link = outer.link orelse continue;
            const outer_top = &segments[outer_link];
            if (outer_top.link != @as(u16, @intCast(i)) or
                outer_top.position() <= outer.position() or
                outer.score >= max_width) continue;
            for (segments, 0..) |*inner, j| {
                if (i == j or inner.position() > outer.position()) continue;
                const inner_link = inner.link orelse continue;
                const inner_top = &segments[inner_link];
                if (inner_top.link != @as(u16, @intCast(j)) or
                    inner_top.position() < outer_top.position()) continue;
                if (outer.position() == inner.position() and
                    outer_top.position() == inner_top.position()) continue;
                if (inner.score <= outer.score or outer.score * 4 <= inner.score) continue;
                if (outer.overlap < inner.overlap * 3) {
                    outer.link = null;
                    outer_top.link = null;
                    break;
                }
                for (segments) |*segment| {
                    if (segment.link == @as(u16, @intCast(j))) {
                        segment.link = null;
                        segment.serif = outer_link;
                    } else if (segment.link == inner_link) {
                        segment.link = null;
                        segment.serif = @intCast(i);
                    }
                }
            }
        }

        for (segments, 0..) |*segment, i| {
            const link = segments[segment.link orelse continue];
            if (link.link == @as(u16, @intCast(i))) continue;
            segment.link = null;
            if (link.score < max_width or segment.score < link.score * 4) segment.serif = link.link;
        }
    }

    fn findEdges(self: *Hinter, edge_distance: i32, scale: i32) void {
        // At most a quarter of a pixel between the segments of an edge.
        const max_distance = fixed.divFix(@min(fixed.mulFix(edge_distance, scale), 16), scale);
        // Segments that rise more than half a pixel have no edge.
        const max_deviation = fixed.divFix(32, scale);

        const segments = self.segments[0..self.segment_count];
        for (segments, 0..) |*segment, i| {
            if (segment.deviation() > max_deviation) continue;
            const index: u16 = @intCast(i);
            const position = segment.position();
            for (self.edges[0..self.edge_count]) |*edge| {
                if (edge.direction != segment.direction or
                    @abs(position - edge.font) >= max_distance) continue;
                self.extendEdge(edge, index);
                break;
            } else self.addEdge(index, scale);
        }
    }

    fn findSymbolEdges(self: *Hinter, scale: i32) void {
        const edge_distance = 4;
        const max_distance = if (fixed.mulFix(edge_distance, scale) > 16)
            fixed.divFix(16, scale)
        else
            edge_distance;

        const segments = self.segments[0..self.segment_count];
        for (segments, 0..) |segment, i| {
            var best: u32 = 0xFFFF;
            var nearest: ?*Edge = null;
            for (self.edges[0..self.edge_count]) |*edge| {
                const edge_offset = @abs(segment.position() - edge.font);
                if (edge.direction != segment.direction or
                    edge_offset >= max_distance or edge_offset >= best) continue;
                if (segment.link) |link| {
                    if (!self.linksAreNear(edge, segments[link], max_distance)) continue;
                }
                best = edge_offset;
                nearest = edge;
            }
            if (nearest) |edge| self.extendEdge(edge, @intCast(i)) else self.addEdge(@intCast(i), scale);
        }
    }

    /// Whether the stems that start at an edge all end near the given segment.
    fn linksAreNear(self: *const Hinter, edge: *const Edge, link: Segment, max_distance: i32) bool {
        var s = edge.first;
        while (true) {
            const segment = self.segments[s];
            if (segment.link) |other| {
                if (@abs(link.position() - self.segments[other].position()) >= max_distance) return false;
            }
            s = segment.next;
            if (s == edge.first) return true;
        }
    }

    fn extendEdge(self: *Hinter, edge: *Edge, segment: u16) void {
        self.segments[segment].next = edge.first;
        self.segments[edge.last].next = segment;
        edge.last = segment;
    }

    fn addEdge(self: *Hinter, index: u16, scale: i32) void {
        const segment = &self.segments[index];
        segment.next = index;
        const scaled = fixed.mulFix(segment.position(), scale);
        self.insertEdge(.{
            .direction = segment.direction,
            .font = segment.position(),
            .scaled = scaled,
            .fitted = scaled,
            .first = index,
            .last = index,
            .link = null,
            .serif = null,
            .zone = null,
            .done = false,
            .round = false,
        });
    }

    /// Find the partner of each edge from the partners of its segments.
    fn linkEdges(self: *Hinter) void {
        const segments = self.segments[0..self.segment_count];
        const edges = self.edges[0..self.edge_count];
        for (edges, 0..) |edge, i| {
            var s = edge.first;
            while (true) {
                segments[s].edge = @intCast(i);
                s = segments[s].next;
                if (s == edge.first) break;
            }
        }
        for (edges, 0..) |*edge, i| {
            var round: usize = 0;
            var straight: usize = 0;
            var s = edge.first;
            while (true) {
                const segment = segments[s];
                if (self.isRound(segment)) round += 1 else straight += 1;
                const serif_edge = if (segment.serif) |serif| segments[serif].edge else null;
                if (serif_edge != null and serif_edge.? != i) {
                    self.connect(edge, &edge.serif, segment, segments[segment.serif.?]);
                } else if (segment.link) |link| {
                    if (segments[link].edge != null) self.connect(edge, &edge.link, segment, segments[link]);
                }
                s = segment.next;
                if (s == edge.first) break;
            }
            if (edge.link != null) edge.serif = null;
            edge.round = round > 0 and round >= straight;
        }
    }

    /// Whether no two neighboring points of the segment are both on the
    /// curve.
    fn isRound(self: *const Hinter, segment: Segment) bool {
        var i = segment.first;
        while (i != segment.last) {
            const next = self.points[i].next;
            if (self.points[i].on_curve and self.points[next].on_curve) return false;
            i = next;
        }
        return segment.first != segment.last;
    }

    fn insertEdge(self: *Hinter, edge: Edge) void {
        var i = self.edge_count;
        while (i > 0) : (i -= 1) {
            const below = self.edges[i - 1];
            if (below.font < edge.font) break;
            if (below.font == edge.font and edge.direction == .left) break;
            self.edges[i] = below;
        }
        self.edges[i] = edge;
        self.edge_count += 1;
    }

    /// Set the partner of an edge to the edge of another segment, unless
    /// the present partner is closer.
    fn connect(self: *Hinter, edge: *const Edge, partner: *?u16, segment: Segment, other: Segment) void {
        if (partner.*) |present| {
            const present_distance = @abs(edge.font - self.edges[present].font);
            if (@abs(segment.position() - other.position()) >= present_distance) return;
        }
        partner.* = other.edge;
    }

    /// Find the edges that are in an alignment zone.
    fn findZones(self: *Hinter, style: *const Style, scale: i32) void {
        for (self.edges[0..self.edge_count]) |*edge| {
            // At most 1/40 em or half a pixel from the zone.
            var best = @min(fixed.mulFix(data.units_per_em / 40, scale), 32);
            for (if (edge.direction == .left) style.bottoms else style.tops) |zone| {
                const zone_distance = fixed.mulFix(@intCast(@abs(edge.font - zone)), scale);
                if (zone_distance >= best) continue;
                best = zone_distance;
                edge.zone = fixed.pixRound(fixed.mulFix(zone, scale));
            }
        }
    }

    /// Move the edges to the pixel grid.
    fn alignEdges(self: *Hinter) void {
        const edges = self.edges[0..self.edge_count];
        var anchor: ?*const Edge = null;

        for (edges) |*edge| {
            if (edge.done) continue;
            const link: ?*Edge = if (edge.link) |link| &edges[link] else null;
            const zone_edge, const other: ?*Edge = if (edge.zone != null)
                .{ edge, link }
            else if (link != null and link.?.zone != null)
                .{ link.?, edge }
            else
                continue;
            zone_edge.fitted = zone_edge.zone.?;
            zone_edge.done = true;
            if (other) |o| if (o.zone == null) {
                o.fitted = zone_edge.fitted + (o.scaled - zone_edge.scaled);
                o.done = true;
            };
            if (anchor == null) anchor = edge;
        }

        // Now the stems outside of the zones.
        var unlinked = false;
        for (edges, 0..) |*edge, i| {
            if (edge.done) continue;
            const link = &edges[edge.link orelse {
                unlinked = true;
                continue;
            }];
            const width = link.scaled - edge.scaled;
            if (link.zone != null) {
                edge.fitted = link.fitted - width;
                edge.done = true;
                continue;
            }

            if (anchor) |a| {
                const position = a.fitted + (edge.scaled - a.scaled);
                const center = position + (width >> 1);
                if (link.done) {
                    edge.fitted = link.fitted - width;
                } else if (width < 96) {
                    const fitted = fitCenter(center, width);
                    edge.fitted = fitted - @divTrunc(width, 2);
                    link.fitted = fitted + @divTrunc(width, 2);
                } else {
                    // Align the side that moves the stem less.
                    const bottom = fixed.pixRound(position);
                    const top = fixed.pixRound(position + width) - width;
                    edge.fitted = if (@abs(bottom + (width >> 1) - center) <
                        @abs(top + (width >> 1) - center)) bottom else top;
                    link.fitted = edge.fitted + width;
                }
                edge.done = true;
                link.done = true;
                if (i > 0) {
                    const below = edges[i - 1].fitted;
                    // Keep the order, unless the stem would nearly vanish.
                    if (edge.fitted < below and @abs(link.fitted - below) > 16) edge.fitted = below;
                }
            } else {
                edge.fitted = if (width < 96)
                    fitCenter(edge.scaled + (width >> 1), width) - @divTrunc(width, 2)
                else
                    fixed.pixRound(edge.scaled);
                edge.done = true;
                link.fitted = edge.fitted + width;
                anchor = edge;
            }
        }

        // Then the serifs and single edges.
        if (!unlinked and anchor != null) return;
        for (edges, 0..) |*edge, i| {
            if (edge.done) continue;
            const serif: ?Edge = if (edge.serif) |serif| edges[serif] else null;
            if (serif != null and @abs(serif.?.scaled - edge.scaled) < 64 + 16) {
                edge.fitted = serif.?.fitted + (edge.scaled - serif.?.scaled);
            } else if (anchor) |a| {
                const below = lastDone(edges[0..i]);
                const above = firstDone(edges[i + 1 ..]);
                edge.fitted = if (below != null and above != null)
                    if (above.?.scaled == below.?.scaled)
                        below.?.fitted
                    else
                        below.?.fitted + fixed.mulDiv(
                            edge.scaled - below.?.scaled,
                            above.?.fitted - below.?.fitted,
                            above.?.scaled - below.?.scaled,
                        )
                else
                    a.fitted + ((edge.scaled - a.scaled + 16) & ~@as(i32, 31));
            } else {
                edge.fitted = fixed.pixRound(edge.scaled);
                anchor = edge;
            }
            edge.done = true;
        }
    }

    fn alignSymbolEdges(self: *Hinter, axis: Axis) void {
        const edges = self.edges[0..self.edge_count];
        // The first vertical stem moves the others with it.
        var shift: ?i32 = if (axis == .vertical) 0 else null;
        var last_stem: ?i32 = null;
        for (edges, 0..) |*edge, i| {
            if (edge.done) continue;
            const link = &edges[edge.link orelse continue];
            if (last_stem) |last| {
                if (@min(edge.fitted, link.fitted) < last + 64) continue;
            }
            edge.done = true;
            if (edge.link.? < i) {
                edge.fitted = link.fitted + (edge.scaled - link.scaled);
                last_stem = edge.fitted;
                continue;
            }
            const moved = alignSymbolStem(edge, link, shift orelse 0, axis);
            if (shift == null) shift = moved;
            link.done = true;
            last_stem = link.fitted;
        }

        if (axis == .horizontal) switch (edges.len) {
            6 => spaceStems(edges, .{ 0, 2, 4 }, &.{}),
            12 => spaceStems(edges, .{ 1, 5, 9 }, &.{ 8, 11 }),
            else => {},
        };

        for (edges) |*edge| {
            if (edge.done) continue;
            const serif = edges[edge.serif orelse continue];
            edge.fitted = serif.fitted + (edge.scaled - serif.scaled);
            edge.done = true;
        }
        for (edges, 0..) |*edge, i| {
            if (edge.done) continue;
            const below = lastDone(edges[0..i]);
            const above = firstDone(edges[i + 1 ..]);
            if (below != null and above != null) {
                const b = below.?;
                const a = above.?;
                edge.fitted = if (a.font == b.font)
                    b.fitted
                else
                    b.fitted + fixed.mulDiv(edge.font - b.font, a.fitted - b.fitted, a.font - b.font);
            } else if (below orelse above) |near_edge| {
                edge.fitted = near_edge.fitted + (edge.scaled - near_edge.scaled);
            }
        }
    }

    /// Move a stem a little so that it covers fewer pixels partially.
    /// Returns the distance.
    fn alignSymbolStem(edge: *Edge, link: *Edge, shift: i32, axis: Axis) i32 {
        const limit: i32 = switch (axis) {
            .horizontal => if (edge.round and link.round) 64 - 15 else 64 - 5,
            .vertical => if (edge.round and link.round) 64 - 9 else 64 - 3,
        };
        const width = link.scaled - edge.scaled;
        const start = @divTrunc(edge.scaled + link.scaled, 2) + shift - @divTrunc(width, 2);
        const moved = std.math.clamp(symbolStemShift(start, width, limit), -14, 14);
        edge.fitted = start + moved;
        link.fitted = edge.fitted + width;
        return moved;
    }

    fn symbolStemShift(start: i32, width: i32, limit: i32) i32 {
        // How far each side is above and below a pixel boundary.
        const start_over = start & 63;
        const end_over = (start + width) & 63;
        const start_under = 64 - start_over;
        const end_under = 64 - end_over;
        if (start_over == 0 or end_over == 0) return 0;
        if (width <= limit) {
            if (end_over >= width) return 0;
            return if (start_under <= end_over) start_under else -end_over;
        }
        if (@max(start_over, start_under, end_over, end_under) >= limit) return 0;

        const part = width & 63;
        if (part < 32 and (start_under <= part or end_over <= part)) return 0;
        const margin = if (part < 32) part else 64 - limit;
        const start_down = limit - start_under;
        const start_up = start_under - margin;
        const end_up = limit - end_over;
        const end_down = end_over - margin;
        const start_shift = if (start_down <= start_up) -start_down else start_up;
        const end_shift = if (end_down <= end_up) -end_down else end_up;
        return if (@abs(start_shift) <= @abs(end_shift)) start_shift else end_shift;
    }

    /// Give three stems that are equally far apart equal distances again.
    fn spaceStems(edges: []Edge, stems: [3]u16, others: []const u16) void {
        const a, const b, const c = .{ &edges[stems[0]], &edges[stems[1]], &edges[stems[2]] };
        for (stems) |stem| if (edges[stem].link != stem + 1) return;
        if (@abs((b.scaled - a.scaled) - (c.scaled - b.scaled)) >= 8) return;
        const excess = c.fitted - (2 * b.fitted - a.fitted);
        for ([_]*Edge{ c, &edges[c.link.?] }) |edge| {
            edge.fitted -= excess;
            edge.done = true;
        }
        for (others) |other| edges[other].fitted -= excess;
    }

    /// Move the center of a thin stem so that the stem covers one row of
    /// pixels well.
    fn fitCenter(center: i32, width: i32) i32 {
        const below: i32, const above: i32 = if (width <= 64) .{ 32, 32 } else .{ 38, 26 };
        const rounded = fixed.pixRound(center);
        return if (@abs(center - (rounded - below)) < @abs(center - (rounded + above)))
            rounded - below
        else
            rounded + above;
    }

    fn lastDone(edges: []const Edge) ?Edge {
        var i = edges.len;
        while (i > 0) : (i -= 1) if (edges[i - 1].done) return edges[i - 1];
        return null;
    }

    fn firstDone(edges: []const Edge) ?Edge {
        for (edges) |edge| if (edge.done) return edge;
        return null;
    }

    fn alignEdgePoints(self: *Hinter) void {
        for (self.segments[0..self.segment_count]) |segment| {
            const edge = self.edges[segment.edge orelse continue];
            var i = segment.first;
            while (true) {
                self.points[i].y = edge.fitted;
                self.points[i].touched = true;
                if (i == segment.last) break;
                i = self.points[i].next;
            }
        }
    }

    fn shiftEdgePoints(self: *Hinter) void {
        for (self.segments[0..self.segment_count]) |segment| {
            const edge = self.edges[segment.edge.?];
            var i = segment.first;
            while (true) {
                self.points[i].y += edge.fitted - edge.scaled;
                self.points[i].touched = true;
                if (i == segment.last) break;
                i = self.points[i].next;
            }
        }
    }

    /// Move the other points that define the shape with the edges around
    /// them.
    fn alignStrongPoints(self: *Hinter) void {
        const edges = self.edges[0..self.edge_count];
        if (edges.len == 0) return;
        const bottom = edges[0];
        const top = edges[edges.len - 1];

        for (self.points[0..self.point_count]) |*point| {
            if (point.touched or point.weak) continue;
            point.y = if (point.fy <= bottom.font)
                bottom.fitted - (bottom.scaled - point.oy)
            else if (point.fy >= top.font)
                top.fitted + (point.oy - top.scaled)
            else y: {
                var i: usize = 1;
                while (edges[i].font < point.fy) i += 1;
                const above = edges[i];
                if (above.font == point.fy) break :y above.fitted;
                const below = edges[i - 1];
                const scale = fixed.divFix(above.fitted - below.fitted, above.font - below.font);
                break :y below.fitted + fixed.mulFix(point.fy - below.font, scale);
            };
            point.touched = true;
        }
    }

    /// Move the remaining points with the touched points before and after
    /// them on the contour.
    fn alignWeakPoints(self: *Hinter) void {
        var contour: usize = 0;
        for (self.ends) |end| {
            const points = self.points[contour .. @as(usize, end) + 1];
            contour = @as(usize, end) + 1;

            const first = for (points, 0..) |point, i| {
                if (point.touched) break i;
            } else continue;
            var last = first;
            for (points[first + 1 ..], first + 1..) |point, i| {
                if (!point.touched) continue;
                interpolate(points[last + 1 .. i], points[last], point);
                last = i;
            }
            if (first == last) {
                const shift = points[first].y - points[first].oy;
                for (points) |*point| point.y = point.oy + shift;
            } else {
                interpolate(points[last + 1 ..], points[last], points[first]);
                interpolate(points[0..first], points[last], points[first]);
            }
        }
    }

    fn interpolate(points: []Point, a: Point, b: Point) void {
        const low, const high = if (a.oy > b.oy) .{ b, a } else .{ a, b };
        const flat = low.y == high.y or low.oy == high.oy;
        const scale = if (flat) 0 else fixed.divFix(high.y - low.y, high.oy - low.oy);
        for (points) |*point| {
            point.y = if (point.oy <= low.oy)
                point.oy + (low.y - low.oy)
            else if (point.oy >= high.oy)
                point.oy + (high.y - high.oy)
            else
                low.y + fixed.mulFix(point.oy - low.oy, scale);
        }
    }
};
