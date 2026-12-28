//! The black phosphor CRT effect of shaders/black-phosphor-pulse.glsl as a CPU
//! kernel. It reads a finished frame and writes a separate one, because the
//! effect samples neighbors and must never see its own output.
//!
//! The constants and the order of operations follow the shader. The Metal
//! test in ../metal/crt_test.zig runs the shader itself and compares.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Pixel = @import("Target.zig").Pixel;
const Rect = @import("Damage.zig").Rect;
const Damage = @import("Damage.zig").Damage;
const raster = @import("raster.zig");

const curvature = 0.048;
const glow_radius_px = 2.35;
const glow_strength = 0.82;
const rgb_fringe = 0.105;
const scanline_period_px = 6.0;
const scanline_dark = 0.18;
const aperture_dark = 0.06;
const vignette_dark = 0.165;
const rim_dark = 0.05;
const glass_edge_width = 0.006;
const pulse_period_s = 3.8;
const phase_per_pixel = 0.0029;
const pulse_ink = 0.32;
const pulse_fill = 0.17;
const pulse_lift = 0.040;
const bg_min = 0.018;
const bg_full = 0.060;
const sel_min = 0.025;
const sel_full = 0.075;
const probe_x_px = 7.0;
const probe_y_px = 5.0;
const brightness = 1.18;

/// Pixels processed together. Spans start on multiples of this so a partial
/// update computes exactly what a full one does.
const lanes = 8;
const Lanes = @Vector(lanes, f32);
const LaneBytes = @Vector(lanes, u32);
const Color = [3]Lanes;

const tile_shift = 4;
const mixed_tile = std.math.maxInt(u64);
const max_rects = 64;

/// Threads used for a large update, each rendering at least min_band pixels.
const max_workers = 6;
const min_band = 1 << 18;

/// The per-pixel functions check bounds only in debug builds. Their indexes
/// come from coordinates that are clamped or padded, and the checks cost a
/// third of the time.
const checked = builtin.mode == .debug;

pub const Params = struct {
    /// Sample and write through the sRGB transfer function, as a GPU does with
    /// sRGB textures.
    linear: bool,
    background: [3]u8,
    selection: [3]u8,
};

/// Pixels in an output row that the pulse animates.
const Span = struct {
    start: u32 = 0,
    end: u32 = 0,

    fn isEmpty(self: Span) bool {
        return self.end <= self.start;
    }
};

