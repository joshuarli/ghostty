const std = @import("std");
pub const c = @import("../main.zig").c;

// Zig's Mach-O linker can put __dso_handle in __DATA instead of at the
// image header (https://github.com/ziglang/zig/issues/24370). Both logging
// APIs need the image base to resolve their static strings.
pub fn imageHeader() *anyopaque {
    const cache = struct {
        var base: std.atomic.Value(?*anyopaque) = .init(null);
    };
    if (cache.base.load(.monotonic)) |base| return base;
    var info: std.c.dl_info = undefined;
    if (std.c.dladdr(@ptrCast(&imageHeader), &info) == 0) unreachable;
    cache.base.store(info.fbase, .monotonic);
    return info.fbase;
}
