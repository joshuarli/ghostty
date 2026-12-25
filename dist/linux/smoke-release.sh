#!/bin/sh
# Run a packaged musl binary on clean Alpine edge with only runtime packages.
# Usage: smoke-release.sh <artifact.tar.xz>, inside a fresh alpine:edge container.
set -eu

artifact=$1

# The runtime half of usr's host/alpine/packages-desktop.txt, plus ncurses for
# the terminfo compiler +ssh runs.
apk add --no-cache -q mesa-egl mesa-dri-gallium wayland-libs-client libxkbcommon \
    xkeyboard-config fontconfig font-dejavu freetype harfbuzz ncurses xz

dir=$(mktemp -d)
tar -xJf "$artifact" -C "$dir"
bin=$dir/ghostty

version=$("$bin" --version)
case $version in *wayland*) ;; *) echo "not a Wayland build: $version" >&2; exit 1 ;; esac
case $version in *+0000000*) echo "no source revision: $version" >&2; exit 1 ;; esac
"$bin" +show-config >/dev/null

# ghostty exposes its terminfo only through +ssh, which compiles it into
# ~/.terminfo on the remote host; point it at a local shim. The shim reports
# a forced tty so +ssh takes the interactive-session install path.
cat >"$dir/ssh" <<'SH'
#!/bin/sh
if [ "$1" = -G ]; then
    printf 'user root\nhostname local\nport 22\nrequesttty force\n'
    exit 0
fi
for arg do last=$arg; done
exec /bin/sh -c "$last"
SH
chmod 0755 "$dir/ssh"
mkdir "$dir/home"
HOME=$dir/home "$bin" +ssh --terminfo=true --cache=false --ssh="$dir/ssh" localhost true </dev/null
test -f "$dir/home/.terminfo/x/xterm-ghostty"
echo "smoke: $artifact ok"
