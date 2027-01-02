const std = @import("std");
const buildpkg = @import("src/build/main.zig");

const c_deps = @import("src/build/c_deps.zig");

/// App version from build.zig.zon.
const app_zon_version = @import("build.zig.zon").version;

/// Minimum required zig version.
const minimum_zig_version = @import("build.zig.zon").minimum_zig_version;

comptime {
    buildpkg.requireZig(minimum_zig_version);
}

pub fn build(b: *std.Build) !void {
    // This defines all the available build options (e.g. `-D`). If you
    // want to know what options are available, you can run `--help` or
    // you can read `src/build/Config.zig`.

    // Source tarballs have no git history, so they carry their version
    // in a VERSION file.
    const config = try buildpkg.Config.init(b, .{
        .app = app_zon_version,
        .app_file = readVersionFile(b, "VERSION"),
    });
    const test_filters = b.option(
        [][]const u8,
        "test-filter",
        "Filter for test. Only applies to Zig tests.",
    ) orelse &[0][]const u8{};

    // How many processes run each large test binary at once. Zig's test
    // runner runs tests one after another on a single thread, and the
    // Debug suite takes many minutes that way. With N shards the build
    // starts N copies of the binary and each copy runs every N-th test
    // (see src/build/test_runner.zig), so the suite finishes in about
    // 1/N of the time on a machine with N free cores.
    //
    // The default is the CPU count, up to 64. Use 1 to run every test in
    // a single process, in order, like Zig's default test runner:
    //
    //     zig build test -Dtest-shards=1
    const test_shards: u32 = b.option(
        u32,
        "test-shards",
        "Processes to split each test binary across (default: CPU count, at most 64)",
    ) orelse @intCast(@min(std.Thread.getCpuCount() catch 1, 64));
    if (test_shards == 0) {
        std.debug.print("-Dtest-shards must be at least 1\n", .{});
        std.process.exit(1);
    }
    const test_runner: std.Build.Step.Compile.TestRunner = .{
        .path = b.path("src/build/test_runner.zig"),
        .mode = .server,
    };

    // Ghostty dependencies used by many artifacts.
    const deps = try buildpkg.SharedDeps.init(b, &config);

    // The terminal core as a module of its own, for the fuzzers.
    const vt = try buildpkg.GhosttyZig.init(
        b,
        &config,
        &deps,
    );

    // All our steps which we'll hook up later. The steps are shown
    // up here just so that they are more self-documenting.
    const run_step = b.step("run", "Run the app");
    const run_valgrind_step = b.step(
        "run-valgrind",
        "Run the app under valgrind",
    );
    buildpkg.addMetallibStep(b);
    const test_step = b.step("test", "Run tests");
    const test_lib_vt_step = b.step(
        "test-lib-vt",
        "Run the terminal core's tests",
    );
    const test_lib_vt_build_step = b.step(
        "test-lib-vt-build",
        "Build the terminal core's tests without running them",
    );
    const test_valgrind_step = b.step(
        "test-valgrind",
        "Run tests under valgrind",
    );

    // Ghostty resources like terminfo, shell integration, themes, etc.
    // Only the app uses them, so a build as a dependency skips them.
    const resources: ?buildpkg.GhosttyResources = if (config.is_dep)
        null
    else
        try buildpkg.GhosttyResources.init(b, &config, &deps);

    // Ghostty executable, the actual runnable Ghostty program.
    const exe = try buildpkg.GhosttyExe.init(b, &config, &deps);

    // Ghostty docs
    const docs = try buildpkg.GhosttyDocs.init(b, &deps);
    if (config.emit_docs) docs.install();

    // Ghostty webdata
    const webdata = try buildpkg.GhosttyWebdata.init(b, &deps);
    if (config.emit_webdata) webdata.install();

    // Ghostty bench tools
    if (config.emit_bench) {
        const bench = try buildpkg.GhosttyBench.init(b, &deps);
        bench.install();
    }

    if (!config.is_dep) {
        const dist = try buildpkg.GhosttyDist.init(b, &config);
        const step = b.step("dist", "Build the dist tarball");
        step.dependOn(dist.install_step);
        const check_step = b.step("distcheck", "Install and validate the dist tarball");
        check_step.dependOn(dist.check_step);
        check_step.dependOn(dist.install_step);
    }

    // Helpgen
    if (config.emit_helpgen) deps.help_strings.install();

    // AppKit and the private engine share the host runtime.
    if (config.app_runtime == .host) {
        if (config.target.result.os.tag == .macos and config.target.result.cpu.arch == .aarch64 and config.renderer == .metal) {
            if (resources) |v| try @import("src/build/AppKit.zig").add(b, &deps, v.terminfo_source, run_step);
            b.getInstallStep().dependOn(&b.addInstallFile(
                b.path("src/renderer/shaders/shadertoy_prefix.glsl"),
                "share/shadertoy_prefix.glsl",
            ).step);
        }
        const engine = try buildpkg.GhosttyLib.initStatic(b, &deps);
        engine.install("libghostty-engine.a");
        if (resources) |v| b.getInstallStep().dependOn(
            &b.addInstallFile(v.terminfo_source, "share/ghostty.terminfo").step,
        );
    } else if (config.app_runtime != .none) {
        if (config.emit_program_archive) {
            try buildpkg.GhosttyExe.installArchive(b, &config, &deps);
        } else if (config.emit_exe) {
            exe.install();
            if (resources) |v| v.install();
        }
    } else if (!config.is_dep and !config.target.result.os.tag.isDarwin()) {
        const lib_shared = try buildpkg.GhosttyLib.initShared(b, &deps);
        const lib_static = try buildpkg.GhosttyLib.initStatic(b, &deps);
        lib_shared.installHeader();
        lib_shared.install("ghostty-internal.so");
        lib_static.install("ghostty-internal.a");
    }

    if (config.app_runtime == .wayland) {
        const run_cmd = b.addRunArtifact(exe.exe);
        run_cmd.addPassthruArgs();
        run_step.dependOn(&run_cmd.step);
    }

    // Valgrind
    if (config.app_runtime != .none) {
        // We need to rebuild Ghostty with a baseline CPU target.
        const valgrind_exe = exe: {
            var valgrind_config = config;
            valgrind_config.target = valgrind_config.baselineTarget(b.graph.io);
            break :exe try buildpkg.GhosttyExe.init(
                b,
                &valgrind_config,
                &deps,
            );
        };

        const run_cmd = b.addSystemCommand(&.{
            "valgrind",
            "--leak-check=full",
            "--error-exitcode=1",
            "--num-callers=50",
            "--gen-suppressions=all",
        });
        run_cmd.addFileArg2(b.path("valgrind.supp"), .{ .prefix = "--suppressions=" });
        run_cmd.addArtifactArg(valgrind_exe.exe);
        run_cmd.addPassthruArgs();
        run_valgrind_step.dependOn(&run_cmd.step);
    }

    // Zig module tests
    {
        const vt_test = b.addTest(.{
            .name = "ghostty-vt-test",
            .root_module = vt,
            .filters = test_filters,
            .test_runner = test_runner,
        });
        addShardedTestRuns(b, &config, vt_test, test_lib_vt_step, test_shards);
        test_lib_vt_build_step.dependOn(&vt_test.step);
    }

    // Tests
    if (!config.is_dep) {
        // The host embeds its theme. The library suite exercises file-based
        // configuration, while test-appkit runs the actual host frontend.
        var test_config = config;
        var test_deps = deps;
        if (config.target.result.os.tag == .macos and config.app_runtime == .host) {
            test_config.app_runtime = .none;
            test_deps.config = &test_config;
            test_deps.options = b.addOptions();
            try test_config.addOptions(test_deps.options);
        }

        // Full unit tests, built twice.
        //
        // ghostty-test is the normal test binary. It is built with Zig's
        // self-hosted backend, which compiles it minutes faster than LLVM.
        // In the Nix dev shell, its run steps start it through the
        // shell's dynamic linker rather than patching it (see
        // Config.addLoaderArgs).
        //
        // ghostty-test-valgrind holds the same tests built with LLVM, for
        // `zig build test-valgrind`. Valgrind can't start a program
        // through the dynamic linker, so this binary is patched with
        // patchelf instead, and patchelf only accepts LLVM's ELF output.
        var test_exes: [2]*std.Build.Step.Compile = undefined;
        for (&test_exes, [_]bool{ false, true }) |*test_exe_ptr, valgrind| {
            test_exe_ptr.* = b.addTest(.{
                .name = if (valgrind) "ghostty-test-valgrind" else "ghostty-test",
                .filters = test_filters,
                .root_module = b.createModule(.{
                    .root_source_file = b.path("src/main.zig"),
                    .target = config.baselineTarget(b.graph.io),
                    .optimize = .debug,
                    .strip = false,
                    .omit_frame_pointer = false,
                    .unwind_tables = .sync,
                }),
                .use_llvm = if (valgrind) true else null,
                .test_runner = test_runner,
            });
            _ = try test_deps.add(test_exe_ptr.*);
            try c_deps.add(b, .@"ghostty-h", test_exe_ptr.*.root_module, &test_config, .{
                .target = config.baselineTarget(b.graph.io),
                .optimize = .Debug,
            });
        }
        const test_exe, const valgrind_exe = test_exes;

        // The installed binary is not patched for the Nix dev shell,
        // because patchelf can't rewrite the self-hosted backend's output.
        // To run it there, start it through the shell's dynamic linker
        // the same way the test run steps do (see Config.addLoaderArgs).
        if (config.emit_test_exe) {
            const test_exe_install = b.addInstallArtifact(test_exe, .{});
            test_step.dependOn(&test_exe_install.step);
        }

        // Normal test running
        addShardedTestRuns(b, &config, test_exe, test_step, test_shards);

        // The Darwin archive tool edits Mach-O itself, so it has a test.
        const override_test = b.addTest(.{
            .name = "libsystem-override-test",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/build/libsystem_override.zig"),
                .target = b.graph.host,
            }),
            .filters = test_filters,
        });
        test_step.dependOn(&b.addRunArtifact(override_test).step);

        // Normal tests always test our libghostty modules
        //test_step.dependOn(test_lib_vt_step);

        // Valgrind test running. These are test runner steps like the
        // normal runs above, with valgrind in front of the binary instead
        // of the dynamic linker. A plain command step whose stdio goes to
        // the terminal holds a global lock while it runs, so the build
        // runner would run the shards one after another and sharding
        // would gain nothing. As test runner steps the shards run at the
        // same time, a failing test is reported by name, and valgrind's
        // report on stderr is printed when each shard finishes rather
        // than live. Valgrind's own errors exit with code 1 and fail the
        // shard.
        //
        // patchelf rewrites the binary in place, so it runs once, before
        // any shard starts. One patchelf step per shard would rewrite the
        // file under the shards already running, and they die with
        // SIGBUS: valgrind maps the file itself, so nothing stops the
        // write.
        const valgrind_patchelf = config.addPatchElf(valgrind_exe, test_valgrind_step);
        for (0..test_shards) |shard| {
            const valgrind_run = b.addSystemCommand(&.{
                "valgrind",
                "--leak-check=full",
                "--error-exitcode=1",
                "--num-callers=50",
                "--gen-suppressions=all",
            });
            valgrind_run.producer = valgrind_exe;
            valgrind_run.addFileArg2(b.path("valgrind.supp"), .{ .prefix = "--suppressions=" });
            valgrind_run.addArtifactArg(valgrind_exe);
            valgrind_run.enableTestRunnerMode();
            if (test_shards > 1) {
                valgrind_run.addArg(b.fmt("--shard={d}/{d}", .{ shard, test_shards }));
            }
            if (valgrind_patchelf) |patchelf| valgrind_run.step.dependOn(&patchelf.step);
            test_valgrind_step.dependOn(&valgrind_run.step);
        }
    }
}

