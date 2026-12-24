#!/bin/sh
# Build the x86_64 release inside alpine:edge, where buildlib setup cannot run.
# Usage: build-release-x64.sh <artifact.tar.xz>
set -eu

here=$(cd "$(dirname "$0")" && pwd)
"$here/install-build-deps.sh"
# The workflow mounts the owned zig, cmake and gluon installed by buildlib setup
# on the host and passes their bin directories here.
PATH=${OWNED_TOOLS_PATH:?OWNED_TOOLS_PATH names the owned tool directories}:$PATH
export PATH

"$here/build-release.sh" x86-64 "$1"
