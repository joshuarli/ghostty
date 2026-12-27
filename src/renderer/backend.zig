const std = @import("std");

/// Possible implementations, used for build options.
pub const Backend = enum {
    opengl,
    metal,
    software,

    pub fn default(target: std.Target) Backend {
        if (target.os.tag.isDarwin()) return .metal;
        return .opengl;
    }
};
