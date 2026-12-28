const appkit = @import("apprt/macos.zig");
pub const std_options = @import("main_engine.zig").std_options;

pub fn main() !void {
    _ = alarm(45);
    for (0..2) |_| try appkit.run(&.{
        "/bin/sh", "-c", "IFS= read -r line && [ \"$line\" = aλpasted ] && printf '\\033[2J\\033[HAppKit-PTY-OK\\r\\n'",
    }, true);
}

extern "c" fn alarm(seconds: c_uint) c_uint;