pub const Crt = struct {
    alloc: Allocator,
    width: u32 = 0,
    height: u32 = 0,
    params: ?Params = null,
    pixels: []Pixel = &.{},
    pulses: []Span = &.{},
    /// The color filling each source tile, or mixed_tile.
    tiles: []u64 = &.{},
    /// Rows to render in the current update.
    work: []Work = &.{},
    windows: [max_workers]Window = @splat(.{}),
    rects: std.ArrayList(Rect) = .empty,

    const Work = struct { y: u32, span: Span };

    pub fn init(alloc: Allocator) Crt {
        return .{ .alloc = alloc };
    }

    pub fn deinit(self: *Crt) void {
        self.free();
        self.rects.deinit(self.alloc);
        self.* = undefined;
    }

    fn free(self: *Crt) void {
        self.alloc.free(self.pixels);
        self.alloc.free(self.pulses);
        self.alloc.free(self.tiles);
        self.alloc.free(self.work);
        for (&self.windows) |*window| {
            window.deinit(self.alloc);
            window.* = .{};
        }
    }

    /// Whether any pixel changes with time alone.
    pub fn animates(self: *const Crt) bool {
        for (self.pulses) |span| if (!span.isEmpty()) return true;
        return false;
    }

    /// Bring the output up to date with source at the given time. Returns the
    /// output pixels that may have changed, valid until the next call.
    pub fn update(
        self: *Crt,
        source: []const Pixel,
        width: u32,
        height: u32,
        source_damage: Damage,
        params: Params,
        time_s: f64,
    ) Allocator.Error!Damage {
        std.debug.assert(source.len >= @as(usize, width) * height);
        if (width != self.width or height != self.height) try self.resize(width, height);
        const full = source_damage == .full or
            self.params == null or !std.meta.eql(self.params.?, params);
        // Until this update succeeds, the output matches no parameters.
        self.params = null;
        self.updateTiles(source, if (full) .full else source_damage);

        self.rects.clearRetainingCapacity();
        var work: std.ArrayList(Work) = .initBuffer(self.work);
        var work_pixels: usize = 0;
        for (self.pulses, 0..) |pulse, y_usize| {
            const y: u32 = @intCast(y_usize);
            const rows = sourceRows(y, height);
            const span: Span = if (full or
                source_damage.intersects(0, rows[0], width, rows[1] - rows[0] + 1))
                .{ .start = 0, .end = width }
            else if (!pulse.isEmpty())
                pulse
            else
                continue;
            work.appendAssumeCapacity(.{ .y = y, .span = span });
            work_pixels += span.end - span.start;
            try self.damageRow(y, span);
        }

        const pass: Pass = .init(self, source, params, time_s);
        try self.render(&pass, work.items, work_pixels);
        self.params = params;
        if (full or self.rects.items.len > max_rects) return .full;
        return .{ .rects = self.rects.items };
    }

    /// Split the rows over threads. A thread that cannot start costs time, not
    /// correctness: its rows are rendered here.
    fn render(self: *Crt, pass: *const Pass, work: []const Work, pixels: usize) Allocator.Error!void {
        const wanted = std.math.clamp(pixels / min_band, 1, max_workers);
        const workers = if (wanted == 1) 1 else @min(wanted, std.Thread.getCpuCount() catch 1);
        for (self.windows[0..workers]) |*window| try window.prepare(self.alloc, self.width, self.height);

        var threads: [max_workers]?std.Thread = @splat(null);
        defer for (threads) |thread| if (thread) |t| t.join();
        const share = std.math.divCeil(usize, work.len, workers) catch unreachable;
        for (1..workers) |i| {
            const band = work[@min(i * share, work.len)..@min((i + 1) * share, work.len)];
            const window = &self.windows[i];
            threads[i] = std.Thread.spawn(.{}, Pass.run, .{ pass, window, band }) catch null;
            if (threads[i] == null) pass.run(window, band);
        }
        pass.run(&self.windows[0], work[0..@min(share, work.len)]);
    }

    fn damageRow(self: *Crt, y: u32, span: Span) Allocator.Error!void {
        if (self.rects.items.len > 0) {
            const last = &self.rects.items[self.rects.items.len - 1];
            if (last.bottom() == y) {
                const start = @min(last.x, span.start);
                last.width = @max(last.right(), span.end) - start;
                last.x = start;
                last.height += 1;
                return;
            }
        }
        try self.rects.append(self.alloc, .{
            .x = span.start,
            .y = y,
            .width = span.end - span.start,
            .height = 1,
        });
    }

    fn resize(self: *Crt, width: u32, height: u32) Allocator.Error!void {
        const alloc = self.alloc;
        const pixels = try alloc.alloc(Pixel, @as(usize, width) * height);
        errdefer alloc.free(pixels);
        const pulses = try alloc.alloc(Span, height);
        errdefer alloc.free(pulses);
        const tiles = try alloc.alloc(u64, @as(usize, tileCount(width)) * tileCount(height));
        errdefer alloc.free(tiles);
        const work = try alloc.alloc(Work, height);

        self.free();
        @memset(pulses, .{});
        self.width = width;
        self.height = height;
        self.params = null;
        self.pixels = pixels;
        self.pulses = pulses;
        self.tiles = tiles;
        self.work = work;
    }

    fn updateTiles(self: *Crt, source: []const Pixel, damage: Damage) void {
        const columns = tileCount(self.width);
        for (0..tileCount(self.height)) |ty| {
            const y0: u32 = @intCast(ty << tile_shift);
            const y1 = @min(y0 + (1 << tile_shift), self.height);
            if (!damage.intersects(0, y0, self.width, y1 - y0)) continue;
            for (self.tiles[ty * columns ..][0..columns], 0..) |*tile, tx| {
                const x0 = tx << tile_shift;
                const x1 = @min(x0 + (1 << tile_shift), self.width);
                const color = source[@as(usize, y0) * self.width + x0];
                tile.* = uniform: {
                    for (y0..y1) |y| {
                        for (source[y * self.width ..][x0..x1]) |pixel| {
                            if (pixel != color) break :uniform mixed_tile;
                        }
                    }
                    break :uniform color;
                };
            }
        }
    }
};

