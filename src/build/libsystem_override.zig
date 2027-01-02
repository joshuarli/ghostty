//! Build tool that rewrites a Darwin static archive so that programs
//! linking it use libSystem's libc and libm functions instead of the
//! copies in Zig's bundled compiler-rt.
//!
//! Our static library bundles compiler-rt, which defines its own memcpy,
//! memmove, memset, cos, sin and so on. Mach-O marks these copies "private
//! external". That keeps them out of a dylib's exports, but the static
//! linker still sees them, so a program that links the archive silently
//! gets them instead of Apple's optimized versions. Zig 0.16's compiler-rt
//! memmove cost several percent of PTY throughput on scroll-region
//! workloads versus libSystem's.
//!
//! The tool renames those definitions in compiler_rt.o, for example
//! `_memset` to `_ghostty_rt_memset`. compiler_rt.o refers to its own
//! symbols by index, so its internal calls keep working, and every other
//! member now finds the well-known names in libSystem. Symbols that
//! libSystem doesn't provide, such as the f128 conversions, keep their
//! names.
//!
//! Only compiler_rt.o is edited. If one of our own members defines one of
//! these names, that is a bug in our code, and this tool must not hide it.
//! It fails when the archive does not hold exactly one compiler_rt.o.
//!
//! Usage: libsystem_override <zig_exe> <input.a> <output.a> <work dir>

const std = @import("std");
const macho = std.macho;

const member = "compiler_rt.o";
const prefix = "_ghostty_rt";

/// The symbols to prefer from libSystem. Everything listed here is a
/// stable macOS export. Notably not listed, because libSystem does not
/// export them: the *q (f128) variants, sincos/sincosf/sincosl, and all
/// ___-prefixed compiler intrinsics except the fortify _chk wrappers.
const libsystem_symbols = std.StaticStringMap(void).initComptime(.{
    .{"_bcmp"},         .{"_memcmp"},        .{"_memcpy"},
    .{"_memmove"},      .{"_memset"},        .{"_strlen"},
    .{"___memcpy_chk"}, .{"___memmove_chk"}, .{"___memset_chk"},
    .{"___strcat_chk"}, .{"___strcpy_chk"},  .{"_ceil"},
    .{"_ceilf"},        .{"_ceill"},         .{"_cos"},
    .{"_cosf"},         .{"_cosl"},          .{"_exp"},
    .{"_exp2"},         .{"_exp2f"},         .{"_exp2l"},
    .{"_expf"},         .{"_expl"},          .{"_fabs"},
    .{"_fabsf"},        .{"_fabsl"},         .{"_floor"},
    .{"_floorf"},       .{"_floorl"},        .{"_fma"},
    .{"_fmaf"},         .{"_fmal"},          .{"_fmax"},
    .{"_fmaxf"},        .{"_fmaxl"},         .{"_fmin"},
    .{"_fminf"},        .{"_fminl"},         .{"_fmod"},
    .{"_fmodf"},        .{"_fmodl"},         .{"_log"},
    .{"_log10"},        .{"_log10f"},        .{"_log10l"},
    .{"_log2"},         .{"_log2f"},         .{"_log2l"},
    .{"_logf"},         .{"_logl"},          .{"_round"},
    .{"_roundf"},       .{"_roundl"},        .{"_sin"},
    .{"_sinf"},         .{"_sinl"},          .{"_sqrt"},
    .{"_sqrtf"},        .{"_sqrtl"},         .{"_tan"},
    .{"_tanf"},         .{"_tanl"},          .{"_trunc"},
    .{"_truncf"},       .{"_truncl"},
});

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const io = init.io;
    const cwd = std.Io.Dir.cwd();

    const args = try init.minimal.args.toSlice(alloc);
    if (args.len != 5) fatal("usage: libsystem_override <zig_exe> <input.a> <output.a> <work dir>", .{});
    const zig_exe = args[1];
    const input = args[2];
    const output = args[3];
    const edited = try std.fs.path.join(alloc, &.{ args[4], member });

    const members = try runAr(alloc, io, &.{ zig_exe, "ar", "t", input });
    var count: usize = 0;
    var names = std.mem.tokenizeScalar(u8, members, '\n');
    while (names.next()) |name| count += @intFromBool(std.mem.eql(u8, name, member));
    if (count != 1) fatal("{s} has {d} {s} members, expected one", .{ input, count, member });

    const object = try runAr(alloc, io, &.{ zig_exe, "ar", "p", input, member });
    try cwd.writeFile(io, .{ .sub_path = edited, .data = try renameSymbols(alloc, object) });
    try cwd.copyFile(input, cwd, output, io, .{});
    _ = try runAr(alloc, io, &.{ zig_exe, "ar", "rD", "--format=darwin", output, edited });
}

fn runAr(alloc: std.mem.Allocator, io: std.Io, argv: []const []const u8) ![]const u8 {
    const result = try std.process.run(alloc, io, .{ .argv = argv });
    switch (result.term) {
        .exited => |code| if (code == 0) return result.stdout,
        else => {},
    }
    fatal("zig ar {s} failed: {s}", .{ argv[2], result.stderr });
}

