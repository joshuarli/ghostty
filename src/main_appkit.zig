const std = @import("std");
const appkit = @import("apprt/macos.zig");
pub const std_options = @import("main_engine.zig").std_options;

const global = @import("global.zig");
const usage =
    \\usage: ghostty [-e COMMAND [ARG...]]
    \\       ghostty --help | --version | +show-config | +show-terminfo
    \\       ghostty mute|+mute [toggle|on|off|status] [--pid=PID]
    \\
;

const Action = enum { @"--help", @"--version", @"-e", @"+show-config", @"+show-terminfo", mute, @"+mute" };

pub fn main(init: std.process.Init.Minimal) !u8 {
    const args = init.args.vector[1..];
    if (args.len == 0) {
        try appkit.run(&.{}, false);
        return 0;
    }
    const action = std.meta.stringToEnum(Action, std.mem.span(args[0])) orelse {
        std.debug.print("Unsupported option {s}. This build uses a compiled profile. Inspect it with +show-config.\n{s}", .{args[0], usage});
        return 2;
    };
    if (action == .@"-e" and args.len > 1) {
        try appkit.run(args[1..], false);
        return 0;
    }
    if (action == .@"-e" or (action != .mute and action != .@"+mute" and args.len != 1)) {
        std.debug.print("{s}", .{usage});
        return 2;
    }
    try global.init(.{ .main = init });
    defer global.deinit();
    var buffer: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(global.io(), &buffer);
    const writer = &output.interface;
    switch (action) {
        .@"--help" => try writer.writeAll(usage),
        .@"--version" => try writer.print("Ghostty {s}\n", .{@import("build_config.zig").version_string}),
        .@"+show-config" => try appkit.showConfig(global.alloc(), writer),
        .@"+show-terminfo" => return @import("cli/show_terminfo.zig").run(global.alloc()),
        .mute, .@"+mute" => return @import("cli/mute.zig").run(global.alloc()) catch |err| switch (err) {
            error.ActionHelpRequested => {
                try writer.writeAll(usage);
                try writer.flush();
                return 0;
            },
            else => return err,
        },
        .@"-e" => unreachable,
    }
    try writer.flush();
    return 0;
}
