const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("c.zig").c;

pub const Log = opaque {
    pub fn create(
        subsystem: [:0]const u8,
        category: [:0]const u8,
    ) *Log {
        return @ptrCast(c.os_log_create(
            subsystem.ptr,
            category.ptr,
        ).?);
    }

    pub fn release(self: *Log) void {
        c.os_release(self);
    }

    pub fn typeEnabled(self: *Log, typ: LogType) bool {
        return c.os_log_type_enabled(
            @ptrCast(self),
            @backingInt(typ),
        );
    }

    pub fn log(
        self: *Log,
        alloc: Allocator,
        typ: LogType,
        comptime format: []const u8,
        args: anytype,
    ) void {
        if (!self.typeEnabled(typ)) return;
        const str = nosuspend alloc.printSentinel(
            format,
            args,
            0,
        ) catch return;
        defer alloc.free(str);
        var packet = publicString(str.ptr);
        @call(.never_tail, c._os_log_impl, .{
            @import("c.zig").imageHeader(),
            @as(c.os_log_t, @ptrCast(self)),
            @backingInt(typ),
            &public_format,
            &packet,
            packet.len,
        });
    }

    const public_format: [10:0]u8 linksection("__TEXT,__oslogstring,cstring_literals") = "%{public}s".*;

    // Clang's os_log_with_type(log, type, "%{public}s", ptr) encodes
    // non-scalar data, one argument, public C string, then its pointer size.
    fn publicString(ptr: [*:0]const u8) [4 + @sizeOf(usize)]u8 {
        return [_]u8{ 2, 1, 0x22, @sizeOf(usize) } ++ std.mem.toBytes(@intFromPtr(ptr));
    }
};

test "os_log public string packet" {
    const header: *const std.macho.mach_header_64 = @ptrCast(@alignCast(@import("c.zig").imageHeader()));
    try std.testing.expectEqual(std.macho.MH_MAGIC_64, header.magic);
    const text: [:0]const u8 = "hello";
    const packet = Log.publicString(text.ptr);
    try std.testing.expectEqualSlices(u8, &.{ 2, 1, 34, 8 }, packet[0..4]);
    try std.testing.expectEqual(@intFromPtr(text.ptr), std.mem.readInt(usize, packet[4..], .little));
}

/// https://developer.apple.com/documentation/os/os_log_type_t?language=objc
pub const LogType = enum(c.os_log_type_t) {
    default = c.OS_LOG_TYPE_DEFAULT,
    debug = c.OS_LOG_TYPE_DEBUG,
    info = c.OS_LOG_TYPE_INFO,
    err = c.OS_LOG_TYPE_ERROR,
    fault = c.OS_LOG_TYPE_FAULT,
};

test {
    const testing = std.testing;

    const log = Log.create("com.mitchellh.ghostty", "test");
    defer log.release();

    try testing.expect(log.typeEnabled(.fault));
    log.log(testing.allocator, .default, "hello {d}", .{12});
}
