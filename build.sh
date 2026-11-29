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
swiftc -O -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/SoundRecorder"
codesign --force --sign - "$app"
echo "Built $app"
