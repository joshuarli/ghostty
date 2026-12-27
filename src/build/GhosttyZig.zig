//! The terminal core as a Zig module, without the rest of Ghostty.
const std = @import("std");
const Config = @import("Config.zig");
const SharedDeps = @import("SharedDeps.zig");

pub fn init(
    b: *std.Build,
    cfg: *const Config,
    deps: *const SharedDeps,
) !*std.Build.Module {
    var vt_options = cfg.terminalOptions(.lib, cfg.optimize);
    vt_options.oniguruma = false;

    // General build options
    const general_options = b.addOptions();
    try cfg.addOptions(general_options);

    const vt = b.addModule("ghostty-vt", .{
        .root_source_file = b.path("src/lib_vt.zig"),
        .target = cfg.target,
        .optimize = cfg.optimize,

        // SIMD requires libc. Vendored C++ dependencies are built with
        // no-libcxx mode (HWY_NO_LIBCXX / SIMDUTF_NO_LIBCXX) so we
        // don't need libcpp. System-provided simdutf headers still
        // use C++ stdlib headers, so we need libcpp in that case.
        .link_libc = if (cfg.simd) true else null,
        .link_libcpp = if (cfg.simd and
            b.systemIntegrationOption("simdutf", .{}) and
            cfg.target.result.abi != .msvc) true else null,
    });
    vt.addOptions("build_options", general_options);
    vt_options.add(b, vt);

    // We always need unicode tables
    deps.unicode_tables.addModuleImport(vt);

    // We need uucode for grapheme break support
    vt.addImport("uucode", deps.uucode_mod);

    // We need wuffs for Kitty graphics pixel operations (format
    // conversion and alpha blending). Unlike pure Zig dependencies
    // its C code is compiled whenever the module is in the build
    // graph regardless of analysis, so only wire it in when Kitty
    // graphics is actually enabled.
    if (vt_options.kittyGraphics(cfg.target.result)) {
        if (b.lazyDependency("wuffs", .{
            .target = cfg.target,
            .optimize = cfg.optimize,
        })) |dep| {
            vt.addImport("wuffs", dep.module("wuffs"));
        }
    }

    // If SIMD is enabled, add all our SIMD dependencies.
    if (cfg.simd) {
        try SharedDeps.addSimd(b, vt, null);
    }

    return vt;
}
