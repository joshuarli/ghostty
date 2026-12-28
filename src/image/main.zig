//! Decoding and converting the images that programs and the configuration give
//! us. The input is untrusted.
pub const pixels = @import("pixels.zig");
pub const png = @import("png.zig");
pub const zlib = @import("zlib.zig");

test {
    _ = pixels;
    _ = png;
    _ = zlib;
}
