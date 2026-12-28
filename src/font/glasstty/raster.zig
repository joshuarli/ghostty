//! An exact-coverage rasterizer, ported from FreeType's smooth rasterizer.
//! See ../glasstty.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Outline = @import("Outline.zig");
const Vector = Outline.Vector;

/// A pixel in the rasterizer's coordinates, which have 8 fractional bits.
const one: i32 = 256;

pub const Bitmap = struct {
    /// One byte of coverage for each pixel, the top row first.
    data: []u8,
    width: u32,
    height: u32,

    /// The distance from the origin to the left edge and to the top edge.
    left: i32,
    top: i32,

    pub fn deinit(self: *Bitmap, alloc: Allocator) void {
        alloc.free(self.data);
    }
};

pub fn render(alloc: Allocator, source: *const Outline) Allocator.Error!Bitmap {
    const box = source.controlBox();
    const left = box.x_min >> 6;
    const bottom = box.y_min >> 6;
    const right = (box.x_max + 63) >> 6;
    const top = (box.y_max + 63) >> 6;
    const width: u32 = @intCast(right - left);
    const height: u32 = @intCast(top - bottom);

    var outline = source.*;
    outline.translate(-left * 64, -bottom * 64);

    // The box contains all points, but a point on its right or top edge
    // belongs to the next pixel. Those pixels have no coverage.
    const cells = try alloc.alloc(Cell, (width + 1) * (height + 1));
    defer alloc.free(cells);
    @memset(cells, .{});
    var worker: Worker = .{ .cells = cells, .stride = width + 1, .cell = undefined, .x = undefined, .y = undefined };
    outline.decompose(&worker);

    const data = try alloc.alloc(u8, width * height);
    for (0..height) |y| {
        const row = data[(height - 1 - y) * width ..][0..width];
        var cover: i32 = 0;
        for (row, cells[y * worker.stride ..][0..width]) |*pixel, cell| {
            cover += cell.cover * (one * 2);
            pixel.* = coverage(cover - cell.area);
        }
    }
    return .{ .data = data, .width = width, .height = height, .left = left, .top = top };
}

/// The non-zero winding rule.
fn coverage(area: i32) u8 {
    const value = area >> 9;
    return @intCast(@min(255, if (value < 0) ~value else value));
}

const Cell = struct {
    /// The height that edges cross in this pixel, which covers all the
    /// pixels to its right.
    cover: i32 = 0,
    /// Twice the area to the left of the edges in this pixel.
    area: i32 = 0,
};

