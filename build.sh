#!/bin/sh
# Builds "Sound Recorder.app" next to this script. Needs: Xcode command line tools, catap (uv tool install catap).
set -eu
cd "$(dirname "$0")"

swiftc -Onone Sources/Parse.swift Sources/Trim.swift Tests/main.swift -o .parse-check
./.parse-check
rm -f .parse-check

app="Sound Recorder.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
# 1x and 2x (Retina) sizes from Icon.png. shortcut: Icon.png is 560px, so 512@2x (1024px) is upscaled; swap in a 1024px source for full sharpness.
iconset="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$iconset" "$app/Contents/Resources"
for s in 16 32 128 256 512; do
  sips -z $s $s Icon.png --out "$iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Icon.png --out "$iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
swiftc -O -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/SoundRecorder"
codesign --force --sign - "$app"
echo "Built $app"