/// Return a copy of a 64-bit Mach-O object in which every definition that
/// libSystem provides has a name of its own.
fn renameSymbols(alloc: std.mem.Allocator, object: []const u8) ![]const u8 {
    const symtab_offset = try findSymtab(object);
    var symtab = try read(macho.symtab_command, object, symtab_offset);

    // String tables may share the tail of one name with another, so new
    // names go at the end instead of over the old ones. They can only be
    // added in place when the table ends the file.
    const strings_end = @as(usize, symtab.stroff) + symtab.strsize;
    if (strings_end > object.len) return error.TruncatedStringTable;
    if (!std.mem.allEqual(u8, object[strings_end..], 0)) return error.StringTableNotLast;

    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(alloc, object[0..strings_end]);

    var renamed: usize = 0;
    for (0..symtab.nsyms) |index| {
        const offset = symtab.symoff + index * @sizeOf(macho.nlist_64);
        var symbol = try read(macho.nlist_64, object, offset);
        const bits = symbol.n_type.bits;
        if (bits.is_stab != 0 or !bits.ext or bits.type == .undf) continue;

        if (symbol.n_strx >= symtab.strsize) return error.BadStringIndex;
        const name = std.mem.sliceTo(object[symtab.stroff + symbol.n_strx .. strings_end], 0);
        if (!libsystem_symbols.has(name)) continue;

        symbol.n_strx = @intCast(out.items.len - symtab.stroff);
        try out.appendSlice(alloc, prefix);
        try out.appendSlice(alloc, name);
        try out.append(alloc, 0);
        @memcpy(out.items[offset..][0..@sizeOf(macho.nlist_64)], std.mem.asBytes(&symbol));
        renamed += 1;
    }
    if (renamed == 0) return error.NothingToRename;

    // Archive members and their string tables are padded to eight bytes.
    try out.appendNTimes(alloc, 0, std.mem.alignForward(usize, out.items.len, 8) - out.items.len);
    symtab.strsize = @intCast(out.items.len - symtab.stroff);
    @memcpy(out.items[symtab_offset..][0..@sizeOf(macho.symtab_command)], std.mem.asBytes(&symtab));
    return out.items;
}

fn findSymtab(object: []const u8) !usize {
    const header = try read(macho.mach_header_64, object, 0);
    if (header.magic != macho.MH_MAGIC_64 or header.filetype != macho.MH_OBJECT) return error.NotAnObject;
    var offset: usize = @sizeOf(macho.mach_header_64);
    for (0..header.ncmds) |_| {
        const command = try read(macho.load_command, object, offset);
        if (command.cmd == .SYMTAB) return offset;
        offset += command.cmdsize;
    }
    return error.NoSymbolTable;
}

fn read(comptime T: type, bytes: []const u8, offset: usize) !T {
    if (offset > bytes.len or bytes.len - offset < @sizeOf(T)) return error.TruncatedObject;
    return std.mem.bytesToValue(T, bytes[offset..][0..@sizeOf(T)]);
}

fn fatal(comptime format: []const u8, args: anytype) noreturn {
    std.log.err(format, args);
    std.process.exit(1);
}

test "renames only definitions libSystem provides" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    // `_cos` shares its bytes with the tail of `x_cos`.
    const strings = "\x00x_cos\x00_keep\x00_memset\x00";
    const symbols = [_]struct { strx: u32, type: u8, renamed: bool }{
        .{ .strx = 2, .type = 0x1f, .renamed = true }, // _cos, private external definition
        .{ .strx = 1, .type = 0x0f, .renamed = false }, // x_cos
        .{ .strx = 7, .type = 0x0f, .renamed = false }, // _keep
        .{ .strx = 13, .type = 0x01, .renamed = false }, // _memset, undefined
    };

    var object: std.ArrayList(u8) = .empty;
    try object.appendSlice(alloc, std.mem.asBytes(&macho.mach_header_64{
        .filetype = macho.MH_OBJECT,
        .ncmds = 1,
        .sizeofcmds = @sizeOf(macho.symtab_command),
    }));
    const symoff = object.items.len + @sizeOf(macho.symtab_command);
    const stroff = symoff + symbols.len * @sizeOf(macho.nlist_64);
    try object.appendSlice(alloc, std.mem.asBytes(&macho.symtab_command{
        .symoff = @intCast(symoff),
        .nsyms = symbols.len,
        .stroff = @intCast(stroff),
        .strsize = strings.len,
    }));
    for (symbols) |symbol| try object.appendSlice(alloc, std.mem.asBytes(&macho.nlist_64{
        .n_strx = symbol.strx,
        .n_type = @bitCast(symbol.type),
        .n_sect = 1,
        .n_desc = @bitCast(@as(u16, 0)),
        .n_value = 0,
    }));
    try object.appendSlice(alloc, strings);

    const out = try renameSymbols(alloc, object.items);
    const symtab = try read(macho.symtab_command, out, try findSymtab(out));
    try testing.expectEqual(out.len, symtab.stroff + symtab.strsize);
    for (symbols, 0..) |symbol, index| {
        const entry = try read(macho.nlist_64, out, symoff + index * @sizeOf(macho.nlist_64));
        const before = std.mem.sliceTo(strings[symbol.strx..], 0);
        const after = std.mem.sliceTo(out[stroff + entry.n_strx ..], 0);
        if (symbol.renamed) {
            try testing.expectEqualStrings(prefix ++ "_cos", after);
        } else {
            try testing.expectEqualStrings(before, after);
        }
    }
    try testing.expectError(error.TruncatedObject, renameSymbols(alloc, object.items[0..40]));
}
