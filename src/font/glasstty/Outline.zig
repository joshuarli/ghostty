//! A glyph outline of lines and quadratic curves. It is loaded in font units
//! and scaled to 26.6 pixels. See ../glasstty.zig for the origin.
const Outline = @This();

const std = @import("std");
const data = @import("data.zig");
const fixed = @import("fixed.zig");

points: [data.max_points]Point,
point_count: u16,

/// The last point of each contour.
ends: [data.max_contours]u16,
contour_count: u16,

pub const Point = struct { x: i32, y: i32, on_curve: bool };

pub const Box = struct {
    x_min: i32,
    y_min: i32,
    x_max: i32,
    y_max: i32,

    const empty: Box = .{
        .x_min = std.math.maxInt(i32),
        .y_min = std.math.maxInt(i32),
        .x_max = std.math.minInt(i32),
        .y_max = std.math.minInt(i32),
    };

    fn include(self: *Box, x: i32, y: i32) void {
        self.x_min = @min(self.x_min, x);
        self.y_min = @min(self.y_min, y);
        self.x_max = @max(self.x_max, x);
        self.y_max = @max(self.y_max, y);
    }
};

/// The factors from font units to 26.6 pixels.
pub const Scale = struct { x: i32, y: i32 };

/// Load a glyph in font units, relative to the left edge that its 'hmtx'
/// bearing defines.
pub fn load(glyph: u16) Outline {
    var self: Outline = undefined;
    const x_min = self.read(glyph);
    self.translate(data.bearing(glyph) - x_min, 0);
    return self;
}

/// Load a glyph scaled to 26.6 pixels, without hinting.
pub fn loadScaled(glyph: u16, scale: Scale) Outline {
    var self: Outline = undefined;
    const x_min = self.read(glyph);
    for (self.slice()) |*point| {
        point.x = fixed.mulFix(point.x, scale.x);
        point.y = fixed.mulFix(point.y, scale.y);
    }
    self.translate(-fixed.mulFix(x_min - data.bearing(glyph), scale.x), 0);
    return self;
}

/// Read the points of a glyph and return the left edge from its header.
fn read(self: *Outline, glyph: u16) i32 {
    self.point_count = 0;
    self.contour_count = 0;
    const entry = data.entry(glyph) orelse return data.bearing(glyph);

    // The font is embedded and fixed, so it always has the data it promises.
    var reader: std.Io.Reader = .fixed(entry);
    self.contour_count = reader.takeInt(u16, .big) catch unreachable;
    const x_min = reader.takeInt(i16, .big) catch unreachable;
    reader.toss(6);
    for (self.ends[0..self.contour_count]) |*end| end.* = reader.takeInt(u16, .big) catch unreachable;
    self.point_count = self.ends[self.contour_count - 1] + 1;
    const instructions = reader.takeInt(u16, .big) catch unreachable;
    reader.toss(instructions);

    const Flags = packed struct(u8) {
        on_curve: bool,
        x_short: bool,
        y_short: bool,
        repeat: bool,
        x_same_or_positive: bool,
        y_same_or_positive: bool,
        overlap: bool,
        reserved: bool,
    };
    var flags: [data.max_points]Flags = undefined;
    var i: usize = 0;
    while (i < self.point_count) {
        const flag: Flags = @bitCast(reader.takeByte() catch unreachable);
        const count: usize = if (flag.repeat) 1 + @as(usize, reader.takeByte() catch unreachable) else 1;
        @memset(flags[i..][0..count], flag);
        i += count;
    }

    var x: i32 = 0;
    for (self.slice(), flags[0..self.point_count]) |*point, flag| {
        x += delta(&reader, flag.x_short, flag.x_same_or_positive);
        point.x = x;
        point.on_curve = flag.on_curve;
    }
    var y: i32 = 0;
    for (self.slice(), flags[0..self.point_count]) |*point, flag| {
        y += delta(&reader, flag.y_short, flag.y_same_or_positive);
        point.y = y;
    }
    return x_min;
}

fn delta(reader: *std.Io.Reader, short: bool, same_or_positive: bool) i32 {
    if (short) {
        const distance: i32 = reader.takeByte() catch unreachable;
        return if (same_or_positive) distance else -distance;
    }
    return if (same_or_positive) 0 else reader.takeInt(i16, .big) catch unreachable;
}

pub fn slice(self: *Outline) []Point {
    return self.points[0..self.point_count];
}

pub fn constSlice(self: *const Outline) []const Point {
    return self.points[0..self.point_count];
}