fn tileCount(pixels: u32) u32 {
    return (pixels + (1 << tile_shift) - 1) >> tile_shift;
}

/// The first and last source row that output row y can read. The warp moves a
/// row further from the center as it nears the left and right edges.
fn sourceRows(y: u32, height: u32) [2]u32 {
    const h: f32 = @floatFromInt(height);
    const row: f32 = @floatFromInt(y);
    const p = (row + 0.5) / h - 0.5;
    const middle = row + curvature * p * (p * p) * h;
    const side = row + curvature * p * (p * p + 0.25) * h;
    // One more row on each side absorbs rounding.
    const low = @floor(@min(middle, side) - probe_y_px) - 1;
    const high = @floor(@max(middle, side) + probe_y_px) + 2;
    return .{
        @intFromFloat(std.math.clamp(low, 0, h - 1)),
        @intFromFloat(std.math.clamp(high, 0, h - 1)),
    };
}

/// The source rows that one output row reads, decoded to floats with each
/// channel apart. Rows are padded with their edge pixels, so horizontal
/// sampling needs no clamping.
const Window = struct {
    values: []f32 = &.{},
    /// The source row held at row % rows.len.
    rows: []u32 = &.{},
    padding: usize = 0,
    stride: usize = 0,

    const channels = 4;

    fn deinit(self: *Window, alloc: Allocator) void {
        alloc.free(self.values);
        alloc.free(self.rows);
    }

    fn prepare(self: *Window, alloc: Allocator, width: u32, height: u32) Allocator.Error!void {
        if (self.rows.len == 0) {
            var count: u32 = 1;
            for (0..height) |y| {
                const rows = sourceRows(@intCast(y), height);
                count = @max(count, rows[1] - rows[0] + 1);
            }
            // The corners are warped by a quarter of the curvature.
            const warp: usize = @intFromFloat(@ceil(curvature * 0.25 * @as(f32, @floatFromInt(width))));
            self.padding = warp + @as(usize, probe_x_px) + lanes + 2;
            self.stride = width + 2 * self.padding;
            const values = try alloc.alloc(f32, self.stride * channels * count);
            errdefer alloc.free(values);
            self.rows = try alloc.alloc(u32, count);
            self.values = values;
        }
        @memset(self.rows, std.math.maxInt(u32));
    }

    /// Where pixel zero of a channel would be, for a row inside the image.
    fn row(self: *const Window, y: usize, channel: usize) [*]f32 {
        @setRuntimeSafety(checked);
        const start = (y % self.rows.len * channels + channel) * self.stride + self.padding;
        return self.values.ptr + start;
    }

    fn decode(self: *Window, pass: *const Pass, rows: [2]u32) void {
        @setRuntimeSafety(checked);
        const width = pass.crt.width;
        for (rows[0]..rows[1] + 1) |y| {
            const slot = &self.rows[y % self.rows.len];
            if (slot.* == y) continue;
            slot.* = @intCast(y);
            const source = std.mem.sliceAsBytes(pass.source[y * width ..][0..width]);
            for (0..channels) |channel| {
                const table = if (channel == 3) &encoded_values else pass.decode;
                const values = (self.row(y, channel) - self.padding)[0..self.stride];
                for (values[self.padding..][0..width], 0..) |*value, x| {
                    value.* = table[source[x * channels + channel]];
                }
                @memset(values[0..self.padding], values[self.padding]);
                @memset(values[self.padding + width ..], values[self.padding + width - 1]);
            }
        }
    }
};

