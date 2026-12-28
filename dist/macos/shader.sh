#!/bin/sh
set -eu
revision=$(cat "$1")
output=$2
mkdir -p .work/tmp
source=$(mktemp -d "$PWD/.work/tmp/shader.XXXXXXXX")
cleanup() {
    rm -rf "$source" || printf 'Could not remove %s\n' "$source" >&2
}
trap cleanup EXIT
trap 'trap - HUP; cleanup; kill -HUP "$$"' HUP
trap 'trap - INT; cleanup; kill -INT "$$"' INT
trap 'trap - TERM; cleanup; kill -TERM "$$"' TERM
trap 'trap - QUIT; cleanup; kill -QUIT "$$"' QUIT
git init -q "$source"
git -C "$source" fetch -q --depth 1 "${XTTY_REPO:-https://github.com/laputa-systems/xtty}" "$revision"
git -C "$source" checkout -q --detach "$revision"
(
    cd "$source"
    cargo rustc --quiet --locked --release -p xtty-shader --crate-type staticlib --target-dir target
)
mv "$source/target/release/libxtty_shader.a" "$output"
