#!/bin/sh
# Build, verify and package the shared-font musl Wayland binary.
# Usage: build-release.sh <x86-64|aarch64> <artifact.tar.xz>
set -eu

arch=$1
artifact=$2
here=$(cd "$(dirname "$0")" && pwd)

"$here/build-rust-fontconfig.sh"

# The container runs as root over a checkout another user owns, which git refuses
# to read, and the build would then report revision 0000000.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0="$PWD"

zig build -Dapp-runtime=wayland -Doptimize=ReleaseFast -Dstrip=true \
    -Demit-themes=false -Di18n=false -Dcpu=baseline -Dfont-backend=rust_fontconfig_freetype \
    -fsys=freetype -fsys=harfbuzz -fsys=libpng -fsys=zlib

bin=zig-out/bin/ghostty
info=$(file "$bin")
printf '%s\n' "$info"
case $info in *"ELF 64-bit LSB"*"$arch"*) ;; *) echo "not a 64-bit $arch ELF" >&2; exit 1 ;; esac
headers=$(readelf -l "$bin")
case $headers in *"ld-musl-${arch%-64}"*) ;; *) echo "no musl interpreter" >&2; exit 1 ;; esac
dynamic=$(readelf -d "$bin")
printf '%s\n' "$dynamic"
needed=$(printf '%s\n' "$dynamic" | awk '/\(NEEDED\)/ { print $NF }')
test "$(printf '%s\n' "$needed" | wc -l)" -le 8
for soname in libfreetype.so.6 libharfbuzz.so.0; do
    case $needed in *"[$soname]"*) ;; *) echo "missing NEEDED $soname" >&2; exit 1 ;; esac
done
forbidden=$(printf '%s\n' "$needed" | awk 'tolower($0) ~ /rust_fontconfig|libfontconfig|gcc_s|gtk|adwaita|glib|x11|libgl\.|libc\.so\.6/')
test -z "$forbidden" || { echo "forbidden NEEDED: $forbidden" >&2; exit 1; }
case $dynamic in *"(RPATH)"* | *"(RUNPATH)"*) echo "binary sets a library search path" >&2; exit 1 ;; esac
# Baseline CPU only: a native-CPU build (SVE2 on Neoverse N2 runners) dies
# with SIGILL on CPUs without those features.
if [ "$arch" = aarch64 ]; then
    attributes=$(readelf -A "$bin")
    case $attributes in *[Ss][Vv][Ee]*) echo "binary uses SVE" >&2; exit 1 ;; esac
fi

tar cJf "$artifact" -C zig-out/bin ghostty