/// Everything constant while one update runs.
const Pass = struct {
    crt: *Crt,
    source: []const Pixel,
    decode: *const [256]f32,
    linear: bool,
    background: [3]f32,
    selection: [3]f32,
    phase: f32,
    width: f32,
    height: f32,

    fn init(crt: *Crt, source: []const Pixel, params: Params, time_s: f64) Pass {
        return .{
            .crt = crt,
            .source = source,
            .decode = if (params.linear) &linear_values else &encoded_values,
            .linear = params.linear,
            .background = reference(params.background),
            .selection = reference(params.selection),
            .phase = @floatCast(@mod(time_s / pulse_period_s, 1)),
            .width = @floatFromInt(crt.width),
            .height = @floatFromInt(crt.height),
        };
    }

    fn reference(color: [3]u8) [3]f32 {
        return .{ encoded_values[color[0]], encoded_values[color[1]], encoded_values[color[2]] };
    }

    fn run(self: *const Pass, window: *Window, work: []const Crt.Work) void {
        for (work) |item| {
            const pulse = self.row(window, item.y, item.span);
            // A span that only animates keeps its extent, because the pulse
            // region does not depend on time.
            if (item.span.end - item.span.start == self.crt.width) self.crt.pulses[item.y] = pulse;
        }
    }

    /// Render part of a row, and return the columns in it that pulse.
    fn row(self: *const Pass, window: *Window, y: u32, span: Span) Span {
        @setRuntimeSafety(checked);
        @setFloatMode(.optimized);
        const crt = self.crt;
        const out = crt.pixels[@as(usize, y) * crt.width ..][0..crt.width];
        const row_f: f32 = @floatFromInt(y);
        const py = (row_f + 0.5) / self.height - 0.5;
        const py2 = py * py;
        const abs_py = splat(@abs(py));

        var pulse: Span = .{};
        var decoded = false;
        var x0 = span.start - span.start % lanes;
        while (x0 < span.end) : (x0 += lanes) {
            const count = @min(lanes, span.end - x0);
            // Lanes past the last column repeat it, and are not written.
            const column = @min(splat(@floatFromInt(x0)) + lane_offsets, splat(self.width - 1));
            const px = (column + splat(0.5)) * splat(1 / self.width) - splat(0.5);
            const r2 = px * px + splat(py2);
            // Texel coordinates: texel n is centered on n, not n + 0.5.
            const sx = column + splat(curvature * self.width) * px * r2;
            const sy = splat(row_f) + splat(curvature * self.height * py) * r2;

            const u = (sx + splat(0.5)) * splat(1 / self.width);
            const v = (sy + splat(0.5)) * splat(1 / self.height);
            const line = (sy + splat(0.5)) * splat(1.0 / scanline_period_px);
            const scan = splat(1) - @abs(splat(2) * (line - floor(line)) - splat(1));
            const edge = @min(@min(u, splat(1) - u), @min(v, splat(1) - v));
            const glass = smoothstep(0, glass_edge_width, edge);
            const rim = smoothstep(0.44, 0.5, @max(@abs(px), abs_py));
            const optics = (splat(1) - splat(scanline_dark) * scan) *
                (splat(1) - splat(vignette_dark) * r2 - splat(rim_dark) * rim) *
                glass * splat(brightness);
            const loss = &grille[x0 % 3];

            var lit: Color = undefined;
            var center: Color = undefined;
            var fill: Color = undefined;
            var highlighted: Lanes = undefined;
            var alpha: LaneBytes = undefined;
            if (self.uniformColor(sx, sy)) |pixel| {
                const c: [4]u8 = @bitCast(pixel);
                for (&center, c[0..3]) |*to, from| to.* = splat(self.decode[from]);
                for (&lit, center, loss) |*to, from, l| to.* = from * l * optics;
                fill = center;
                highlighted = self.highlight(center, center);
                alpha = @splat(c[3]);
            } else {
                if (!decoded) {
                    window.decode(self, sourceRows(y, crt.height));
                    decoded = true;
                }
                const middle = self.sample(4, window, sx, sy);
                center = middle[0..3].*;
                alpha = toBytes(middle[3], 255);
                const left = self.sample(3, window, sx - splat(glow_radius_px), sy);
                const right = self.sample(3, window, sx + splat(glow_radius_px), sy);
                const above = self.sample(3, window, sx, sy - splat(glow_radius_px));
                const below = self.sample(3, window, sx, sy + splat(glow_radius_px));
                const zero = splat(0);
                const fringe: Color = .{
                    @max(left[0] - center[0], zero),
                    zero,
                    @max(right[2] - center[2], zero),
                };
                for (0..3) |i| {
                    const halo = splat(0.25) * (left[i] + right[i] + above[i] + below[i]);
                    lit[i] = center[i] + splat(rgb_fringe) * fringe[i] +
                        splat(glow_strength) * @max(halo - center[i], zero);
                    lit[i] *= loss[i] * optics;
                }

                const probe_a = self.sample(3, window, sx + splat(probe_x_px), sy + splat(probe_y_px));
                const probe_b = self.sample(3, window, sx - splat(probe_x_px), sy - splat(probe_y_px));
                for (&fill, probe_a, probe_b) |*to, a, b| to.* = splat(0.5) * (a + b);
                highlighted = self.highlight(probe_a, probe_b);
            }

            const pulsing = highlighted > splat(pulse_threshold);
            if (@reduce(.Or, pulsing)) {
                const position = splat(self.phase) - (sx + splat(0.5)) * splat(phase_per_pixel);
                const phase = position - floor(position);
                const wave = smoothstep(0, 1, splat(1) - @abs(splat(2) * phase - splat(1)));
                const amount = @select(f32, pulsing, highlighted * wave, splat(0));
                for (&lit, center, fill) |*to, c, f| {
                    to.* += amount * (splat(pulse_ink) * (c - f) + splat(pulse_fill) * f + splat(pulse_lift));
                }
                for (@as([lanes]bool, pulsing)[0..count], x0..) |set, x| {
                    if (!set) continue;
                    if (pulse.isEmpty()) pulse.start = @intCast(x);
                    pulse.end = @intCast(x + 1);
                }
            }

            const pixels: [lanes]Pixel = self.encode(lit) | alpha << @splat(24);
            @memcpy(out[x0..][0..count], pixels[0..count]);
        }
        return pulse;
    }

    /// The color of every texel these lanes can read, if there is only one.
    fn uniformColor(self: *const Pass, sx: Lanes, sy: Lanes) ?Pixel {
        @setRuntimeSafety(checked);
        const x0 = texel(sx[0] - probe_x_px, self.crt.width) >> tile_shift;
        const x1 = texel(sx[lanes - 1] + probe_x_px + 1, self.crt.width) >> tile_shift;
        const y0 = texel(@min(sy[0], sy[lanes - 1], sy[lanes / 2]) - probe_y_px - 1, self.crt.height) >> tile_shift;
        const y1 = texel(@max(sy[0], sy[lanes - 1], sy[lanes / 2]) + probe_y_px + 2, self.crt.height) >> tile_shift;
        const columns = tileCount(self.crt.width);
        const color = self.crt.tiles[y0 * columns + x0];
        if (color == mixed_tile) return null;
        for (y0..y1 + 1) |ty| {
            for (self.crt.tiles[ty * columns ..][x0 .. x1 + 1]) |tile| {
                if (tile != color) return null;
            }
        }
        return @intCast(color);
    }

    /// Bilinear filtering with coordinates clamped to the edge.
    inline fn sample(
        self: *const Pass,
        comptime channels: usize,
        window: *const Window,
        x: Lanes,
        y: Lanes,
    ) [channels]Lanes {
        @setRuntimeSafety(checked);
        @setFloatMode(.optimized);
        const fx = floor(x);
        const fy = floor(y);
        const wx = filterWeight(x - fx);
        const wy = filterWeight(y - fy);
        // The warp stretches a row by a few percent, so the lanes usually read
        // adjacent texels of one row pair, and otherwise mostly skip one.
        const skipped = fx - (splat(fx[0]) + lane_offsets);
        const one_row = @reduce(.And, fy == splat(fy[0]));

        var result: [channels]Lanes = undefined;
        if (one_row and @reduce(.And, skipped == splat(0))) {
            const top = texel(fy[0], self.crt.height);
            const bottom = texel(fy[0] + 1, self.crt.height);
            const offset = column0(fx[0], window);
            for (&result, 0..) |*to, channel| {
                const a = window.row(top, channel) - window.padding + offset;
                const b = window.row(bottom, channel) - window.padding + offset;
                to.* = bilinear(a[0..lanes].*, a[1..][0..lanes].*, b[0..lanes].*, b[1..][0..lanes].*, wx, wy);
            }
        } else if (one_row and @reduce(.And, @abs(skipped - splat(0.5)) == splat(0.5))) {
            const top = texel(fy[0], self.crt.height);
            const bottom = texel(fy[0] + 1, self.crt.height);
            const offset = column0(fx[0], window);
            const skip = skipped == splat(1);
            for (&result, 0..) |*to, channel| {
                const a = window.row(top, channel) - window.padding + offset;
                const b = window.row(bottom, channel) - window.padding + offset;
                to.* = bilinear(
                    @select(f32, skip, a[1..][0..lanes].*, a[0..lanes].*),
                    @select(f32, skip, a[2..][0..lanes].*, a[1..][0..lanes].*),
                    @select(f32, skip, b[1..][0..lanes].*, b[0..lanes].*),
                    @select(f32, skip, b[2..][0..lanes].*, b[1..][0..lanes].*),
                    wx,
                    wy,
                );
            }
        } else {
            var corners: [4][channels][lanes]f32 = undefined;
            inline for (0..lanes) |i| {
                const top = texel(fy[i], self.crt.height);
                const bottom = texel(fy[i] + 1, self.crt.height);
                const offset = column0(fx[i], window);
                for (0..channels) |channel| {
                    const a = window.row(top, channel) - window.padding + offset;
                    const b = window.row(bottom, channel) - window.padding + offset;
                    corners[0][channel][i] = a[0];
                    corners[1][channel][i] = a[1];
                    corners[2][channel][i] = b[0];
                    corners[3][channel][i] = b[1];
                }
            }
            for (&result, 0..) |*to, channel| to.* = bilinear(
                corners[0][channel],
                corners[1][channel],
                corners[2][channel],
                corners[3][channel],
                wx,
                wy,
            );
        }
        return result;
    }

    /// Offset of a column from the start of a padded row, with room to read a
    /// block of lanes and two more columns.
    inline fn column0(x: f32, window: *const Window) usize {
        @setRuntimeSafety(checked);
        const offset: isize = @as(isize, @intFromFloat(x)) + @as(isize, @intCast(window.padding));
        std.debug.assert(offset >= 0 and offset + lanes + 1 < window.stride);
        return @intCast(offset);
    }

    /// How strongly pixels belong to a filled, unselected highlight.
    inline fn highlight(self: *const Pass, probe_a: Color, probe_b: Color) Lanes {
        @setRuntimeSafety(checked);
        @setFloatMode(.optimized);
        var spread = splat(0);
        var from_background = splat(0);
        var from_background_squared = splat(0);
        var from_selection = splat(0);
        for (probe_a, probe_b, self.background, self.selection) |a, b, background, selection| {
            const fill = splat(0.5) * (a + b);
            spread = @max(spread, @abs(a - b));
            from_background = @max(from_background, @abs(fill - splat(background)));
            from_background_squared = @max(from_background_squared, @abs(fill - splat(background * background)));
            from_selection = @max(from_selection, @abs(fill - splat(selection)));
        }
        return (splat(1) - smoothstep(0.07, 0.16, spread)) *
            smoothstep(bg_min, bg_full, @min(from_background, from_background_squared)) *
            smoothstep(sel_min, sel_full, from_selection);
    }

    inline fn encode(self: *const Pass, color: Color) LaneBytes {
        @setRuntimeSafety(checked);
        var bytes: [3]LaneBytes = undefined;
        if (self.linear) {
            const r: [lanes]u32 = toBytes(color[0], 65535);
            const g: [lanes]u32 = toBytes(color[1], 65535);
            const b: [lanes]u32 = toBytes(color[2], 65535);
            var encoded: [3][lanes]u32 = undefined;
            for (0..lanes) |i| {
                const rgb = raster.encodeLinear(r[i], g[i], b[i]);
                for (&encoded, rgb) |*to, value| to[i] = value;
            }
            for (&bytes, encoded) |*to, values| to.* = values;
        } else {
            for (&bytes, color) |*to, value| to.* = toBytes(value, 255);
        }
        return bytes[0] | bytes[1] << @splat(8) | bytes[2] << @splat(16);
    }
};

