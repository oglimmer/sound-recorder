#!/bin/sh
# Build and release Sound Recorder. Run without a command for help.
set -eu
cd "$(dirname "$0")"

usage() {
  cat <<'EOF'
Usage: ./oglimmer.sh <command>

Commands:
  build              Run the self-checks, then build and ad-hoc sign "Sound Recorder.app".
                     Needs: Xcode command line tools (full Xcode is not needed).
  release <version>  Release a version, for example: ./oglimmer.sh release 1.1
                     Needs a clean master that is in sync with origin, and gh (logged in).
                     It sets the version in Info.plist, builds, zips the app, sets version and
                     sha256 in Casks/sound-recorder.rb, commits, tags v<version>, pushes master
                     and the tag, and uploads the zip as a GitHub release.
                     brew users get it on "brew upgrade".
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
  swiftc -O -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/SoundRecorder"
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

  plutil -replace CFBundleShortVersionString -string "$v" Info.plist
  build
  zip="$(mktemp -d)/Sound-Recorder.zip"
  ditto -c -k --keepParent "Sound Recorder.app" "$zip"
  sha="$(shasum -a 256 "$zip" | cut -d' ' -f1)"
  sed -i '' -e "s/^  version \".*\"/  version \"$v\"/" -e "s/^  sha256 \".*\"/  sha256 \"$sha\"/" Casks/sound-recorder.rb
  { grep -q "version \"$v\"" Casks/sound-recorder.rb && grep -q "$sha" Casks/sound-recorder.rb; } || { echo "Could not set version/sha256 in Casks/sound-recorder.rb" >&2; exit 1; }

  git commit -q -m "Release v$v" Info.plist Casks/sound-recorder.rb
  git tag "v$v"
  git push -q origin master "v$v"
  # The cask holds the sha256 of this exact zip, so a retry must upload the same file.
  gh release create "v$v" "$zip" --title "v$v" --notes "brew upgrade --cask oglimmer/sound-recorder/sound-recorder" ||
    { echo "Upload failed. Retry with the same zip: gh release create v$v $zip" >&2; exit 1; }
  echo "Released v$v"
}

case "${1:-}" in
  build) build ;;
  release) shift; release "$@" ;;
  *) usage ;;
esac