pub fn translate(self: *Outline, x: i32, y: i32) void {
    for (self.slice()) |*point| {
        point.x += x;
        point.y += y;
    }
}

/// The box around all points, including the control points of curves.
pub fn controlBox(self: *const Outline) Box {
    if (self.point_count == 0) return .{ .x_min = 0, .y_min = 0, .x_max = 0, .y_max = 0 };
    var box: Box = .empty;
    for (self.constSlice()) |point| box.include(point.x, point.y);
    return box;
}

/// The box around the drawn outline.
pub fn boundingBox(self: *const Outline) Box {
    if (self.point_count == 0) return .{ .x_min = 0, .y_min = 0, .x_max = 0, .y_max = 0 };
    var bounds: Bounds = .{ .box = .empty, .last = undefined };
    for (self.constSlice()) |point| if (point.on_curve) bounds.box.include(point.x, point.y);
    self.decompose(&bounds);
    return bounds.box;
}

const Bounds = struct {
    box: Box,
    last: Vector,

    pub fn moveTo(self: *Bounds, to: Vector) void {
        self.box.include(to.x, to.y);
        self.last = to;
    }

    pub fn lineTo(self: *Bounds, to: Vector) void {
        self.last = to;
    }

    pub fn conicTo(self: *Bounds, control: Vector, to: Vector) void {
        const box = &self.box;
        box.include(to.x, to.y);
        if (control.x < box.x_min or control.x > box.x_max) {
            const x = extremum(self.last.x, control.x, to.x);
            box.x_min = @min(box.x_min, x);
            box.x_max = @max(box.x_max, x);
        }
        if (control.y < box.y_min or control.y > box.y_max) {
            const y = extremum(self.last.y, control.y, to.y);
            box.y_min = @min(box.y_min, y);
            box.y_max = @max(box.y_max, y);
        }
        self.last = to;
    }

    fn extremum(from: i32, control: i32, to: i32) i32 {
        const a = from - control;
        const b = to - control;
        return control + fixed.mulDiv(a, b, a + b);
    }
};

pub const Vector = struct { x: i32, y: i32 };

/// Give the outline to a sink with moveTo, lineTo and conicTo.
pub fn decompose(self: *const Outline, sink: anytype) void {
    var first: usize = 0;
    for (self.ends[0..self.contour_count]) |end| {
        const contour = self.points[first .. @as(usize, end) + 1];
        first = @as(usize, end) + 1;

        // A contour can begin with a control point. It then starts at its
        // last point, or between the two if that is a control point as well.
        var points = contour;
        const last = contour[contour.len - 1];
        const start: Vector = if (contour[0].on_curve) start: {
            points = contour[1..];
            break :start vector(contour[0]);
        } else if (last.on_curve) start: {
            points = contour[0 .. contour.len - 1];
            break :start vector(last);
        } else middle(vector(contour[0]), vector(last));

        sink.moveTo(start);
        var control: ?Vector = null;
        for (points) |point| {
            const to = vector(point);
            if (point.on_curve) {
                if (control) |c| sink.conicTo(c, to) else sink.lineTo(to);
                control = null;
            } else {
                if (control) |c| sink.conicTo(c, middle(c, to));
                control = to;
            }
        }
        if (control) |c| sink.conicTo(c, start) else sink.lineTo(start);
    }
}

fn vector(point: Point) Vector {
    return .{ .x = point.x, .y = point.y };
}

fn middle(a: Vector, b: Vector) Vector {
    return .{ .x = @divTrunc(a.x + b.x, 2), .y = @divTrunc(a.y + b.y, 2) };
}

/// Make a scaled outline bolder by moving each point outwards.
pub fn embolden(self: *Outline, amount: i32) void {
    const strength = @divTrunc(amount, 2);
    if (strength == 0) return;
    const clockwise = self.isClockwise() orelse return;

    var first: usize = 0;
    for (self.ends[0..self.contour_count]) |end| {
        const contour = self.points[first .. @as(usize, end) + 1];
        first = @as(usize, end) + 1;

        // Points i to j coincide, and k is the first point that was moved.
        // The direction and length of the segment into i and out of j are
        // `in` and `out`. The anchor is the segment into k.
        var in: Direction = .zero;
        var anchor: Direction = .zero;
        var i = contour.len - 1;
        var j: usize = 0;
        var k: ?usize = null;
        while (j != i and i != k) : (j = (j + 1) % contour.len) {
            const out: Direction = if (j != k)
                .init(contour[j].x - contour[i].x, contour[j].y - contour[i].y)
            else
                anchor;
            if (j != k and out.len == 0) continue;

            if (in.len != 0) {
                if (k == null) {
                    k = i;
                    anchor = in;
                }
                const shift = shiftBetween(in, out, strength, clockwise);
                while (i != j) : (i = (i + 1) % contour.len) {
                    contour[i].x += strength + shift.x;
                    contour[i].y += strength + shift.y;
                }
            } else i = j;
            in = out;
        }
    }
}

