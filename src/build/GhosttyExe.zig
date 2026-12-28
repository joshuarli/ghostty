const Ghostty = @This();

const std = @import("std");
const Config = @import("Config.zig");
const SharedDeps = @import("SharedDeps.zig");

/// The primary Ghostty executable.
exe: *std.Build.Step.Compile,

/// The install step for the executable.
install_step: *std.Build.Step.InstallArtifact,

pub fn init(b: *std.Build, cfg: *const Config, deps: *const SharedDeps) !Ghostty {
    const exe: *std.Build.Step.Compile = b.addExecutable(.{
        .name = "ghostty",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = cfg.target,
            .optimize = cfg.optimize,
            .strip = cfg.strip,
            .omit_frame_pointer = cfg.omitFramePointer(),
            .unwind_tables = if (cfg.strip) .none else .sync,
        }),
        // Crashes on x86_64 self-hosted on 0.15.1
        .use_llvm = true,
    });
    const install_step = b.addInstallArtifact(exe, .{});

    // The minimal software musl profile is a fully static executable.
    if (cfg.renderer == .software and
        cfg.target.result.abi == .musl and
        cfg.target.result.os.tag == .linux)
    {
        exe.linkage = .static;
    }

    // Set PIE if requested
    if (cfg.pie) exe.pie = true;

    if (!cfg.is_dep) _ = try deps.add(exe);

    // Add patchelf step if that option is specified.
    _ = cfg.addPatchElf(exe, &install_step.step);

    return .{
        .exe = exe,
        .install_step = install_step,
    };
}

/// Install the program and Zig's compiler runtime as a position-independent
/// archive. A static library of the program would select the embedded runtime.
pub fn installArchive(b: *std.Build, cfg: *const Config, deps: *const SharedDeps) !void {
    const program = b.addObject(.{
        .name = "ghostty",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = cfg.target,
            .optimize = cfg.optimize,
            .strip = cfg.strip,
            .omit_frame_pointer = cfg.omitFramePointer(),
            .unwind_tables = if (cfg.strip) .none else .sync,
            .link_libc = true,
            .pic = true,
        }),
        .use_llvm = true,
    });
    _ = try deps.add(program);

    const archive = b.addLibrary(.{
        .name = "ghostty-program",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = cfg.target,
            .optimize = cfg.optimize,
            .pic = true,
        }),
    });
    archive.bundle_compiler_rt = true;
    archive.root_module.addObject(program);
    b.installArtifact(archive);
}

/// Add the ghostty exe to the install target.
pub fn install(self: *const Ghostty) void {
    const b = self.install_step.step.owner;
    b.getInstallStep().dependOn(&self.install_step.step);
}
