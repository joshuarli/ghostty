//! A decoder for every kind of still PNG image. Of an animated one it decodes
//! the default image.
//!
//! https://www.w3.org/TR/png-3/
const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const zlib = @import("zlib.zig");

pub const Error = zlib.Error;

/// The maximum decoded size, based on the 4G limit of Ghostty's
/// `image-storage-limit` config.
const max_size = 4 * 1024 * 1024 * 1024;

pub const Image = struct {
    width: u32,
    height: u32,

    /// RGBA with straight alpha.
    data: []u8,
};

const Color = enum(u8) {
    gray = 0,
    rgb = 2,
    palette = 3,
    gray_alpha = 4,
    rgba = 6,
    _,

    fn channels(self: Color) usize {
        return switch (self) {
            .gray, .palette => 1,
            .gray_alpha => 2,
            .rgb => 3,
            .rgba => 4,
            _ => unreachable,
        };
    }
};

const Header = struct {
    width: u32,
    height: u32,
    depth: u8,
    color: Color,
    interlaced: bool,

    fn parse(data: *const [13]u8) error{InvalidData}!Header {
        const header: Header = .{
            .width = std.mem.readInt(u32, data[0..4], .big),
            .height = std.mem.readInt(u32, data[4..8], .big),
            .depth = data[8],
            .color = @fromBackingInt(data[9]),
            .interlaced = switch (data[12]) {
                0 => false,
                1 => true,
                else => return error.InvalidData,
            },
        };
        const max_dimension = std.math.maxInt(i32);
        if (header.width == 0 or header.width > max_dimension) return error.InvalidData;
        if (header.height == 0 or header.height > max_dimension) return error.InvalidData;
        const valid_depth = switch (header.color) {
            .gray => switch (header.depth) {
                1, 2, 4, 8, 16 => true,
                else => false,
            },
            .palette => switch (header.depth) {
                1, 2, 4, 8 => true,
                else => false,
            },
            .rgb, .gray_alpha, .rgba => header.depth == 8 or header.depth == 16,
            _ => false,
        };
        if (!valid_depth) return error.InvalidData;
        const compression = data[10];
        const filter = data[11];
        if (compression != 0 or filter != 0) return error.InvalidData;
        return header;
    }

    fn bitsPerPixel(self: Header) usize {
        return self.color.channels() * self.depth;
    }

    /// The length of a row of the given number of pixels, without its filter.
    fn rowLen(self: Header, width: u32) u64 {
        return (@as(u64, width) * self.bitsPerPixel() + 7) / 8;
    }

    fn passes(self: Header) []const Pass {
        return if (self.interlaced) &Pass.adam7 else &.{.{ .x = 0, .y = 0, .dx = 1, .dy = 1 }};
    }
};

/// Every `dx`th pixel of every `dy`th row, beginning at `x`, `y`.
const Pass = struct {
    x: u32,
    y: u32,
    dx: u32,
    dy: u32,

    const adam7 = [7]Pass{
        .{ .x = 0, .y = 0, .dx = 8, .dy = 8 },
        .{ .x = 4, .y = 0, .dx = 8, .dy = 8 },
        .{ .x = 0, .y = 4, .dx = 4, .dy = 8 },
        .{ .x = 2, .y = 0, .dx = 4, .dy = 4 },
        .{ .x = 0, .y = 2, .dx = 2, .dy = 4 },
        .{ .x = 1, .y = 0, .dx = 2, .dy = 2 },
        .{ .x = 0, .y = 1, .dx = 1, .dy = 2 },
    };

    /// The number of columns or rows a pass has.
    fn count(size: u32, start: u32, step: u32) u32 {
        return if (size <= start) 0 else (size - start - 1) / step + 1;
    }
};

/// What the chunks before the image data say about its colors.
const Colors = struct {
    /// Colors that the image refers to but the palette lacks are opaque black.
    palette: [256][4]u8 = @splat(.{ 0, 0, 0, 255 }),
    palette_len: usize = 0,

    /// The one transparent color of an image without alpha or palette.
    transparent: ?[3]u16 = null,
};

