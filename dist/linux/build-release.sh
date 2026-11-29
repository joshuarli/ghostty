#!/bin/sh
# Build, verify and package the shared-font musl Wayland binary.
# Usage: build-release.sh <x86-64|aarch64> <artifact.tar.xz>
set -eu

arch=$1
artifact=$2
here=$(cd "$(dirname "$0")" && pwd)

"$here/build-rust-fontconfig.sh"

zig build -Dapp-runtime=wayland -Doptimize=ReleaseFast -Dstrip=true \
    -Demit-themes=false -Di18n=false -Dcpu=baseline -Dfont-backend=rust_fontconfig_freetype \
    -fsys=freetype -fsys=harfbuzz -fsys=libpng -fsys=zlib

bin=zig-out/bin/ghostty
file "$bin" | tee file.txt
grep -q "ELF 64-bit LSB.*$arch" file.txt
readelf -l "$bin" | grep -q "ld-musl-${arch%-64}"
readelf -d "$bin" | tee dyn.txt
test "$(grep -c NEEDED dyn.txt)" -le 8
for soname in libfreetype.so.6 libharfbuzz.so.0; do
    grep NEEDED dyn.txt | grep -qF "[$soname]"
done
! grep NEEDED dyn.txt | grep -Ei "rust_fontconfig|libfontconfig|gcc_s|gtk|adwaita|glib|X11|libGL\.|libc\.so\.6"
! grep -E '\((RPATH|RUNPATH)\)' dyn.txt
# Baseline CPU only: a native-CPU build (SVE2 on Neoverse N2 runners) dies
# with SIGILL on CPUs without those features.
if [ "$arch" = aarch64 ]; then
    ! readelf -A "$bin" | grep -qi sve
fi

tar cJf "$artifact" -C zig-out/bin ghostty
