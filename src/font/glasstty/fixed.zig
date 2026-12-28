//! Fixed-point arithmetic with FreeType's rounding, see ../glasstty.zig.

const std = @import("std");

/// Multiply by a 16.16 factor. A half is rounded away from zero.
pub fn mulFix(a: i32, b: i32) i32 {
    const ab = @as(i64, a) * b;
    return @intCast((ab + 0x8000 - @intFromBool(ab < 0)) >> 16);
}

/// Divide to a 16.16 quotient. A half is rounded away from zero.
pub fn divFix(a: i32, b: i32) i32 {
    return mulDiv(a, 0x10000, b);
}

/// a * b / c. A half is rounded away from zero.
pub fn mulDiv(a: i32, b: i32, c: i32) i32 {
    if (c == 0) return if ((a < 0) != (b < 0)) -std.math.maxInt(i32) else std.math.maxInt(i32);
    const product = @abs(@as(i64, a) * b);
    const quotient: i32 = @intCast((product + @abs(c) / 2) / @abs(c));
    return if (((a < 0) != (b < 0)) != (c < 0)) -quotient else quotient;
}

/// Round 26.6 to a whole pixel.
pub fn pixRound(v: i32) i32 {
    return (v + 32) & ~@as(i32, 63);
}
