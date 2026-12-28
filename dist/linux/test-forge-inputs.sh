#!/bin/sh
# Checks forge-inputs.awk against lines from a real Forge log and rust-lld map.
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

out=/build/release lib=/forge/lib sys=/forge/crabc
client=$out/build/ghostty-wayland-client/94b06a7b6d8281c1/out/libghostty_wayland_client-94b06a7b6d8281c1.rlib
unit=ghostty_wayland_client.1e9127ee381fd058-cgu.0
section() {
    printf '          1a3ec0           1a3ec0       48     4         %s:(.text)\n' "$1"
}
audit() {
    awk -v out="$out" -v lib="$lib" -v sys="$sys" -f forge-inputs.awk "$work/log" "$work/map" >"$work/inputs"
}

printf '[forge] cgu %s: 36 fns, 14232 bytes, backend 21.492209ms\n' "$unit" >"$work/log"
{
    section '<internal>'
    section "$client(ghostty.o)"
    section "$client(compiler_rt.o)"
    section "$client(ghostty_wayland_client-94b06a7b6d8281c1.$unit.rcgu.o)"
    section "$lib/libstd-71b1579ef32c19c6.rlib(std-71b1579ef32c19c6.std.cc6b2f8d8e26ffba-cgu.00.rcgu.o)"
    section "$sys/rcrt1.o"
    section "$sys/libc.a(c.c.31cf32a1efdcf1d4-cgu.0024.rcgu.o)"
} >"$work/valid"

cp "$work/valid" "$work/map"
audit
test "$(cut -f1 "$work/inputs" | tr '\n' ' ')" = 'zig zig forge forge-std crabc crabc '

for input in /usr/lib/crti.o "$sys/libc.a(mimalloc-v3.5.0-static.o)" "$client(helper.o)" \
    "$client(ghostty_wayland_client-94b06a7b6d8281c1.other.3c-cgu.0.rcgu.o)"; do
    { cat "$work/valid"; section "$input"; } >"$work/map"
    if audit 2>"$work/error"; then
        echo "accepted $input" >&2
        exit 1
    fi
    grep -qF "unexpected object $input" "$work/error"
done