/// Makes `step` run the tests in `test_exe` as `shards` processes at
/// once. Each process gets a `--shard=I/N` argument and runs only its
/// share of the tests (see src/build/test_runner.zig). Nothing orders the
/// run steps, so the build runner starts them in parallel, and it reports
/// each failing test by name as usual.
///
/// For example, with `shards` set to 4 the build runs:
///
///     ghostty-test --shard=0/4
///     ghostty-test --shard=1/4
///     ghostty-test --shard=2/4
///     ghostty-test --shard=3/4
///
/// With `shards` set to 1 there is no `--shard` argument, so the single
/// process behaves exactly like Zig's default test runner. In the Nix dev
/// shell each command starts with the shell's dynamic linker (see
/// Config.addLoaderArgs).
fn addShardedTestRuns(
    b: *std.Build,
    config: *const buildpkg.Config,
    test_exe: *std.Build.Step.Compile,
    step: *std.Build.Step,
    shards: u32,
) void {
    for (0..shards) |shard| {
        // Like b.addRunArtifact, with the loader in front of the binary.
        const run = std.Build.Step.Run.create(b, b.fmt("run test {s}", .{test_exe.name}));
        run.producer = test_exe;
        config.addLoaderArgs(run);
        run.addArtifactArg(test_exe);
        run.enableTestRunnerMode();
        if (shards > 1) {
            run.addArg(b.fmt("--shard={d}/{d}", .{ shard, shards }));
        }
        step.dependOn(&run.step);
    }
}

/// Returns the trimmed contents of `name` in the build root, or null if
/// it doesn't exist.
fn readVersionFile(b: *std.Build, name: []const u8) ?[]const u8 {
    const content = b.root.root_dir.handle.readFileAlloc(
        b.graph.io,
        name,
        b.allocator,
        .limited(128),
    ) catch return null;
    return std.mem.trim(u8, content, &std.ascii.whitespace);
}
