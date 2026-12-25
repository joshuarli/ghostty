#!/bin/sh
# Build and package the fully static x86_64 software-rendered release inside
# alpine:edge, where buildlib setup cannot run.
# Usage: build-release-software.sh <artifact.tar.xz>
set -eu

apk add --no-cache bash xz file binutils clang make pkgconfig tar zstd curl ca-certificates \
  wayland-dev libxkbcommon-dev libxkbcommon-static libffi-dev ncurses
# The workflow mounts the owned zig, cmake and gluon installed by buildlib setup
# on the host and passes their bin directories here.
PATH=${OWNED_TOOLS_PATH:?OWNED_TOOLS_PATH names the owned tool directories}:$PATH
export PATH

# The container runs as root over a checkout another user owns, which git refuses
# to read, and the build would then report revision 0000000.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0="$PWD"

zig build test -Dapp-runtime=wayland -Drenderer=software -Dtest-filter=wayland
zig build test -Dapp-runtime=wayland -Drenderer=software -Dtest-filter=renderer

zig build -Dapp-runtime=wayland -Drenderer=software \
  -Dtarget=x86_64-linux-musl -Doptimize=ReleaseFast -Dstrip=true \
  -Demit-themes=false -Di18n=false -Dcpu=baseline

file zig-out/bin/ghostty | tee file.txt
grep -q "ELF 64-bit LSB.*x86-64" file.txt
test -z "$(readelf -lW zig-out/bin/ghostty | grep -E 'INTERP')"
test -z "$(readelf -dW zig-out/bin/ghostty | grep -E 'NEEDED')"
version=$(./zig-out/bin/ghostty --version)
case $version in *wayland*) ;; *) echo "not a Wayland build: $version" >&2; exit 1 ;; esac
case $version in *+0000000*) echo "no source revision: $version" >&2; exit 1 ;; esac
./zig-out/bin/ghostty +show-config > /dev/null

tar cJf "$1" -C zig-out/bin ghostty
