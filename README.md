# Sound Recorder

A small macOS app to record the audio of one output device or one app to a WAV file.

It is a SwiftUI front end for [catap](https://pypi.org/project/catap/), which uses Core Audio process taps.

## Requirements

- macOS 14.2 or later (Core Audio process taps)
- Xcode command line tools (`xcode-select --install`)
- catap: `uv tool install catap` (or `pipx install catap`)

The app looks for `catap` in `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`.

## Build and install

```sh
./build.sh
ditto "Sound Recorder.app" "/Applications/Sound Recorder.app"
```

`build.sh` runs the parser self-check, then builds and ad-hoc signs `Sound Recorder.app`.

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
