#!/bin/sh
# Build and release Sound Recorder. Run without a command for help.
set -eu
cd "$(dirname "$0")"

usage() {
  cat <<'EOF'
Usage: ./oglimmer.sh <command>

Commands:
  build              Run the self-checks, then build and ad-hoc sign "Sound Recorder.app".
                     Needs: Xcode command line tools.
  release <version>  Release a version, for example: ./oglimmer.sh release 1.1
                     Needs a clean master that is in sync with origin. It builds, sets the
                     version in Info.plist and Formula/sound-recorder.rb, commits, tags
                     v<version> and pushes master and the tag. brew users get it on "brew upgrade".
EOF
}

build() {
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
  # -disable-sandbox: SwiftUI macros (@State) run a helper that cannot start inside the brew build sandbox.
  swiftc -O -disable-sandbox -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/SoundRecorder"
  codesign --force --sign - "$app"
  echo "Built $app"
}

release() {
  v="${1:-}"
  echo "$v" | grep -Eq '^[0-9]+\.[0-9]+(\.[0-9]+)?$' || { echo "Give a version like 1.1 or 1.1.0" >&2; exit 1; }
  [ "$(git branch --show-current)" = master ] || { echo "Not on master" >&2; exit 1; }
  [ -z "$(git status --porcelain)" ] || { echo "Working tree is not clean" >&2; exit 1; }
  git fetch -q origin master --tags
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/master)" ] || { echo "master is not in sync with origin/master" >&2; exit 1; }
  ! git rev-parse -q --verify "refs/tags/v$v" >/dev/null || { echo "Tag v$v exists already" >&2; exit 1; }

  build
  plutil -replace CFBundleShortVersionString -string "$v" Info.plist
  sed -i '' "s/tag: \"v[^\"]*\"/tag: \"v$v\"/" Formula/sound-recorder.rb
  grep -q "tag: \"v$v\"" Formula/sound-recorder.rb || { echo "Could not set the tag in Formula/sound-recorder.rb" >&2; exit 1; }

  # No diff when the files already hold this version (first release).
  git diff --quiet || git commit -q -m "Release v$v" Info.plist Formula/sound-recorder.rb
  git tag "v$v"
  git push -q origin master "v$v"
  echo "Released v$v"
}

case "${1:-}" in
  build) build ;;
  release) shift; release "$@" ;;
  *) usage ;;
esac
