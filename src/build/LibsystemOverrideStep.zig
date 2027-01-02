//! Rewrites a Darwin static archive so that programs linking it use
//! libSystem's libc and libm instead of the copies in the bundled
//! compiler-rt. See libsystem_override.zig for the reasons.
//!
//! compiler-rt stays bundled because the few symbols libSystem does not
//! provide (f128 conversions, *q math, sincos*, ___zig_probe_stack)
//! have live references, e.g. from the bundled ubsan runtime and
//! x86_64 stack probing in Debug builds.
const std = @import("std");

pub const Result = struct {
    /// The step performing the override, or null if the target isn't
    /// Darwin, in which case `output` is the unmodified input.
    step: ?*std.Build.Step,
    output: std.Build.LazyPath,
};

pub fn create(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    input: std.Build.LazyPath,
    out_name: []const u8,
) Result {
    if (!target.result.os.tag.isDarwin()) return .{ .step = null, .output = input };

    const tool = b.addExecutable(.{
        .name = "libsystem_override",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/build/libsystem_override.zig"),
            .target = b.graph.host,
        }),
    });
    const run = b.addRunArtifact(tool);
    run.addArg(b.graph.zig_exe);
    run.addFileArg(input);
    const output = run.addOutputFileArg(out_name);
    _ = run.addOutputDirectoryArg("libsystem_override");
    return .{ .step = &run.step, .output = output };
}
