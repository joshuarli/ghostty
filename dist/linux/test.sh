#!/bin/sh
# Runs the whole test suite inside Alpine, where buildlib setup cannot run.
# Usage: test.sh
set -eu

apk add --no-cache binutils git libffi-dev libxkbcommon-dev libxkbcommon-static ncurses pkgconfig wayland-dev
# Alpine's arm64 libffi.a calls atomics that GCC's runtime has and Zig's lacks.
if [ "$(uname -m)" = aarch64 ]; then
    apk add --no-cache gcc
    mkdir /tmp/atomics
    (
        cd /tmp/atomics
        ar x "$(gcc -print-libgcc-file-name)"
        nm -A ./*.o 2>/dev/null | sed -n 's/^\([^:]*\):.* T __aarch64_.*_sync$/\1/p' | xargs ar r /usr/lib/libffi.a lse-init.o
    )
    # Zig would take a compiler here for a complete C toolchain.
    apk del gcc
fi
# The workflow mounts the owned zig installed by buildlib setup on the host and
# passes its bin directory here.
PATH=${OWNED_TOOLS_PATH:?OWNED_TOOLS_PATH names the owned tool directories}:$PATH
# The workflow caches this directory.
export PATH ZIG_GLOBAL_CACHE_DIR="$PWD/.zig-cache/global"

# The container runs as root over a checkout another user owns, which git refuses
# to read, and the build would then report revision 0000000.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0="$PWD"

dist/linux/test-forge-inputs.sh
exec zig build test -Dapp-runtime=wayland -Drenderer=software --summary all
