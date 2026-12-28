const std = @import("std");
const appkit = @import("apprt/macos.zig");
const shader = @import("apprt/appkit_shader.zig");
const Animation = @import("config.zig").CustomShaderAnimation;
pub const std_options = @import("main_engine.zig").std_options;

const global = @import("global.zig");
const usage =
    \\usage: ghostty [--shader-animation false|true|always] [--shader FILE.glsl] [-e COMMAND [ARG...]]
    \\       ghostty --help | --version | +show-config | +show-terminfo
    \\       ghostty mute|+mute [toggle|on|off|status] [--pid=PID]
    \\
;

const Action = enum { @"--help", @"--version", @"+show-config", @"+show-terminfo", mute, @"+mute" };

fn invalidUsage() u8 {
    std.debug.print("{s}", .{usage});
    return 2;
}

fn window(args: []const [*:0]const u8) !u8 {
    var rest = args;
    var effect: appkit.Effect = .{};
    if (rest.len > 0 and std.mem.eql(u8, std.mem.span(rest[0]), "--shader-animation")) {
        if (rest.len < 2) return invalidUsage();
        effect.animation = std.meta.stringToEnum(Animation, std.mem.span(rest[1])) orelse return invalidUsage();
        rest = rest[2..];
    }
    var path: ?[*:0]const u8 = null;
    if (rest.len > 0 and std.mem.eql(u8, std.mem.span(rest[0]), "--shader")) {
        if (rest.len < 2) return invalidUsage();
        path = rest[1];
        rest = rest[2..];
    }
    if (rest.len > 0) {
        if (!std.mem.eql(u8, std.mem.span(rest[0]), "-e")) {
            std.debug.print("Unsupported option {s}. This build uses a compiled profile. Inspect it with +show-config.\n", .{rest[0]});
            return invalidUsage();
        }
        if (rest.len < 2) return invalidUsage();
        rest = rest[1..];
    }
    const source = if (path) |file| shader.load(file) catch return 1 else null;
    defer if (source) |text| shader.free(text);
    effect.metal = source;
    try appkit.run(rest, effect, false);
    return 0;
}

pub fn main(init: std.process.Init.Minimal) !u8 {
    const args = init.args.vector[1..];
    if (args.len == 0) return window(args);
    const action = std.meta.stringToEnum(Action, std.mem.span(args[0])) orelse return window(args);
    if (action != .mute and action != .@"+mute" and args.len != 1) return invalidUsage();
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
    }
    try writer.flush();
    return 0;
}
