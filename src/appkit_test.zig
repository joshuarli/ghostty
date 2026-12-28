const appkit = @import("apprt/macos.zig");
const global = @import("global.zig");
pub const std_options = @import("main_engine.zig").std_options;

pub fn main(init: @import("std").process.Init.Minimal) !void {
    _ = alarm(45);
    const probe =
        \\set -eu
        \\IFS= read -r line
        \\[ "$line" = aλpasted ]
        \\stty raw -echo
        \\printf '\033_Ga=t,t=d,f=24,i=1,s=1,v=2;////////\033\\\033[5n'
        \\[ "$(dd bs=1 count=4 2>/dev/null)" = "$(printf '\033_Gi')" ]
        \\[ "$(dd bs=1 count=11 2>/dev/null)" = "$(printf '=1;OK\033\\\033[0n')" ]
        \\printf '\033[2J\033[HAppKit-PTY-OK\r\n'
    ;
    const command: []const [*:0]const u8 = &.{ "/bin/sh", "-c", probe };
    try appkit.run(command, .{}, true);
    const shader = @import("apprt/appkit_shader.zig");
    const source = try shader.load(init.args.vector[1]);
    defer shader.free(source);
    try appkit.run(command, .{ .metal = source, .animation = .false }, true);
    try global.init(.{ .tool = init });
    defer global.deinit();
    try @import("renderer/metal/crt_test.zig").compareMetal(source);
}

extern "c" fn alarm(seconds: c_uint) c_uint;