pub fn decode(alloc: Allocator, data: []const u8) Error!Image {
    var chunks: Chunks = try .init(data);
    const first = try chunks.next();
    if (first.type != .IHDR or first.data.len != 13) return error.InvalidData;
    const header: Header = try .parse(first.data[0..13]);

    const size = @as(u64, header.width) * header.height *| 4;
    if (size > max_size) return error.TooLarge;
    const len = std.math.cast(usize, size) orelse return error.TooLarge;

    const filtered = filtered: {
        var colors: Colors = .{};
        var chunk = try chunks.next();
        while (chunk.type != .IDAT) : (chunk = try chunks.next()) try readColors(&colors, header, chunk);
        if (header.color == .palette and colors.palette_len == 0) return error.InvalidData;

        const compressed = try chunks.joinImageData(alloc, chunk.data);
        defer if (compressed.owned) alloc.free(compressed.data);
        break :filtered .{ .data = try inflate(alloc, header, compressed.data), .colors = colors };
    };
    defer alloc.free(filtered.data);

    const rgba = try alloc.alloc(u8, len);
    errdefer alloc.free(rgba);
    try unpack(header, &filtered.colors, filtered.data, @ptrCast(rgba));
    return .{ .width = header.width, .height = header.height, .data = rgba };
}

/// Inflate the image data, which has a byte before each row for its filter.
fn inflate(alloc: Allocator, header: Header, compressed: []const u8) Error![]u8 {
    var total: u64 = 0;
    for (header.passes()) |pass| {
        const width = Pass.count(header.width, pass.x, pass.dx);
        const height = Pass.count(header.height, pass.y, pass.dy);
        if (width > 0) total += (1 + header.rowLen(width)) * height;
    }
    const len = std.math.cast(usize, total) orelse return error.TooLarge;

    const filtered = zlib.decode(alloc, compressed, len, len) catch |err| return switch (err) {
        // More rows than the header says.
        error.TooLarge => error.InvalidData,
        else => |e| e,
    };
    errdefer alloc.free(filtered);
    if (filtered.len != len) return error.InvalidData;
    return filtered;
}

fn unpack(header: Header, colors: *const Colors, filtered: []u8, rgba: [][4]u8) error{InvalidData}!void {
    const filter_distance = @max(1, header.bitsPerPixel() / 8);
    var rest = filtered;
    for (header.passes()) |pass| {
        const width = Pass.count(header.width, pass.x, pass.dx);
        const height = Pass.count(header.height, pass.y, pass.dy);
        if (width == 0) continue;

        const row_len: usize = @intCast(header.rowLen(width));
        var previous: ?[]const u8 = null;
        for (0..height) |y| {
            const row = rest[1..][0..row_len];
            switch (filter_distance) {
                inline 1, 2, 3, 4, 6, 8 => |distance| try unfilter(distance, rest[0], row, previous),
                else => unreachable,
            }
            const start = (pass.y + y * pass.dy) * header.width + pass.x;
            unpackRow(header, colors, row, width, rgba[start..], pass.dx);
            previous = row;
            rest = rest[1 + row_len ..];
        }
    }
    assert(rest.len == 0);
}

/// Undo the filter of a row. Pixels are `distance` bytes apart.
fn unfilter(comptime distance: usize, filter: u8, row: []u8, previous: ?[]const u8) error{InvalidData}!void {
    switch (filter) {
        0 => {},
        1 => for (row[distance..], row[0 .. row.len - distance]) |*byte, left| {
            byte.* +%= left;
        },
        2 => if (previous) |up| for (row, up) |*byte, above| {
            byte.* +%= above;
        },
        3 => {
            var left: [distance]u8 = @splat(0);
            var i: usize = 0;
            while (i < row.len) : (i += distance) {
                inline for (&left, 0..) |*l, channel| {
                    const above: u16 = if (previous) |up| up[i + channel] else 0;
                    l.* = row[i + channel] +% @as(u8, @intCast((l.* + above) / 2));
                    row[i + channel] = l.*;
                }
            }
        },
        4 => {
            // Without a row above, the predictor is always the byte to the left.
            const up = previous orelse return unfilter(distance, 1, row, null);
            var left: [distance]u8 = @splat(0);
            var above_left: [distance]u8 = @splat(0);
            var i: usize = 0;
            while (i < row.len) : (i += distance) {
                inline for (&left, &above_left, 0..) |*l, *al, channel| {
                    const above = up[i + channel];
                    l.* = row[i + channel] +% paeth(l.*, above, al.*);
                    al.* = above;
                    row[i + channel] = l.*;
                }
            }
        },
        else => return error.InvalidData,
    }
}

fn paeth(left: u8, above: u8, above_left: u8) u8 {
    const lo = @min(left, above);
    const hi = @max(left, above);
    // The corner wins only inside the middle third. At either
    // boundary the PNG tie rule favors the horizontal or vertical neighbor.
    const cutoff = 3 * @as(i16, above_left) - @as(i16, left) - above;
    return if (cutoff <= lo) hi else if (cutoff >= hi) lo else above_left;
}

