//! Compares the declarations of `c.zig` with the ones Zig translates from the
//! installed system headers. Run it with `zig build test -Dsystem-headers` in
//! this directory, on a Mac that has an Apple SDK, after changing `c.zig`.

const std = @import("std");
const declared = @import("c.zig");
const system = @import("macos_c");

test "declarations match the system headers" {
    @setEvalBranchQuota(1_000_000);
    comptime {
        for (std.meta.declarations(declared)) |decl| {
            const name = decl.name;
            // Opaque tags are private to each side; the pointer types to them are compared.
            if (@TypeOf(@field(declared, name)) == type and @typeInfo(@field(declared, name)) == .@"opaque") continue;
            if (!@hasDecl(system, name)) @compileError(name ++ ": not in the system headers");
            const Ours = @TypeOf(@field(declared, name));
            const Theirs = @TypeOf(@field(system, name));
            if (Ours == type) {
                expectSame(name, @field(declared, name), @field(system, name));
            } else if (@typeInfo(Ours) == .@"fn") {
                expectSame(name, Ours, Theirs);
            } else {
                expectSame(name, Ours, Theirs);
                if (std.mem.startsWith(u8, name, "k") and @typeInfo(Ours) == .int and
                    @field(declared, name) != @field(system, name))
                {
                    @compileError(name ++ ": different value");
                }
            }
        }
    }
}

fn expectSame(comptime path: []const u8, comptime Ours: type, comptime Theirs: type) void {
    if (Ours == Theirs) return;
    const ours = @typeInfo(Ours);
    const theirs = @typeInfo(Theirs);
    if (std.meta.activeTag(ours) != std.meta.activeTag(theirs)) {
        @compileError(path ++ ": " ++ @typeName(Ours) ++ " is " ++ @typeName(Theirs));
    }
    switch (ours) {
        .@"opaque" => {},
        .optional => expectSame(path, ours.optional.child, theirs.optional.child),
        .pointer => {
            if (ours.pointer.size != theirs.pointer.size) @compileError(path ++ ": different pointer");
            expectSame(path, ours.pointer.child, theirs.pointer.child);
        },
        .@"struct" => {
            if (@sizeOf(Ours) != @sizeOf(Theirs) or @alignOf(Ours) != @alignOf(Theirs)) {
                @compileError(path ++ ": different layout");
            }
            const fields = std.meta.fields(Ours);
            if (fields.len != std.meta.fields(Theirs).len) @compileError(path ++ ": different fields");
            for (fields) |field| {
                const inner = path ++ "." ++ field.name;
                if (@offsetOf(Ours, field.name) != @offsetOf(Theirs, field.name)) {
                    @compileError(inner ++ ": different offset");
                }
                expectSame(inner, field.type, @FieldType(Theirs, field.name));
            }
        },
        .@"fn" => {
            expectSame(path ++ " result", ours.@"fn".return_type.?, theirs.@"fn".return_type.?);
            if (ours.@"fn".params.len != theirs.@"fn".params.len) @compileError(path ++ ": different parameters");
            for (ours.@"fn".params, theirs.@"fn".params) |a, b| {
                expectSame(path ++ " parameter", a.type.?, b.type.?);
            }
        },
        else => @compileError(path ++ ": " ++ @typeName(Ours) ++ " is " ++ @typeName(Theirs)),
    }
}
