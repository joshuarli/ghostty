//! Compares the declarations of `c.zig` with the ones Zig translates from the
//! installed system headers. Run it with `zig build test -Dsystem-headers` in
//! this directory, on a Mac that has an Apple SDK, after changing `c.zig`.

const std = @import("std");
const declared = @import("c.zig");
const system = @import("macos_c");

test "declarations match the system headers" {
    @setEvalBranchQuota(1_000_000);
    comptime {
        for (std.meta.declarations(declared)) |name| {
            const Ours = DeclType(declared, name);
            // Opaque tags are private to each side; the pointer types to them are compared.
            if (Ours == type and @typeInfo(@field(declared, name)) == .@"opaque") continue;
            if (!@hasDecl(system, name)) @compileError(name ++ ": not in the system headers");
            const Theirs = DeclType(system, name);
            if (Ours == type) {
                expectSame(name, @field(declared, name), @field(system, name));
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

/// The type of a declaration, which may be a variable of an opaque type.
fn DeclType(comptime Container: type, comptime name: []const u8) type {
    return @typeInfo(@TypeOf(&@field(Container, name))).pointer.child;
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
            const fields = ours.@"struct".field_names;
            if (fields.len != theirs.@"struct".field_names.len) @compileError(path ++ ": different fields");
            for (fields) |name| {
                const inner = path ++ "." ++ name;
                if (@offsetOf(Ours, name) != @offsetOf(Theirs, name)) {
                    @compileError(inner ++ ": different offset");
                }
                expectSame(inner, @FieldType(Ours, name), @FieldType(Theirs, name));
            }
        },
        .@"fn" => {
            expectSame(path ++ " result", ours.@"fn".return_type.?, theirs.@"fn".return_type.?);
            const params = ours.@"fn".param_types;
            if (params.len != theirs.@"fn".param_types.len) @compileError(path ++ ": different parameters");
            for (params, theirs.@"fn".param_types) |a, b| expectSame(path ++ " parameter", a.?, b.?);
        },
        else => @compileError(path ++ ": " ++ @typeName(Ours) ++ " is " ++ @typeName(Theirs)),
    }
}
