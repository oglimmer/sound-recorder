# Sound Recorder

A small macOS app to record the audio of one output device or one app to a WAV file.

It is a SwiftUI front end for [catap](https://pypi.org/project/catap/), which uses Core Audio process taps.

## Requirements

- macOS 14.2 or later (Core Audio process taps)
- To build from source: Xcode command line tools (`xcode-select --install`). Full Xcode is not needed.
- catap: `uv tool install catap` (or `pipx install catap`)

The app looks for `catap` in `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`.

## Install with Homebrew

This repo is its own Homebrew tap. The cask installs the app from the GitHub release into /Applications.

```sh
brew tap oglimmer/sound-recorder https://github.com/oglimmer/sound-recorder
brew install --cask oglimmer/sound-recorder/sound-recorder
uv tool install catap
```

The release app is signed with a Developer ID and notarized by Apple.

## Build and install from source

```sh
./oglimmer.sh build
ditto "Sound Recorder.app" "/Applications/Sound Recorder.app"
```

`./oglimmer.sh build` runs the self-checks, then builds and ad-hoc signs `Sound Recorder.app`.

## Release

`./oglimmer.sh release 1.1` sets the version, builds, signs the app with the Developer ID, notarizes
and staples it (a few minutes), zips it, puts version and sha256 into `Casks/sound-recorder.rb`, commits,
tags `v1.1`, pushes and uploads the zip as a GitHub release. It needs `gh`, the Developer ID certificate in the keychain and a saved notary login:

```sh
xcrun notarytool store-credentials notary --apple-id <apple id> --team-id SBFZ9G94BG
```

It asks for an app-specific password (make one at account.apple.com). Run `./oglimmer.sh` for help.

## Use

1. Pick **Output device** or **App**, then pick the source.
2. Click **Record**. Click **Stop** to finish.
3. Files go to `~/Music/Sound Recorder/`. **Show in Finder** opens the last one.

With **Trim silence** on (the default), the app cuts the silent parts (below about -50 dB) from the start
and end of the file after you click Stop. It keeps 0.2 s of padding on each side. A file that is
silent from start to end stays as it is.

The first time, macOS asks for audio recording permission. If a recording has only silence, enable
**Sound Recorder** in **System Settings > Privacy & Security > Screen & System Audio Recording**.
A local build (`./oglimmer.sh build`) is ad-hoc signed, so macOS may ask again after each rebuild.
Release builds are signed with the Developer ID, so the permission stays after `brew upgrade`.

## How it works

The app runs `catap record --device <UID>` or `catap record <app name>` and sends SIGINT to stop;
catap then writes the WAV file. Device and app lists come from parsing the text output of
`catap list-devices` and `catap list-apps --all`, so a change in catap's output format can break them.

## Notes for maintainers

- **Why a cask, not a formula:** a formula installs only into the brew prefix and cannot write to
  /Applications. A cask moves the app there and replaces it on `brew upgrade`. The cask downloads the
  zip from the GitHub release, so the app must be signed and notarized, or macOS blocks it.
- **Cask sha256:** the cask holds the sha256 of the exact zip that was uploaded. A new build gives a
  new sha256. If the upload fails, retry with the same zip (the release script prints the command).
- **No `@State` in SwiftUI code:** in the current SDK `@State` is a macro, and its plugin ships only
  with full Xcode. Command line tools builds then fail with "plugin for module 'SwiftUIMacros' not
  found". Keep view state in `Recorder` as `@Published` instead.
- **Hardened runtime:** notarization needs it. It is tested: recording works with no extra
  entitlements. To test a signed build before a release:
  `./oglimmer.sh build && codesign --force --options runtime --timestamp --sign "Developer ID Application: Oliver Zimpasser (SBFZ9G94BG)" "Sound Recorder.app"`
- **Tap updates:** users get new versions after `brew update`. The local tap copy is at
  `/opt/homebrew/Library/Taps/oglimmer/homebrew-sound-recorder`.
- **Icon:** `Icon.png` is 560 px, so the 1024 px Retina size is upscaled. A 1024 px source (without
  a border) makes it sharp. `./oglimmer.sh build` makes all sizes from it.
