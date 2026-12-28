const std = @import("std");

/// Count UTF-8 codepoints in `s`. Asserts that `s` is valid UTF-8:
/// malformed input is undefined behavior, so callers must validate
/// anything they did not encode themselves.
pub fn countUtf8(s: []const u8) usize {
    if (comptime std.debug.runtime_safety) {
        std.debug.assert(std.unicode.utf8ValidateSlice(s));
    }

    return std.unicode.utf8CountCodepoints(s) catch unreachable;
}

test "countUtf8 counts codepoints across vector boundaries" {
    const testing = std.testing;
    const euros: [200 * 3]u8 = comptime std.simd.repeat(200 * 3, "€".*);
    const emoji: [50 * 4]u8 = comptime std.simd.repeat(50 * 4, "😀".*);
    const cases = [_][]const u8{
        "",
        "hello world",
        "a€b日😀 é plain mix",
        &euros,
        &emoji,
    };
    for (cases, [_]usize{ 0, 11, 17, 200, 50 }) |s, expected| {
        try testing.expectEqual(expected, countUtf8(s));
    }
}
