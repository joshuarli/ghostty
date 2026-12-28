const std = @import("std");

const Translation = extern struct { text: [*:0]u8, success: bool };
extern fn xtty_shader_load(prefix: [*:0]const u8, path: [*:0]const u8) Translation;
extern fn xtty_shader_free(text: [*:0]u8) void;

/// The caller owns the Rust allocation and must return it with free.
pub fn load(path: [*:0]const u8) ![:0]u8 {
    const result = xtty_shader_load(@embedFile("../renderer/shaders/shadertoy_prefix.glsl"), path);
    if (!result.success) {
        defer xtty_shader_free(result.text);
        std.debug.print("{s}: {s}\n", .{ path, result.text });
        return error.InvalidShader;
    }
    return std.mem.span(result.text);
}

pub fn free(source: [:0]u8) void {
    xtty_shader_free(source.ptr);
}
