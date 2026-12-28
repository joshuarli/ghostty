const std = @import("std");
const appkit = @import("apprt/macos.zig");
pub const std_options = @import("main_engine.zig").std_options;

pub fn main(init: std.process.Init.Minimal) !void {
    const args = init.args.vector[1..];
    if (args.len > 0 and std.mem.eql(u8, std.mem.span(args[0]), "--version")) {
        std.debug.print("Ghostty {s}\n", .{@import("build_config.zig").version_string});
        return;
    }
    if (args.len > 0 and (!std.mem.eql(u8, std.mem.span(args[0]), "-e") or args.len == 1)) {
        std.debug.print("usage: ghostty [--version | -e COMMAND [ARG...]]\n", .{});
        if (!std.mem.eql(u8, std.mem.span(args[0]), "--help")) return error.InvalidArguments;
        return;
    }
    try appkit.run(if (args.len > 0) args[1..] else &.{}, false);
}