const pulse_threshold = 0.02;

/// Baseline x86_64 rounds toward zero only when converting to integers. There,
/// @floor calls the C library once for each lane.
const has_floor = builtin.cpu.arch != .x86_64 or builtin.cpu.has(.x86, .sse4_1);

/// Round down values that fit an i32.
inline fn floor(value: Lanes) Lanes {
    return if (has_floor) @floor(value) else floorWithoutInstruction(value);
}

inline fn floorWithoutInstruction(value: Lanes) Lanes {
    const whole: Lanes = @floatFromInt(@as(@Vector(lanes, i32), @intFromFloat(value)));
    return whole - @select(f32, whole > value, splat(1), splat(0));
}

const lane_offsets: Lanes = offsets: {
    var values: [lanes]f32 = undefined;
    for (&values, 0..) |*value, i| value.* = i;
    break :offsets values;
};

/// The aperture grille darkens two of three channels in each column. Indexed by
/// the first column modulo three, then by channel.
const grille: [3][3]Lanes = phases: {
    var phases: [3][3]Lanes = undefined;
    for (&phases, 0..) |*phase, first| {
        for (phase, 0..) |*channel, kept| {
            var values: [lanes]f32 = @splat(1 - aperture_dark);
            for (&values, first..) |*value, x| {
                if (x % 3 == kept) value.* = 1;
            }
            channel.* = values;
        }
    }
    break :phases phases;
};

