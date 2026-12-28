const appkit = @import("apprt/macos.zig");
pub const std_options = @import("main_engine.zig").std_options;

pub fn main() !void {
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
    for (0..2) |_| try appkit.run(&.{ "/bin/sh", "-c", probe }, true);
}

extern "c" fn alarm(seconds: c_uint) c_uint;
