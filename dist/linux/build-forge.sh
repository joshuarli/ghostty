#!/bin/sh
# Link the software Wayland program with a Forge abort profile and Crabc:
#
#   FORGE=CHECKOUT PLUGIN=BACKEND FORGE_SYSROOT=PRODUCT TARGET=aarch64-unknown-linux-musl \
#       dist/linux/build-forge.sh OUT
#
# PRODUCT is the output of Forge's `scripts/forge-sysroot.sh PRODUCT crabc-abort`.
# RUSTUP_TOOLCHAIN names the nightly of the backend.
set -eu
export LC_ALL=C
root=$(cd "$(dirname "$0")/../.." && pwd)
if [ -z "${FORGE:-}" ]; then
    FORGE=${FORGE_ROOT:?set FORGE_ROOT to the matched Forge installation}
    export RUSTUP_TOOLCHAIN=nightly-2026-11-09
    TARGET=$(rustc --print host-tuple)
    export TARGET
    PLUGIN=$FORGE/lib/librustc_codegen_forge.so
    FORGE_SYSROOT=$FORGE/runtime/crabc-abort
    (cd "$FORGE" && sha256sum -c runtime/SHA256SUMS)
    (cd "$FORGE_SYSROOT" && sha256sum -c SHA256SUMS)
fi
case ${TARGET:-} in
    aarch64-unknown-linux-musl|x86_64-unknown-linux-musl) arch=${TARGET%%-*} ;;
    *) echo "expected a Linux musl TARGET" >&2; exit 1 ;;
esac
: "${RUSTUP_TOOLCHAIN:?expected the nightly of the Forge backend}"
forge=$(cd "${FORGE:?expected the Forge checkout}" && pwd)
test -s "${PLUGIN:?expected the matching Forge backend}"
FORGE_OUT=$(cd "${FORGE_SYSROOT:?expected the Forge crabc-abort product}" && pwd)
export FORGE_OUT CRABC_LIB="$FORGE_OUT/crabc" FORGE_DEPS="$FORGE_OUT/lib/rustlib/$TARGET/lib"
test -d "$FORGE_DEPS"
test -s "$CRABC_LIB/libc.a"
RUSTC=$(rustup which rustc)
export RUSTC PATH="${RUSTC%/*}:$PATH"
toolchain=$(rustc --print sysroot)
host=$(rustc --print host-tuple)
export FORGE_TOOLS="$toolchain/lib/rustlib/$host/bin"

mkdir -p "$(dirname "${1:?expected a new output directory}")"
mkdir "$1"
dest=$(cd "$1" && pwd)
cd "$root"
zig build -Dapp-runtime=wayland -Drenderer=software -Dwayland-rust=true -Demit-program-archive=true \
    "-Dtarget=$arch-linux-musl" -Dcpu=baseline -Doptimize=ReleaseFast -Dstrip=true --prefix "$dest/zig"
export GHOSTTY_PROGRAM_DIR="$dest/zig/lib"

export CARGO_TARGET_DIR="$dest/target"
out=$CARGO_TARGET_DIR/$TARGET/release
export FORGE_CARGO_BUILD="$out/build"
unset RUSTFLAGS __FORGE_LLVM_CODEGEN __FORGE_LTO_CACHE_ID FORGE_CGU_CACHE FORGE_STORE
export CARGO_INCREMENTAL=0 RUSTC_WRAPPER='' RUSTC_WORKSPACE_WRAPPER='' FORGE_NO_LLVM_FALLBACK=1
export CARGO_PROFILE_RELEASE_LTO=off FORGE_TIME=1 __FORGE_TIME_LOG="$dest/codegen.log"
: >"$dest/codegen.log"
set -- "--sysroot=$FORGE_OUT" "-Zcodegen-backend=$PLUGIN" -Zunstable-options -Cpanic=immediate-abort \
    -Clink-self-contained=no -Crelocation-model=pic -Clinker-flavor=ld.lld "-Clinker=$forge/scripts/linux/crabc-abort-link.sh"
flags=$(IFS=$(printf '\037'); printf '%s' "$*")
export CARGO_ENCODED_RUSTFLAGS="$flags"
cd pkg/wayland-client
cargo build -vv --target "$TARGET" --locked --release --features program --bin ghostty >"$dest/build.log" 2>&1 || {
    status=$?
    tail -n 16 "$dest/build.log" >&2
    exit "$status"
}
cp "$out/ghostty" "$dest/ghostty"
set -- "$out"/build/ghostty-wayland-client/*/out/ghostty.map
test "$#" -eq 1
cp "$1" "$dest/ghostty.map"

cd "$dest"
"$FORGE_TOOLS/llvm-readobj" --elf-output-style=GNU --file-headers --program-headers \
    --dynamic-table --relocations --dyn-symbols --symbols ghostty >ghostty.elf
awk -v target="$TARGET" -f "$forge/scripts/linux/crabc-abort-elf.awk" ghostty.elf
awk -v out="$out" -v lib="$FORGE_DEPS" -v sys="$CRABC_LIB" \
    -f "$root/dist/linux/forge-inputs.awk" codegen.log ghostty.map >ghostty.inputs