const encoded_values: [256]f32 = values: {
    var values: [256]f32 = undefined;
    for (&values, 0..) |*value, i| value.* = @as(f32, i) / 255.0;
    break :values values;
};

const linear_values: [256]f32 = values: {
    @setEvalBranchQuota(100_000);
    var values: [256]f32 = undefined;
    for (&values, encoded_values) |*value, encoded| value.* = raster.toLinear(encoded);
    break :values values;
};

inline fn splat(value: f32) Lanes {
    return @splat(value);
}

inline fn texel(value: f32, count: u32) usize {
    @setRuntimeSafety(checked);
    const index: i32 = @intFromFloat(value);
    return @intCast(std.math.clamp(index, 0, @as(i32, @intCast(count)) - 1));
}

inline fn smoothstep(comptime low: f32, comptime high: f32, value: Lanes) Lanes {
    @setFloatMode(.optimized);
    const t = @min(@max((value - splat(low)) * splat(1.0 / (high - low)), splat(0)), splat(1));
    return t * t * (splat(3) - splat(2) * t);
}

inline fn bilinear(a0: Lanes, a1: Lanes, b0: Lanes, b1: Lanes, wx: Lanes, wy: Lanes) Lanes {
    @setFloatMode(.optimized);
    const a = a0 + (a1 - a0) * wx;
    const b = b0 + (b1 - b0) * wx;
    return a + (b - a) * wy;
}

