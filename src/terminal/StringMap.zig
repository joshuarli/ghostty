/// A string along with the mapping of each individual byte in the string
/// to the point in the screen.
const StringMap = @This();

const std = @import("std");
const point = @import("point.zig");
const PinMap = @import("formatter.zig").PinMap;
const Selection = @import("Selection.zig");
const Screen = @import("Screen.zig");
const Allocator = std.mem.Allocator;

string: [:0]const u8,

/// Mapping of string byte offsets to pins. See PinMap for the
/// storage details.
map: PinMap.Map,

pub fn deinit(self: StringMap, alloc: Allocator) void {
    alloc.free(self.string);
    var map = self.map;
    map.deinit(alloc);
}

/// Returns the selection of the given bytes, which must not be empty.
pub fn selection(self: StringMap, start: usize, end: usize) Selection {
    return .init(self.map.get(start).?, self.map.get(end - 1).?, false);
}

test "StringMap selection" {
    const testing = std.testing;
    const alloc = testing.allocator;
    const io = testing.io;

    var s = try Screen.init(io, alloc, .{ .cols = 5, .rows = 5, .max_scrollback_bytes = 0 });
    defer s.deinit();
    try s.testWriteString("1ABCD2EFGH\n3IJKL");
    const line = s.selectLine(.{
        .pin = s.pages.pin(.{ .active = .{
            .x = 2,
            .y = 1,
        } }).?,
    }).?;
    const map = try s.selectionStringMap(alloc, .{
        .sel = line,
        .trim = false,
    });
    defer map.deinit(alloc);

    // The line wraps after "1ABCD".
    const start = std.mem.find(u8, map.string, "CD2E").?;
    const sel = map.selection(start, start + 4);
    try testing.expectEqual(point.Point{ .screen = .{
        .x = 3,
        .y = 0,
    } }, s.pages.pointFromPin(.screen, sel.start()).?);
    try testing.expectEqual(point.Point{ .screen = .{
        .x = 1,
        .y = 1,
    } }, s.pages.pointFromPin(.screen, sel.end()).?);
}
