# Sound Recorder

A small macOS app to record the audio of one output device or one app to a WAV file.

It is a SwiftUI front end for [catap](https://pypi.org/project/catap/), which uses Core Audio process taps.

## Requirements

- macOS 14.2 or later (Core Audio process taps)
- Xcode command line tools (`xcode-select --install`)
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

`./oglimmer.sh release 1.1` sets the version, builds, zips the app, updates `Casks/sound-recorder.rb`,
signs it with the Developer ID, notarizes it, commits, tags `v1.1`, pushes and uploads the zip as a
GitHub release. It needs `gh`, the Developer ID certificate in the keychain and a saved notary login:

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
After a rebuild, macOS may ask again because the app is ad-hoc signed.

## How it works

The app runs `catap record --device <UID>` or `catap record <app name>` and sends SIGINT to stop;
catap then writes the WAV file. Device and app lists come from parsing the text output of
`catap list-devices` and `catap list-apps --all`, so a change in catap's output format can break them.