/// GPUs filter with 8-bit weights, which visibly moves hard edges in dark areas.
inline fn filterWeight(fraction: Lanes) Lanes {
    return floor(fraction * splat(256) + splat(0.5)) * splat(1.0 / 256.0);
}

/// Scale 0...1 to an integer range, rounding to nearest.
inline fn toBytes(value: Lanes, comptime scale: f32) LaneBytes {
    @setRuntimeSafety(checked);
    const clamped = @min(@max(value, splat(0)), splat(1));
    return @intFromFloat(clamped * splat(scale) + splat(0.5));
}

/// The taller one warps its outer rows entirely past the edge.
pub const test_sizes = [_][2]u32{ .{ 333, 218 }, .{ 150, 1500 } };

pub const test_background: [3]u8 = .{ 11, 15, 18 };
pub const test_selection: [3]u8 = .{ 38, 58, 74 };

/// Blank background, text-like noise on it, filled highlights with and without
/// text, a selection and a translucent area.
pub fn testScene(alloc: Allocator, width: u32, height: u32) Allocator.Error![]Pixel {
    comptime std.debug.assert(builtin.is_test or @import("root") == @import("../../appkit_test.zig"));
    const pixels = try alloc.alloc(Pixel, @as(usize, width) * height);
    var prng: std.Random.DefaultPrng = .init(0x435254);
    const random = prng.random();
    const Area = struct { x: [2]u32, y: [2]u32, color: [4]u8, ink: ?[4]u8 };
    const w = width;
    const h = height;
    const areas = [_]Area{
        .{ .x = .{ 0, w }, .y = .{ 0, h }, .color = test_background ++ .{255}, .ink = null },
        .{ .x = .{ 0, w }, .y = .{ 4, 24 }, .color = test_background ++ .{255}, .ink = .{ 208, 216, 220, 255 } },
        .{ .x = .{ w / 3, w }, .y = .{ 30, 62 }, .color = .{ 180, 142, 60, 255 }, .ink = null },
        .{ .x = .{ 0, w / 2 }, .y = .{ 66, 90 }, .color = .{ 70, 110, 160, 255 }, .ink = .{ 0, 0, 0, 255 } },
        .{ .x = .{ w / 2, w }, .y = .{ 84, 110 }, .color = test_selection ++ .{255}, .ink = .{ 255, 255, 255, 255 } },
        .{ .x = .{ 10, 70 }, .y = .{ 120, 150 }, .color = .{ 24, 24, 24, 255 }, .ink = null },
        .{ .x = .{ 90, w - 20 }, .y = .{ 120, 150 }, .color = .{ 60, 20, 10, 128 }, .ink = null },
        .{ .x = .{ 0, w }, .y = .{ h - 20, h }, .color = .{ 230, 230, 230, 255 }, .ink = .{ 200, 0, 40, 255 } },
    };
    for (areas) |area| {
        for (area.y[0]..area.y[1]) |y| {
            var ink = false;
            for (area.x[0]..area.x[1]) |x| {
                if (random.uintLessThan(u8, 4) == 0) ink = !ink;
                pixels[y * width + x] = @bitCast(if (ink) area.ink orelse area.color else area.color);
            }
        }
    }
    return pixels;
}

