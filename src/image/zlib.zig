const std = @import("std");
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;

pub const Error = Allocator.Error || error{
    InvalidData,

    /// The output is larger than the limit.
    TooLarge,
};

/// Decode a complete RFC 1950 zlib stream, with nothing after it. `size_hint`
/// is the expected output size when known; the output may grow up to `limit`
/// bytes.
pub fn decode(
    alloc: Allocator,
    data: []const u8,
    limit: usize,
    size_hint: ?usize,
) Error![]u8 {
    // The standard library checks neither these header bits nor the checksum.
    if (data.len < 2) return error.InvalidData;
    if (std.mem.readInt(u16, data[0..2], .big) % 31 != 0) return error.InvalidData;
    const has_dictionary = data[1] & 0x20 != 0;
    if (has_dictionary) return error.InvalidData;

    // Reaching the limit is an error for the reader, exceeding it is for us.
    const reader_limit = std.math.add(usize, limit, 1) catch return error.TooLarge;

    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(alloc);
    const expected = size_hint orelse data.len *| 2;
    try output.ensureTotalCapacityPrecise(alloc, @min(expected +| 1, reader_limit));

    var input: std.Io.Reader = .fixed(data);
    var stream: flate.Decompress = .init(&input, .zlib, &.{});
    stream.reader.appendRemaining(alloc, &output, .limited(reader_limit)) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.StreamTooLong => error.TooLarge,
        error.ReadFailed => error.InvalidData,
    };
    if (input.bufferedLen() != 0) return error.InvalidData;
    if (stream.container_metadata.zlib.adler != checksum(output.items)) return error.InvalidData;
    return output.toOwnedSlice(alloc);
}

fn checksum(bytes: []const u8) u32 {
    const Vector = @Vector(16, u32);
    const weights: Vector = .{ 16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1 };
    var a: u32 = 1;
    var b: u32 = 0;
    var rest = bytes;
    while (rest.len >= 16) {
        // At 5552 bytes, even an all-255 block fits in 32-bit sums.
        const len = @as(u32, @min(rest.len, 5552)) & ~@as(u32, 15);
        var sum: Vector = @splat(0);
        var prior: Vector = @splat(0);
        var i: usize = 0;
        while (i < len) : (i += 16) {
            const row: @Vector(16, u8) = rest[i..][0..16].*;
            prior += sum;
            sum += row;
        }
        // Each previous row contributes to all 16 prefixes of the next row.
        b = (b + a * len + 16 * @reduce(.Add, prior) + @reduce(.Add, sum * weights)) % 65521;
        a = (a + @reduce(.Add, sum)) % 65521;
        rest = rest[len..];
    }
    return std.hash.Adler32.permute((b << 16) | a, rest);
}

test "zlib checksum matches Adler32 across vector tails and reduction boundaries" {
    var bytes: [2 * 5552 + 32]u8 = @splat(255);
    var random: std.Random.DefaultPrng = .init(0xddab);
    for (0..2) |_| {
        for ([_]usize{ 0, 5552 - 16, 5552 * 2 - 16 }) |start| {
            for (start..start + 33) |len| {
                const slice = bytes[1..][0..len];
                try std.testing.expectEqual(std.hash.Adler32.hash(slice), checksum(slice));
            }
        }
        random.random().bytes(&bytes);
    }
}

const hello = [_]u8{
    0x78, 0x9c, 0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57, 0x28, 0x2f,
    0x4d, 0x4b, 0x2b, 0x06, 0x00, 0x1a, 0x02, 0x04, 0x60,
};

test "zlib decode grows output" {
    const output = try decode(std.testing.allocator, &hello, 64, 1);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualStrings("hello wuffs", output);
}

test "zlib decode enforces output limit" {
    try std.testing.expectError(error.TooLarge, decode(std.testing.allocator, &hello, 10, null));
    try std.testing.expectError(error.TooLarge, decode(std.testing.allocator, &hello, 0, null));

    const output = try decode(std.testing.allocator, &hello, 11, 11);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualStrings("hello wuffs", output);
}

test "zlib decode rejects damaged input" {
    const testing = std.testing;
    for (0..hello.len) |len| {
        try testing.expectError(error.InvalidData, decode(testing.allocator, hello[0..len], 64, null));
    }
    try testing.expectError(error.InvalidData, decode(testing.allocator, &hello ++ "x", 64, null));

    // The checks of the header, a dictionary, and the checksum.
    for ([_]struct { usize, u8 }{ .{ 1, 0x9d }, .{ 1, 0xbb }, .{ hello.len - 1, 0x61 } }) |change| {
        const index, const byte = change;
        var damaged = hello;
        damaged[index] = byte;
        try testing.expectError(error.InvalidData, decode(testing.allocator, &damaged, 64, null));
    }
}

test "zlib decode back-references past the window" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var compressed: std.Io.Writer.Allocating = try .initCapacity(alloc, 1000);
    defer compressed.deinit();
    const buffer = try alloc.alloc(u8, flate.max_window_len);
    defer alloc.free(buffer);
    var compress: flate.Compress = try .init(&compressed.writer, buffer, .zlib, .best);
    for (0..10_000) |_| try compress.writer.writeAll("ghostty ");
    try compress.finish();
    try testing.expect(compressed.written().len < 1000);

    const output = try decode(alloc, compressed.written(), 1024 * 1024, null);
    defer alloc.free(output);
    try testing.expectEqual(80_000, output.len);
    var it = std.mem.window(u8, output, 8, 8);
    while (it.next()) |chunk| try testing.expectEqualStrings("ghostty ", chunk);
}
