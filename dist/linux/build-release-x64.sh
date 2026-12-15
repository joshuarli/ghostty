#!/bin/sh
# Build the x86_64 release inside alpine:edge, where buildlib setup cannot run.
# Usage: build-release-x64.sh <artifact.tar.xz>
set -eu

here=$(cd "$(dirname "$0")" && pwd)
"$here/install-build-deps.sh"
# The workflow mounts the owned cmake and gluon installed by buildlib setup on
# the host and passes their bin directories here.
PATH=${OWNED_TOOLS_PATH:?OWNED_TOOLS_PATH names the owned tool directories}:$PATH
export PATH

zig="zig-x86_64-linux-0.17.1"
curl -fsSL -o /tmp/zig.tar.xz "https://ziglang.org/download/0.17.1/$zig.tar.xz"
echo "3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a  /tmp/zig.tar.xz" | sha256sum -c -
mkdir -p /opt
tar -xf /tmp/zig.tar.xz -C /opt
PATH=/opt/$zig:$PATH "$here/build-release.sh" x86-64 "$1"