const Worker = struct {
    cells: []Cell,
    stride: usize,
    cell: *Cell,
    x: i32,
    y: i32,

    pub fn moveTo(self: *Worker, to: Vector) void {
        self.x = to.x * 4;
        self.y = to.y * 4;
        self.setCell(self.x >> 8, self.y >> 8);
    }

    pub fn lineTo(self: *Worker, to: Vector) void {
        self.line(to.x * 4, to.y * 4);
    }

    /// Flatten a curve by forward differences in 32.32 fixed point.
    pub fn conicTo(self: *Worker, control: Vector, to: Vector) void {
        const bx: i64 = control.x * 4 - self.x;
        const by: i64 = control.y * 4 - self.y;
        const ax: i64 = to.x * 4 - control.x * 4 - bx;
        const ay: i64 = to.y * 4 - control.y * 4 - by;

        // Each bisection divides the deviation from a line by four.
        var deviation = @max(@abs(ax), @abs(ay));
        if (deviation <= one / 4) return self.line(to.x * 4, to.y * 4);
        var shift: u5 = 0;
        while (deviation > one / 4) : (shift += 1) deviation >>= 2;

        const s1: u6 = 33 - @as(u6, shift);
        const s2: u6 = 33 - 2 * @as(u6, shift);
        const rx = ax << s2;
        const ry = ay << s2;
        var qx = (bx << s1) + (ax << (s2 - 1));
        var qy = (by << s1) + (ay << (s2 - 1));
        var px = @as(i64, self.x) << 32;
        var py = @as(i64, self.y) << 32;
        for (0..@as(usize, 1) << shift) |_| {
            px += qx;
            py += qy;
            qx += rx;
            qy += ry;
            self.line(@intCast(px >> 32), @intCast(py >> 32));
        }
    }

    fn setCell(self: *Worker, x: i32, y: i32) void {
        self.cell = &self.cells[@as(usize, @intCast(y)) * self.stride + @as(usize, @intCast(x))];
    }

    fn integrate(self: *Worker, height: i32, width: i32) void {
        self.cell.cover += height;
        self.cell.area += height * width;
    }

    fn line(self: *Worker, to_x: i32, to_y: i32) void {
        defer {
            self.x = to_x;
            self.y = to_y;
        }

        var ex1 = self.x >> 8;
        var ey1 = self.y >> 8;
        const ex2 = to_x >> 8;
        const ey2 = to_y >> 8;
        var fx1 = self.x & (one - 1);
        var fy1 = self.y & (one - 1);
        const dx: i64 = to_x - self.x;
        const dy: i64 = to_y - self.y;

        if (ex1 == ex2 and ey1 == ey2) {
            // Stays in the cell.
        } else if (dy == 0) {
            self.setCell(ex2, ey2);
            return;
        } else if (dx == 0) {
            const leave: i32 = if (dy > 0) one else 0;
            while (ey1 != ey2) {
                self.integrate(leave - fy1, fx1 * 2);
                fy1 = one - leave;
                ey1 += if (dy > 0) 1 else -1;
                self.setCell(ex1, ey1);
            }
        } else {
            // The sign of the product of the direction and the vector to
            // a corner of the cell tells which side the line leaves by.
            var prod: i64 = dx * fy1 - dy * fx1;
            const dx_r: i64 = if (ex1 != ex2) @divTrunc(0xFFFFFFFF, dx) else 0;
            const dy_r: i64 = if (ey1 != ey2) @divTrunc(0xFFFFFFFF, dy) else 0;
            while (ex1 != ex2 or ey1 != ey2) {
                var fx2: i32 = undefined;
                var fy2: i32 = undefined;
                if (prod - dx * one > 0 and prod <= 0) { // left
                    fx2 = 0;
                    fy2 = divide(-prod, -dx_r);
                    prod -= dy * one;
                    self.integrate(fy2 - fy1, fx1 + fx2);
                    fx1 = one;
                    fy1 = fy2;
                    ex1 -= 1;
                } else if (prod - dx * one + dy * one > 0 and prod - dx * one <= 0) { // up
                    prod -= dx * one;
                    fx2 = divide(-prod, dy_r);
                    fy2 = one;
                    self.integrate(fy2 - fy1, fx1 + fx2);
                    fx1 = fx2;
                    fy1 = 0;
                    ey1 += 1;
                } else if (prod + dy * one >= 0 and prod - dx * one + dy * one <= 0) { // right
                    prod += dy * one;
                    fx2 = one;
                    fy2 = divide(prod, dx_r);
                    self.integrate(fy2 - fy1, fx1 + fx2);
                    fx1 = 0;
                    fy1 = fy2;
                    ex1 += 1;
                } else { // down
                    fx2 = divide(prod, -dy_r);
                    fy2 = 0;
                    prod += dx * one;
                    self.integrate(fy2 - fy1, fx1 + fx2);
                    fx1 = fx2;
                    fy1 = one;
                    ey1 -= 1;
                }
                self.setCell(ex1, ey1);
            }
        }
        self.integrate((to_y & (one - 1)) - fy1, fx1 + (to_x & (one - 1)));
    }

    /// Divide by multiplying with a 0.32 reciprocal.
    fn divide(a: i64, reciprocal: i64) i32 {
        return @intCast((@as(u64, @bitCast(a)) *% @as(u64, @bitCast(reciprocal))) >> 32);
    }
};
