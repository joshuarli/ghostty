const std = @import("std");

const shaders = "src/renderer/shaders/";

/// Adds `zig build metallib`, which compiles shaders.metal and writes the
/// library and the checksum of its source back to the source tree. Only this
/// step needs Xcode; every other build embeds the files it wrote.
pub fn addStep(b: *std.Build) void {
    const source = b.path(shaders ++ "shaders.metal");

    const ir = b.addSystemCommand(&.{
        "/usr/bin/xcrun", "-sdk", "macosx", "metal", "-mmacos-version-min=13.0", "-c",
    });
    ir.addFileArg(source);
    ir.addArg("-o");
    const ir_file = ir.addOutputFileArg("Ghostty.ir");

    const lib = b.addSystemCommand(&.{ "/usr/bin/xcrun", "-sdk", "macosx", "metallib" });
    lib.addFileArg(ir_file);
    lib.addArg("-o");
    const lib_file = lib.addOutputFileArg("Ghostty.metallib");

    const checksum = b.addSystemCommand(&.{ "/usr/bin/shasum", "-a", "256" });
    checksum.setStdIn(.{ .lazy_path = source });

    const update = b.addUpdateSourceFiles();
    update.addCopyFileToSource(lib_file, shaders ++ "Ghostty.metallib");
    update.addCopyFileToSource(checksum.captureStdOut(.{}), shaders ++ "shaders.metal.sha256");

    b.step(
        "metallib",
        "Regenerate the checked-in Metal library (needs Xcode)",
    ).dependOn(&update.step);
}
