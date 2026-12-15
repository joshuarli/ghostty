#!/bin/sh
# Build and package the fully static x86_64 software-rendered release inside
# alpine:edge, where buildlib setup cannot run.
# Usage: build-release-software.sh <artifact.tar.xz>
set -eu

here=$(cd "$(dirname "$0")" && pwd)
apk add --no-cache bash xz file binutils clang make pkgconfig tar zstd curl ca-certificates \
  wayland-dev libxkbcommon-dev libxkbcommon-static libffi-dev ncurses
# The workflow mounts the owned cmake and gluon installed by buildlib setup on
# the host and passes their bin directories here.
PATH=${OWNED_TOOLS_PATH:?OWNED_TOOLS_PATH names the owned tool directories}:$PATH
export PATH

zig="zig-x86_64-linux-0.17.1"
curl -fsSL -o /tmp/zig.tar.xz "https://ziglang.org/download/0.17.1/$zig.tar.xz"
echo "3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a  /tmp/zig.tar.xz" | sha256sum -c -
mkdir -p /opt
tar -xf /tmp/zig.tar.xz -C /opt
export PATH=/opt/$zig:$PATH

zig build test -Dapp-runtime=wayland -Drenderer=software -Dtest-filter=wayland
zig build test -Dapp-runtime=wayland -Drenderer=software -Dtest-filter=renderer

zig build -Dapp-runtime=wayland -Drenderer=software \
  -Dtarget=x86_64-linux-musl -Doptimize=ReleaseFast -Dstrip=true \
  -Demit-themes=false -Di18n=false -Dcpu=baseline

file zig-out/bin/ghostty | tee file.txt
grep -q "ELF 64-bit LSB.*x86-64" file.txt
test -z "$(readelf -lW zig-out/bin/ghostty | grep -E 'INTERP')"
test -z "$(readelf -dW zig-out/bin/ghostty | grep -E 'NEEDED')"
./zig-out/bin/ghostty --version | grep -q "wayland"
./zig-out/bin/ghostty +show-config > /dev/null

tar cJf "$1" -C zig-out/bin ghostty
