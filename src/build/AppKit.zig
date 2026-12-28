const std = @import("std");
const SharedDeps = @import("SharedDeps.zig");

fn executable(b: *std.Build, deps: *const SharedDeps, shader: std.Build.LazyPath, check: bool) !*std.Build.Step.Compile {
    const config = deps.config;
    const module = b.createModule(.{
        .root_source_file = b.path(if (check) "src/appkit_test.zig" else "src/main_appkit.zig"),
        .target = config.target,
        .optimize = config.optimize,
        .strip = config.strip,
    });
    const exe = b.addExecutable(.{ .name = if (check) "appkit-test" else "ghostty", .root_module = module, .use_llvm = true });
    _ = try deps.add(exe);
    module.addObjectFile(shader);
    module.linkFramework("AppKit", .{});
    module.linkFramework("Metal", .{});
    return exe;
}

pub fn add(b: *std.Build, deps: *const SharedDeps, terminfo: std.Build.LazyPath) !void {
    const translate = b.addSystemCommand(&.{"sh"});
    translate.addFileArg(b.path("dist/macos/shader.sh"));
    translate.addFileArg(b.path("dist/macos/shader.lock"));
    const shader = translate.addOutputFileArg("libxtty_shader.a");
    const exe = try executable(b, deps, shader, false);
    const bundle = b.addSystemCommand(&.{"sh"});
    bundle.addFileArg(b.path("dist/macos/appkit.sh"));
    bundle.addArtifactArg(exe);
    bundle.addFileArg(b.path("dist/macos/AppKit.plist"));
    bundle.addFileArg(terminfo);
    bundle.addFileArg(b.path("macos/Assets.xcassets/AppIconImage.imageset/macOS-AppIcon-1024px.png"));
    const output = bundle.addOutputDirectoryArg("Ghostty.app");
    const install = b.addInstallDirectory(.{
        .source_dir = output,
        .install_dir = .prefix,
        .install_subdir = "Ghostty.app",
    });
    b.step("appkit", "Build the native Zig macOS bundle").dependOn(&install.step);

    const run = b.addRunArtifact(try executable(b, deps, shader, true));
    run.addFileArg(b.path("src/renderer/shaders/black-phosphor-pulse.glsl"));
    run.has_side_effects = true;
    const cli = b.addSystemCommand(&.{"sh"});
    cli.addFileArg(b.path("dist/macos/test-appkit.sh"));
    cli.addDirectoryArg(output);
    _ = cli.addOutputDirectoryArg("cli");
    cli.has_side_effects = true;
    const test_step = b.step("test-appkit", "Check the bundle, CLI, hidden AppKit window and PTY");
    test_step.dependOn(&cli.step);
    test_step.dependOn(&run.step);
}
