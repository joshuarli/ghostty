#!/bin/sh
# Install the Alpine packages the shared-font musl release build needs.
# cmake and ninja come from the owned releases locked in .github/tools.lock.json
# (buildlib setup), not from apk.
set -eu
apk add --no-cache bash git xz file binutils clang make pkgconfig tar zstd curl \
    wayland-dev libxkbcommon-dev mesa-egl mesa-dev libseat-dev ncurses freetype-dev harfbuzz-dev cargo
