#!/bin/sh
set -eu
ghostty=${1:?usage: software-profile.sh PATH-TO-GHOSTTY}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
interrupt() {
    trap - EXIT INT TERM HUP
    rm -rf "$work"
    kill -s "$1" "$$"
}
trap 'interrupt INT' INT
trap 'interrupt TERM' TERM
trap 'interrupt HUP' HUP
export HOME="$work" XDG_CONFIG_HOME="$work/config"
mkdir -p "$XDG_CONFIG_HOME/ghostty/themes"
printf 'background = #ff00aa\n' >"$XDG_CONFIG_HOME/ghostty/config.ghostty"
printf 'foreground = #000000\n' >"$XDG_CONFIG_HOME/ghostty/themes/Black Phosphor"
"$ghostty" +show-config >"$work/profile"
awk '
    /^background = #0b0f12$/ { bg=1 }
    /^foreground = #eaf0e7$/ { fg=1 }
    /^image-storage-limit = 320000000$/ { images=1 }
    /^config-default-files = false$/ { compiled=1 }
    END { exit !bg || !fg || !images || !compiled }
' "$work/profile"
for arg in -e --config-file=other --font-size=16 +validate-config; do
    status=0
    "$ghostty" "$arg" 2>"$work/error" || status=$?
    test "$status" -eq 2
    awk '/compiled profile/ { found=1 } END { exit !found }' "$work/error"
done
