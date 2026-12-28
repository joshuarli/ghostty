#!/bin/sh
# Run against the software build with Sway, wtype and wl-clipboard installed.
set -eu
ghostty=${1:?usage: wayland-paste.sh PATH-TO-GHOSTTY}
XDG_RUNTIME_DIR=$(mktemp -d)
export XDG_RUNTIME_DIR
export WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman
export SWAYSOCK="$XDG_RUNTIME_DIR/sway.sock"
printf 'xwayland disable\noutput HEADLESS-1 resolution 1280x720\n' >"$XDG_RUNTIME_DIR/config"
env -u WAYLAND_DISPLAY sway -c "$XDG_RUNTIME_DIR/config" >"$XDG_RUNTIME_DIR/sway.log" 2>&1 &
sway_pid=$!
cleanup() {
    kill "$sway_pid" 2>/dev/null || :
    wait "$sway_pid" || :
    rm -rf "$XDG_RUNTIME_DIR"
}
interrupt() {
    trap - EXIT INT TERM HUP
    echo 'Paste check interrupted. Rerun the script to retry.' >&2
    cleanup
    kill -s "$1" "$$"
}
trap cleanup EXIT
trap 'interrupt INT' INT
trap 'interrupt TERM' TERM
trap 'interrupt HUP' HUP
export WAYLAND_DISPLAY=wayland-1

await_title() {
    tries=120
    while [ "$tries" -gt 0 ]; do
        if swaymsg -q "[title=\"$1\"] mark --replace matched" 2>/dev/null; then
            return
        fi
        tries=$((tries - 1))
        sleep 0.1
    done
    echo "timed out waiting for title $1" >&2
    exit 1
}

tries=100
until [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ]; do
    tries=$((tries - 1))
    [ "$tries" -gt 0 ] || { cat "$XDG_RUNTIME_DIR/sway.log" >&2; exit 1; }
    sleep 0.1
done
typed="$XDG_RUNTIME_DIR/typed"
warning='Paste again to confirm'
"$ghostty" -e /bin/sh -c "stty raw -echo; printf '\033]2;ready\007'; exec cat >\"\$1\"" sh "$typed" &
await_title ready
wl-copy 'first
line'
# Unplugging the only keyboard ends focus and cancels a pending warning.
wtype -s 300 -M ctrl -M shift -k v -s 6500 -k v -s 2000 -k v -s 2000 -k v -s 1000 -m shift -m ctrl &
keyboard=$!
await_title "$warning"
[ ! -s "$typed" ]
await_title ready
await_title "$warning"
[ ! -s "$typed" ]
wl-copy 'second
line'
sleep 3
[ ! -s "$typed" ]
await_title ready
wait "$keyboard"
printf 'second\rline' >"$XDG_RUNTIME_DIR/expected"
tries=50
until cmp -s "$XDG_RUNTIME_DIR/expected" "$typed"; do
    tries=$((tries - 1))
    [ "$tries" -gt 0 ] || { echo "wrong confirmed paste" >&2; exit 1; }
    sleep 0.1
done