/// How far to move the point between two segments, along their bisector.
fn shiftBetween(in: Direction, out: Direction, strength: i32, clockwise: bool) Vector {
    const cos = fixed.mulFix(in.x, out.x) + fixed.mulFix(in.y, out.y);
    // Do not move the point of a sharp turn (about 160 degrees or more).
    if (cos <= -0xF000) return .{ .x = 0, .y = 0 };
    const d = cos + 0x10000;

    const sin = fixed.mulFix(out.x, in.y) - fixed.mulFix(out.y, in.x);
    const q = if (clockwise) -sin else sin;
    const x = if (clockwise) -(in.y + out.y) else in.y + out.y;
    const y = if (clockwise) in.x + out.x else -(in.x + out.x);

    // Limit the distance, so that short segments do not turn around.
    const len = @min(in.len, out.len);
    return if (fixed.mulFix(strength, q) <= fixed.mulFix(len, d)) .{
        .x = fixed.mulDiv(x, strength, d),
        .y = fixed.mulDiv(y, strength, d),
    } else .{
        .x = fixed.mulDiv(x, len, q),
        .y = fixed.mulDiv(y, len, q),
    };
}

/// A 16.16 unit vector and the length it had.
const Direction = struct {
    x: i32,
    y: i32,
    len: i32,

    const zero: Direction = .{ .x = 0, .y = 0, .len = 0 };

    fn init(vx: i32, vy: i32) Direction {
        var x: u32 = @abs(vx);
        var y: u32 = @abs(vy);
        if (x == 0 and y == 0) return .zero;
        if (x == 0) return .{ .x = 0, .y = if (vy < 0) -0x10000 else 0x10000, .len = @intCast(y) };
        if (y == 0) return .{ .x = if (vx < 0) -0x10000 else 0x10000, .y = 0, .len = @intCast(x) };

        // Estimate the length and scale the vector so that it is between
        // 2/3 and 4/3 in 16.16.
        var len = estimate(x, y);
        const zeros: i32 = @clz(len);
        const shift = zeros - 15 - @intFromBool(len >= @as(u32, 0xAAAAAAAA) >> @intCast(zeros));
        if (shift > 0) {
            x <<= @intCast(shift);
            y <<= @intCast(shift);
            len = estimate(x, y);
        } else {
            x >>= @intCast(-shift);
            y >>= @intCast(-shift);
            len >>= @intCast(-shift);
        }

        // Newton's iterations for the reciprocal length.
        const sx: i32 = @intCast(x);
        const sy: i32 = @intCast(y);
        var b = 0x10000 - @as(i32, @intCast(len));
        var u: i32 = undefined;
        var v: i32 = undefined;
        while (true) {
            u = sx + (sx *% b >> 16);
            v = sy + (sy *% b >> 16);
            var z = @divTrunc(-%(u *% u +% v *% v), 0x200);
            z = @divTrunc(z *% ((0x10000 + b) >> 8), 0x10000);
            b += z;
            if (z <= 0) break;
        }

        len = @intCast(0x10000 + @divTrunc(u *% sx +% v *% sy, 0x10000));
        if (shift > 0)
            len = (len + (@as(u32, 1) << @intCast(shift - 1))) >> @intCast(shift)
        else
            len <<= @intCast(-shift);
        return .{
            .x = if (vx < 0) -u else u,
            .y = if (vy < 0) -v else v,
            .len = @intCast(len),
        };
    }

    fn estimate(x: u32, y: u32) u32 {
        return @max(x, y) + (@min(x, y) >> 1);
    }
};

/// Whether filled contours are clockwise. Null if the outline has no area.
fn isClockwise(self: *const Outline) ?bool {
    var area: i64 = 0;
    var first: usize = 0;
    for (self.ends[0..self.contour_count]) |end| {
        const contour = self.points[first .. @as(usize, end) + 1];
        first = @as(usize, end) + 1;
        var previous = contour[contour.len - 1];
        for (contour) |point| {
            area += @as(i64, point.y - previous.y) * (point.x + previous.x);
            previous = point;
        }
    }
    return if (area == 0) null else area < 0;
}
