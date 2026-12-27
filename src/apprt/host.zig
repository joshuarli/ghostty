//! Runtime for an application that owns the window, event loop and audio
//! itself and embeds the full terminal surface through `main_engine.zig`.
//! It opens nothing: frames, bells and lifecycle changes are left for the
//! host to collect.

const std = @import("std");
const internal_os = @import("../os/main.zig");

pub const App = @import("host/App.zig");
pub const Surface = @import("host/Surface.zig");

/// The host embeds what it needs. Searching the filesystem could find the
/// resources of an unrelated installed Ghostty.
pub fn resourcesDir(_: std.mem.Allocator) !internal_os.ResourcesDir {
    return .{};
}

test {
    std.testing.refAllDecls(@This());
}
