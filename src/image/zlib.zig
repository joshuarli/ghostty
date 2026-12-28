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
    if (stream.container_metadata.zlib.adler != std.hash.Adler32.hash(output.items)) return error.InvalidData;
    return output.toOwnedSlice(alloc);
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