test "Paeth agrees with the PNG reference algorithm for every triple" {
    for (0..256) |a| {
        const left: i32 = @intCast(a);
        for (0..256) |b| {
            const above: i32 = @intCast(b);
            for (0..256) |c| {
                const corner: i32 = @intCast(c);
                const p = left + above - corner;
                const pa = @abs(p - left);
                const pb = @abs(p - above);
                const pc = @abs(p - corner);
                const expected = if (pa <= pb and pa <= pc) a else if (pb <= pc) b else c;
                const actual = paeth(@intCast(a), @intCast(b), @intCast(c));
                if (actual != expected) return error.WrongPredictor;
            }
        }
    }
}

/// Write each pixel of a row `step` pixels after the one before.
fn unpackRow(
    header: Header,
    colors: *const Colors,
    row: []const u8,
    width: usize,
    rgba: [][4]u8,
    step: usize,
) void {
    switch (header.color) {
        .gray => if (header.depth < 8) {
            const max = (@as(u8, 1) << @intCast(header.depth)) - 1;
            for (0..width) |x| {
                const value = packedSample(row, x, header.depth);
                const gray = value * (255 / max);
                const transparent = if (colors.transparent) |color| color[0] == value else false;
                rgba[x * step] = if (transparent) @splat(0) else .{ gray, gray, gray, 255 };
            }
        } else unpackSamples(header, colors, .gray, row, width, rgba, step),

        .palette => for (0..width) |x| {
            const index = if (header.depth < 8) packedSample(row, x, header.depth) else row[x];
            rgba[x * step] = colors.palette[index];
        },

        inline .rgb, .gray_alpha, .rgba => |color| unpackSamples(header, colors, color, row, width, rgba, step),

        _ => unreachable,
    }
}

/// Samples of 16 bits lose their low byte.
fn unpackSamples(
    header: Header,
    colors: *const Colors,
    comptime color: Color,
    row: []const u8,
    width: usize,
    rgba: [][4]u8,
    step: usize,
) void {
    const channels = comptime color.channels();
    if (color == .rgba and header.depth == 8 and step == 1) {
        @memcpy(std.mem.sliceAsBytes(rgba[0..width]), row);
        return;
    }
    switch (header.depth) {
        inline 8, 16 => |depth| {
            const stride = depth / 8;
            const pixels: []const [channels * stride]u8 = @ptrCast(row);
            for (pixels[0..width], 0..) |s, x| rgba[x * step] = switch (color) {
                .gray => .{ s[0], s[0], s[0], 255 },
                .gray_alpha => .{ s[0], s[0], s[0], s[stride] },
                .rgb => .{ s[0], s[stride], s[2 * stride], 255 },
                .rgba => .{ s[0], s[stride], s[2 * stride], s[3 * stride] },
                else => comptime unreachable,
            };

            if (color != .gray and color != .rgb) return;
            const transparent = colors.transparent orelse return;
            for (pixels[0..width], 0..) |s, x| {
                for (transparent[0..channels], 0..) |value, channel| {
                    const sample = std.mem.readInt(@Int(.unsigned, depth), s[channel * stride ..][0..stride], .big);
                    if (sample != value) break;
                } else rgba[x * step] = @splat(0);
            }
        },
        else => unreachable,
    }
}

test "PNG RGBA rows preserve straight alpha and skip other Adam7 pixels" {
    const bytes = [_]u8{ 1, 2, 3, 0, 4, 5, 6, 128 };
    const first: [4]u8 = bytes[0..4].*;
    const second: [4]u8 = bytes[4..8].*;
    const untouched: [4]u8 = @splat(255);
    var output: [3][4]u8 = @splat(untouched);
    var header: Header = .{ .width = 2, .height = 1, .depth = 8, .color = .rgba, .interlaced = false };
    unpackRow(header, &.{}, &bytes, 2, &output, 1);
    try std.testing.expectEqual([3][4]u8{ first, second, untouched }, output);

    header.width = 3;
    header.interlaced = true;
    output = @splat(untouched);
    unpackRow(header, &.{}, &bytes, 2, &output, 2);
    try std.testing.expectEqual([3][4]u8{ first, untouched, second }, output);
}