test "a partial update equals a full one" {
    const testing = std.testing;
    const alloc = testing.allocator;
    for (test_sizes, [_]bool{ false, true }) |size, linear| {
        const width, const height = size;
        const scene = try testScene(alloc, width, height);
        defer alloc.free(scene);

        const params: Params = .{
            .linear = linear,
            .background = test_background,
            .selection = test_selection,
        };
        var partial: Crt = .init(alloc);
        defer partial.deinit();
        try testing.expectEqual(Damage.full, try partial.update(scene, width, height, .full, params, 0));

        // Tick, then change text near the top edge, the middle and the bottom.
        for ([_]?u32{ null, 0, height / 2, height - 6 }, 1..) |edit, step| {
            const time_s = @as(f64, @floatFromInt(step)) * 0.7;
            const rect: Rect = .{ .x = 0, .y = edit orelse 0, .width = width, .height = 6 };
            if (edit) |top| {
                for (scene[@as(usize, top) * width ..][0 .. width * 6], 0..) |*pixel, i| {
                    if (i % 5 == 0) pixel.* = @bitCast([4]u8{ 90, 200, 120, 255 });
                }
            }
            const before = try alloc.dupe(Pixel, partial.pixels);
            defer alloc.free(before);
            const damage = try partial.update(
                scene,
                width,
                height,
                .{ .rects = if (edit == null) &.{} else &.{rect} },
                params,
                time_s,
            );

            var whole: Crt = .init(alloc);
            defer whole.deinit();
            _ = try whole.update(scene, width, height, .full, params, time_s);
            try testing.expectEqualSlices(Pixel, whole.pixels, partial.pixels);
            try testing.expectEqualSlices(Span, whole.pulses, partial.pulses);

            for (before, partial.pixels, 0..) |old, new, i| {
                if (old == new) continue;
                try testing.expect(damage.intersects(@intCast(i % width), @intCast(i / width), 1, 1));
            }
        }
    }
}

test "floor rounds down on both sides of zero" {
    const values: Lanes = .{ -2.5, -2, -0.25, 0, 0.75, 1, 3455.999, 8000.5 };
    try std.testing.expectEqual(@floor(values), floorWithoutInstruction(values));
}

test "a frame without highlights does not animate" {
    const testing = std.testing;
    var pixels: [64 * 48]Pixel = @splat(@bitCast(test_background ++ [1]u8{255}));
    pixels[64 * 20 + 30] = 0xffffffff;
    var effect: Crt = .init(testing.allocator);
    defer effect.deinit();
    const params: Params = .{ .linear = false, .background = test_background, .selection = test_selection };
    _ = try effect.update(&pixels, 64, 48, .full, params, 0);
    try testing.expect(!effect.animates());
    const idle = try effect.update(&pixels, 64, 48, .{ .rects = &.{} }, params, 1);
    try testing.expect(idle.isEmpty());

    @memset(pixels[64 * 10 ..][0 .. 64 * 20], 0xff3060c0);
    const damage: Rect = .{ .x = 0, .y = 10, .width = 64, .height = 20 };
    _ = try effect.update(&pixels, 64, 48, .{ .rects = &.{damage} }, params, 1);
    try testing.expect(effect.animates());
}
