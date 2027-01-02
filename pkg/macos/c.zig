//! SDK-independent declarations for Apple system interfaces.
//!
//! This file is not wired into the package until all used interfaces are
//! declared and checked; the existing translation remains in use meanwhile.

pub const CFIndex = isize;
pub const CFComparisonResult = CFIndex;
pub const CFNumberType = CFIndex;
pub const CFRange = extern struct {
    location: CFIndex,
    length: CFIndex,
};

pub const kCFNumberSInt8Type: CFNumberType = 1;
pub const kCFNumberSInt16Type: CFNumberType = 2;
pub const kCFNumberSInt32Type: CFNumberType = 3;
pub const kCFNumberSInt64Type: CFNumberType = 4;
pub const kCFNumberFloat32Type: CFNumberType = 5;
pub const kCFNumberFloat64Type: CFNumberType = 6;
pub const kCFNumberCharType: CFNumberType = 7;
pub const kCFNumberShortType: CFNumberType = 8;
pub const kCFNumberIntType: CFNumberType = 9;
pub const kCFNumberLongType: CFNumberType = 10;
pub const kCFNumberLongLongType: CFNumberType = 11;
pub const kCFNumberFloatType: CFNumberType = 12;
pub const kCFNumberDoubleType: CFNumberType = 13;
pub const kCFNumberCFIndexType: CFNumberType = 14;
pub const kCFNumberNSIntegerType: CFNumberType = 15;
pub const kCFNumberCGFloatType: CFNumberType = 16;

pub extern "c" fn CFNumberCreate(allocator: ?*const anyopaque, number_type: CFNumberType, value: *const anyopaque) ?*const anyopaque;
pub extern "c" fn CFNumberGetValue(number: *const anyopaque, number_type: CFNumberType, value: *anyopaque) u8;
pub extern "c" fn CFRelease(value: *const anyopaque) void;
pub extern "c" fn CFRetain(value: *const anyopaque) *const anyopaque;

pub const CGFloat = f64;
pub const CGPoint = extern struct { x: CGFloat, y: CGFloat };
pub const CGSize = extern struct { width: CGFloat, height: CGFloat };
pub const CGRect = extern struct { origin: CGPoint, size: CGSize };
pub const CGAffineTransform = extern struct {
    a: CGFloat,
    b: CGFloat,
    c: CGFloat,
    d: CGFloat,
    tx: CGFloat,
    ty: CGFloat,
};

pub extern "c" const CGAffineTransformIdentity: CGAffineTransform;
pub extern "c" fn CGRectGetWidth(rect: CGRect) CGFloat;
pub extern "c" fn CGRectGetHeight(rect: CGRect) CGFloat;
pub extern "c" fn CGRectIsNull(rect: CGRect) bool;

comptime {
    if (@sizeOf(usize) == 8) {
        if (@sizeOf(CFRange) != 16 or @offsetOf(CFRange, "length") != 8) @compileError("invalid CFRange layout");
        if (@sizeOf(CGPoint) != 16 or @sizeOf(CGSize) != 16) @compileError("invalid point or size layout");
        if (@sizeOf(CGRect) != 32 or @offsetOf(CGRect, "size") != 16) @compileError("invalid CGRect layout");
        if (@sizeOf(CGAffineTransform) != 48 or @offsetOf(CGAffineTransform, "tx") != 32) @compileError("invalid CGAffineTransform layout");
    }
    if (kCFNumberSInt8Type != 1 or kCFNumberCGFloatType != 16) @compileError("invalid CFNumberType values");
}
