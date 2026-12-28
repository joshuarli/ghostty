const std = @import("std");
const Allocator = std.mem.Allocator;
const url = @import("../config.zig").url;
const inputpkg = @import("../input.zig");
const terminal = @import("../terminal/main.zig");
const point = terminal.point;

/// Adds the cells of the URL under the mouse to the result, if the modifiers
/// for opening it are pressed.
pub fn renderCellMap(
    alloc: Allocator,
    result: *terminal.RenderState.CellSet,
    render_state: *const terminal.RenderState,
    mouse_viewport: ?point.Coordinate,
    mouse_mods: inputpkg.Mods,
) !void {
    // The string and byte-to-cell map below scale with viewport size and this
    // function runs during frame updates, so avoid allocating them when the
    // current mouse/modifier state can't highlight a URL.
    const mouse = mouse_viewport orelse return;
    if (!mouse_mods.equal(inputpkg.ctrlOrSuper(.{}))) return;

    // Convert our render state to a string + byte map.
    var builder: std.Io.Writer.Allocating = .init(alloc);
    defer builder.deinit();
    var map: terminal.RenderState.StringMap = .empty;
    defer map.deinit(alloc);
    try render_state.string(&builder.writer, .{
        .alloc = alloc,
        .map = &map,
    });

    var it: url.Iterator = .{ .text = builder.writer.buffered() };
    while (it.next()) |match| {
        const cells = map.items[match.start..match.end];
        for (cells) |cell| {
            if (cell.eql(mouse)) break;
        } else continue;
        for (cells) |cell| try result.put(alloc, cell, {});
        return;
    }
}

test "renderCellMap" {
    const testing = std.testing;
    const alloc = testing.allocator;

    var t: terminal.Terminal = try .init(testing.io, alloc, .{
        .cols = 8,
        .rows = 3,
    });
    defer t.deinit(alloc);

    var s = t.vtStream();
    defer s.deinit();
    s.nextSlice("a ./b ./cde\r\n./f");

    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    const mods = inputpkg.ctrlOrSuper(.{});
    const Case = struct { ?point.Coordinate, []const point.Coordinate };
    for ([_]Case{
        .{ null, &.{} },
        .{ .{ .x = 0, .y = 0 }, &.{} },
        .{ .{ .x = 3, .y = 0 }, &.{ .{ .x = 2, .y = 0 }, .{ .x = 3, .y = 0 }, .{ .x = 4, .y = 0 } } },
        // A URL that wraps is highlighted on both lines.
        .{ .{ .x = 0, .y = 1 }, &.{
            .{ .x = 6, .y = 0 },
            .{ .x = 7, .y = 0 },
            .{ .x = 0, .y = 1 },
            .{ .x = 1, .y = 1 },
            .{ .x = 2, .y = 1 },
        } },
    }) |case| {
        const mouse, const expected = case;
        var result: terminal.RenderState.CellSet = .empty;
        defer result.deinit(alloc);
        try renderCellMap(alloc, &result, &state, mouse, mods);
        try testing.expectEqual(expected.len, result.count());
        for (expected) |cell| try testing.expect(result.contains(cell));
    }

    // Without exactly the right modifiers there is nothing to allocate for.
    for ([_]inputpkg.Mods{ .{}, .{ .alt = true }, inputpkg.ctrlOrSuper(.{ .shift = true }) }) |other| {
        var result: terminal.RenderState.CellSet = .empty;
        try renderCellMap(testing.failing_allocator, &result, &state, .{ .x = 3, .y = 0 }, other);
        try testing.expectEqual(0, result.count());
    }
}
