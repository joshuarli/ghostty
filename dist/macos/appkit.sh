#!/bin/sh
set -eu
app=$7
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$1" "$app/Contents/MacOS/ghostty"
cp "$2" "$app/Contents/Info.plist"
plutil -insert CFBundleName -string "$5" "$app/Contents/Info.plist"
plutil -insert CFBundleDisplayName -string "$5" "$app/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string "$6" "$app/Contents/Info.plist"
tic -x -o "$app/Contents/Resources/terminfo" "$3"
icons=$app/Ghostty.iconset
mkdir -p "$icons"
for size in 16 32 128 256 512; do
    sips -Z "$size" "$4" --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -Z "$((size * 2))" "$4" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/Ghostty.icns"
rm -r "$icons"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
