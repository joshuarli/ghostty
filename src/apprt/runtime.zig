const std = @import("std");

/// Runtime is the runtime to use for Ghostty. All runtimes do not provide
/// equivalent feature sets.
pub const Runtime = enum {
    /// Will not produce an executable at all when `zig build` is called.
    /// This is only useful if you're only interested in the lib only (macOS).
    none,

    /// Laputa. Minimal native Wayland frontend reusing the Ghostty
    /// core (terminal, renderer, config). Single window, no GTK,
    /// no X11, no D-Bus.
    wayland,

    /// No window, input or audio backend. Built as a static library whose
    /// caller supplies them (see main_engine.zig).
    host,

    pub fn default(target: std.Target) Runtime {
        return switch (target.os.tag) {
            .linux => .wayland,
            // Otherwise, we do NONE so we don't create an exe and we create
            // libghostty. On macOS, Xcode is used to build the app that links
            // to libghostty.
            else => .none,
        };
    }
};

test {
    _ = Runtime;
}
