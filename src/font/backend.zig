const std = @import("std");

pub const Backend = enum {
    /// Our own code, which draws only the embedded font.
    embedded,

    /// CoreText for font rendering and shaping (macOS).
    coretext,

    /// Returns the default backend for a build environment. This is
    /// meant to be called at comptime by the build.zig script. To get the
    /// backend look at build_options.
    pub fn default(target: std.Target) Backend {
        return if (target.os.tag.isDarwin()) .coretext else .embedded;
    }
};
