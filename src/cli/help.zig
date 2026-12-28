const std = @import("std");
const Allocator = std.mem.Allocator;
const args = @import("args.zig");
const Action = @import("ghostty.zig").Action;
const global = @import("../global.zig");

// Note that this options struct doesn't implement the `help` decl like other
// actions. That is because the help command is special and wants to handle its
// own logic around help detection.
pub const Options = struct {
    /// This must be registered so that it isn't an error to pass `--help`
    help: bool = false,

    pub fn deinit(self: Options) void {
        _ = self;
    }
};

/// The `help` command shows general help about Ghostty. Recognized as either
/// `-h`, `--help`, or like other actions `+help`.
///
/// You can also specify `--help` or `-h` along with any action such as
/// `+show-config` to see help for a specific action.
pub fn run(alloc: Allocator) !u8 {
    var opts: Options = .{};
    defer opts.deinit();

    {
        var iter = try args.argsIterator(alloc, global.args());
        defer iter.deinit();
        try args.parse(Options, alloc, &opts, &iter);
    }

    var buffer: [2048]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(global.io(), &buffer);
    const stdout = &stdout_writer.interface;
    const compiled = @import("../config.zig").Config.compiled_wayland;
    try stdout.writeAll(if (compiled)
        \\Usage: ghostty [-e COMMAND [ARG...]]
        \\       ghostty +ACTION
        \\
        \\This build uses a compiled profile. Inspect it with ghostty +show-config.
        \\Run a command with ghostty -e top. Arguments after -e belong to the child.
        \\
        \\Available actions:
        \\
        \\
    else
        \\Usage: ghostty [+action] [options]
        \\
        \\Run the Ghostty terminal emulator or a specific helper action.
        \\
        \\If no `+action` is specified, run the Ghostty terminal emulator.
        \\All configuration keys are available as command line options.
        \\To specify a configuration key, use the `--<key>=<value>` syntax
        \\where key and value are the same format you'd put into a configuration
        \\file. For example, `--font-size=12` or `--title="My Terminal"`.
        \\
        \\To see a list of all available configuration options, please see
        \\the `src/config/Config.zig` file. A future update will allow seeing
        \\the list of configuration options from the command line.
        \\
        \\A special command line argument `-e <command>` can be used to run
        \\the specific command inside the terminal emulator. For example,
        \\`ghostty -e top` will run the `top` command inside the terminal.
        \\
        \\On macOS, launching the terminal emulator from the CLI is not
        \\supported and only actions are supported. Use `open -na Ghostty.app`
        \\instead, or `open -na ghostty.app --args --foo=bar --baz=quz` to pass
        \\arguments.
        \\
        \\Available actions:
        \\
        \\
    );

    inline for (@typeInfo(Action).@"enum".field_names) |field| {
        if (comptime compiled and std.mem.eql(u8, field, "validate-config")) continue;
        try stdout.print("  +{s}\n", .{field});
    }

    try stdout.writeAll(footer);
    try stdout.flush();

    return 0;
}

pub const maintainer = "Maintained by Joshua Li: https://github.com/joshuarli/ghostty\n";

const footer =
    \\
    \\Specify `+<action> --help` to see the help for a specific action,
    \\where `<action>` is one of actions listed above.
    \\
    \\
++ maintainer;

test "help footer names the maintained repository" {
    try std.testing.expect(std.mem.indexOf(
        u8,
        footer,
        "\nMaintained by Joshua Li: https://github.com/joshuarli/ghostty\n",
    ) != null);
}
