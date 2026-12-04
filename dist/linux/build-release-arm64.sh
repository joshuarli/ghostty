#!/bin/sh
# Build the aarch64 release inside alpine:edge, where JS actions cannot run.
# Usage: build-release-arm64.sh <artifact.tar.xz>
set -eu

here=$(cd "$(dirname "$0")" && pwd)
"$here/install-build-deps.sh"
# The workflow mounts the owned cmake and gluon installed by buildlib setup on
# the host and passes their bin directories here.
PATH=${OWNED_TOOLS_PATH:?OWNED_TOOLS_PATH names the owned tool directories}:$PATH
export PATH

zig="zig-aarch64-linux-0.17.1"
curl -fsSL -o /tmp/zig.tar.xz "https://ziglang.org/download/0.17.1/$zig.tar.xz"
echo "a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795  /tmp/zig.tar.xz" | sha256sum -c -
mkdir -p /opt
tar -xf /tmp/zig.tar.xz -C /opt
PATH=/opt/$zig:$PATH "$here/build-release.sh" aarch64 "$1"