/// Samples of fewer than 8 bits begin at the high bits of a byte.
fn packedSample(row: []const u8, x: usize, depth: u8) u8 {
    const per_byte = 8 / depth;
    const shift: u3 = @intCast(8 - depth - (x % per_byte) * depth);
    const mask = (@as(u8, 1) << @intCast(depth)) - 1;
    return row[x / per_byte] >> shift & mask;
}

fn readColors(colors: *Colors, header: Header, chunk: Chunk) error{InvalidData}!void {
    const data = chunk.data;
    switch (chunk.type) {
        .PLTE => {
            if (data.len == 0 or data.len % 3 != 0 or data.len > 256 * 3) return error.InvalidData;
            if (colors.palette_len != 0) return error.InvalidData;
            switch (header.color) {
                .palette => if (data.len / 3 > @as(usize, 1) << @intCast(header.depth)) return error.InvalidData,

                // A suggestion for displays that can't show every color.
                .rgb, .rgba => {},
                else => return error.InvalidData,
            }
            const entries: []const [3]u8 = @ptrCast(data);
            for (colors.palette[0..entries.len], entries) |*color, entry| color[0..3].* = entry;
            colors.palette_len = entries.len;
        },

        .tRNS => switch (header.color) {
            .palette => {
                if (data.len > colors.palette_len) return error.InvalidData;
                for (colors.palette[0..data.len], data) |*color, alpha| color[3] = alpha;
            },
            .gray, .rgb => {
                const channels = header.color.channels();
                if (data.len != channels * 2) return error.InvalidData;
                var transparent: [3]u16 = undefined;
                for (transparent[0..channels], 0..) |*value, channel| {
                    value.* = std.mem.readInt(u16, data[channel * 2 ..][0..2], .big);
                }
                colors.transparent = transparent;
            },
            else => return error.InvalidData,
        },

        else => if (chunk.isCritical()) return error.InvalidData,
    }
}

const Chunk = struct {
    type: Type,
    data: []const u8,

    const Type = enum(u32) {
        IHDR = std.mem.readInt(u32, "IHDR", .big),
        PLTE = std.mem.readInt(u32, "PLTE", .big),
        tRNS = std.mem.readInt(u32, "tRNS", .big),
        IDAT = std.mem.readInt(u32, "IDAT", .big),
        _,
    };

    /// Whether the image can't be shown without understanding the chunk: the
    /// first letter of its name is upper case.
    fn isCritical(self: Chunk) bool {
        const lower_case_bit = 0x20 << 24;
        return @backingInt(self.type) & lower_case_bit == 0;
    }
};

const Chunks = struct {
    rest: []const u8,

    fn init(data: []const u8) error{InvalidData}!Chunks {
        const signature = "\x89PNG\r\n\x1a\n";
        return .{ .rest = std.mem.cutPrefix(u8, data, signature) orelse return error.InvalidData };
    }

    fn next(self: *Chunks) error{InvalidData}!Chunk {
        // The length, the type, the data and a checksum of the last two.
        if (self.rest.len < 12) return error.InvalidData;
        const len = std.mem.readInt(u32, self.rest[0..4], .big);
        if (len > self.rest.len - 12) return error.InvalidData;
        const checked = self.rest[4..][0 .. 4 + len];
        const checksum = std.mem.readInt(u32, self.rest[8 + len ..][0..4], .big);
        self.rest = self.rest[12 + len ..];

        const chunk: Chunk = .{
            .type = @fromBackingInt(std.mem.readInt(u32, checked[0..4], .big)),
            .data = checked[4..],
        };
        switch (chunk.type) {
            // We don't use the data.
            _ => {},
            else => if (std.hash.Crc32.hash(checked) != checksum) return error.InvalidData,
        }
        return chunk;
    }

    /// The data of consecutive IDAT chunks, of which the first was read. What
    /// comes after them doesn't matter.
    fn joinImageData(self: *Chunks, alloc: Allocator, first: []const u8) Error!struct { data: []const u8, owned: bool } {
        var joined: std.ArrayList(u8) = .empty;
        defer joined.deinit(alloc);
        while (self.rest.len >= 8 and std.mem.eql(u8, self.rest[4..8], "IDAT")) {
            const chunk = try self.next();
            if (joined.items.len == 0) {
                try joined.ensureTotalCapacityPrecise(alloc, first.len + chunk.data.len + self.rest.len);
                joined.appendSliceAssumeCapacity(first);
            }
            joined.appendSliceAssumeCapacity(chunk.data);
        }
        if (joined.items.len == 0) return .{ .data = first, .owned = false };
        return .{ .data = try joined.toOwnedSlice(alloc), .owned = true };
    }
};
