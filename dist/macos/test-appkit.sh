#!/bin/sh
set -eu
app=$1/Contents
bin=$app/MacOS/ghostty
out=$2
mkdir -p "$out"
codesign --verify --strict "$1"
plutil -lint "$app/Info.plist"
test -s "$app/Resources/Ghostty.icns"
"$bin" --version >"$out/version"
"$bin" --help >"$out/help"
"$bin" mute --help >"$out/mute"
"$bin" +mute --help >"$out/plus-mute"
cmp "$out/mute" "$out/plus-mute"
"$bin" +show-terminfo >"$out/entry"
tic -x -o "$out/terminfo" "$out/entry"
cmp "$out/terminfo/78/xterm-ghostty" "$app/Resources/terminfo/78/xterm-ghostty"
"$bin" +show-config >"$out/config"
awk '
    $0 == "crt-effect = true" { crt++ }
    $0 == "image-storage-limit = 320000000" { images++ }
    $0 == "shell-integration = none" { shell++ }
    $0 == "env = TERM=xterm-ghostty" { term++ }
    END { exit !(crt == 1 && images == 1 && shell == 1 && term == 1) }
' "$out/config"
for arg in --config-file=old --font-size=11 -e --shader --shader-animation; do
    result=0
    "$bin" "$arg" 2>"$out/usage" || result=$?
    test "$result" -eq 2
    test -s "$out/usage"
done
result=0
"$bin" --shader-animation sometimes 2>"$out/usage" || result=$?
test "$result" -eq 2
awk '/--shader-animation/ { found=1 } END { exit !found }' "$out/usage"
printf 'void mainImage(out vec4 c, in vec2 p) { c = ; }\n' >"$out/invalid.glsl"
result=0
"$bin" --shader-animation always --shader "$out/invalid.glsl" -e /usr/bin/true 2>"$out/error" || result=$?
test "$result" -eq 1
awk -v path="$out/invalid.glsl" 'index($0, path) { found=1 } END { exit !found }' "$out/error"
dd if=/dev/zero of="$out/large.glsl" bs=4194305 count=1 2>/dev/null
result=0
"$bin" --shader "$out/large.glsl" 2>"$out/error" || result=$?
test "$result" -eq 1
awk '/shader exceeds 4 MiB/ { found=1 } END { exit !found }' "$out/error"
