#!/bin/sh
# Install the Alpine packages the shared-font musl release build needs.
set -eu
apk add --no-cache bash git xz file binutils clang cmake ninja make pkgconfig tar zstd curl \
    wayland-dev libxkbcommon-dev mesa-egl mesa-dev libseat-dev ncurses freetype-dev harfbuzz-dev cargo
