const std = @import("std");
const Allocator = std.mem.Allocator;

/// The state that faces share. Neither font backend needs any.
pub const Library = struct {
    pub const InitError = error{};

    pub fn init(alloc: Allocator) InitError!Library {
        _ = alloc;
        return .{};
    }

    pub fn deinit(self: *Library) void {
        _ = self;
    }
};
