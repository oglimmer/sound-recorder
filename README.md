# Sound Recorder

A small macOS app to record the audio of one output device or one app to a WAV file.

It is a SwiftUI front end for [catap](https://pypi.org/project/catap/), which uses Core Audio process taps.

## Requirements

- macOS 14.2 or later (Core Audio process taps)
- To build from source: Xcode command line tools (`xcode-select --install`). Full Xcode is not needed.
- [uv](https://docs.astral.sh/uv/) installs catap and the transcription helper (the Homebrew cask does this for you).

The app looks for `catap` in `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`.

## Install with Homebrew

This repo is its own Homebrew tap. The cask installs the app from the GitHub release into /Applications.
It also installs uv, and with uv `catap` and the transcription helper `sr-transcribe` (from the same
release tag) into `~/.local/bin`. On an Intel Mac the helper step fails and transcripts stay off.

```sh
brew tap oglimmer/sound-recorder https://github.com/oglimmer/sound-recorder
brew install --cask oglimmer/sound-recorder/sound-recorder
```

The release app is signed with a Developer ID and notarized by Apple.

## Build and install from source

```sh
./oglimmer.sh install
```

`install` builds, copies the app to /Applications and installs the transcription helper `sr-transcribe`.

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

### Your microphone too (optional)

Pick a device in **Microphone** to record your own voice as well, for example in a
Zoom or Google Meet call. The microphone is shared: the call app keeps working. Use headphones,
or the microphone also picks up the others. The first time, macOS asks for microphone permission.

The app then keeps two tracks in `<name>.tracks/` (`others.wav` from catap, `mic.wav` from the
microphone) and mixes them into `<name>.wav` after Stop. The microphone starts when catap reports
"Recording...", so both tracks line up to within a few milliseconds.

### The transcript pipeline

The **New Recording** page has one switch: **Run the transcript pipeline**. When it is on, these
steps run after Stop, in this order. You pick them in **Settings > Pipeline**:

1. **Write a transcript** (the other steps need it)
2. **Fix names and terms with Claude**
3. **Name the recording from Google Calendar**
4. **Write meeting notes with Claude**
5. **Find my follow-ups with Claude**
6. **Move the audio to the Trash after the transcript**
7. **Move to the archive**: the recording goes to the archive by itself, named after the calendar
   event (else the notes title). Not if a step had a problem; then it waits in the list.

**Trim silence** is in Settings > Pipeline too. It is audio work, so it also runs when the
pipeline is off. The Claude steps are off while Claude Code is not installed or not logged in.

### Follow-ups

With **Find my follow-ups with Claude** on (or the **Find Follow-ups** button on a recording),
Claude lists what *you* ("Me") have to do after the meeting: tasks you took or were given, things
you promised, and things others promised you that you should chase. Claude also turns "Friday"
into a date. Nothing counts until you confirm it: the **Follow-ups** page in the sidebar (⌘3)
shows them per meeting. Change the wording and the due day in place, then **Confirm**: the
follow-up becomes a reminder in [Wisp](https://github.com/oglimmer/wisp) (list `todo`, linked to
the meeting notes when the archive is in Wisp's vault) and leaves Sound Recorder. ✕ deletes it.
Follow-ups not confirmed yet move to the archive with the meeting, as `followups.json`.

Claude also finds two more kinds, about one person each: a **Next 1:1** point (something to
bring up in your next 1:1 with them) and a **1:1 Note** (a note about them, mostly from a 1:1
meeting). It gets the
names of your notes in Wisp's `People/` folder, so it spells the people the same way. On the
Follow-ups page you can change the kind and pick or type the person. Confirm sends it to that person's
note in Wisp, `People/<Name>.md` (a new name makes a new note): under `## Next 1:1`, or under
`## Notes` below a `### <date> — <meeting>` heading. Wisp's
**1:1s** view in the sidebar lists the people and their open points. Why:
`docs/decisions/0013-*.md`.

### Wisp

Sound Recorder hands reminders to Wisp by writing a file into `<vault>/.wisp-inbox/` (1:1 points
and notes into `<vault>/.wisp-inbox/one-on-ones/`); Wisp merges it into its reminders (or the
people's notes) when it runs, or at its next start. It finds the vault in Wisp's
`config.json`. **Settings > Archive > Move the Archive into Wisp** moves all meetings to
`<vault>/Meetings` and archives there from now on, so Wisp shows them as notes. If the vault is a
git repository, the transcripts get committed with it unless `Meetings/` is in its `.gitignore`.
Why: `docs/decisions/0012-*.md`.

### Back-to-back meetings: the queue

After Stop, you can record again at once. Mixing, trimming and the transcript go to a queue
under the record bar (**Recordings**). The app does one job at a time, also while a new
recording runs. Each job keeps the settings it had at Stop. Each row has its own buttons:
transcript, summary, Show in Finder, and Try Again if it failed. Lines in the log start
with `[<name>]`. If you quit the app, the queue continues at the next start.

### Meeting archive

The archive keeps meetings for the long term. In the Recordings list, click the archive box on a
meeting with a transcript. Give the meeting a name. The app asks Claude for the Google Calendar
event at the time of the recording and puts its title in the name field, so the folder and
`meeting.json` get the real meeting name (if the pipeline found it already, the name is there).
This needs the Google Calendar connector in claude.ai; turn it off in Settings > Pipeline
(**Name the recording from Google Calendar**). You can also write a prompt for Claude, for
example "Write Jon as John" or "Speaker 1 is Anna". Claude then changes the transcript before the
move (exact replacements only; the old text stays as `transcript.original.txt`). If the meeting
has no notes yet, Claude writes them. Then the app copies the text to the archive and moves the
recording files (audio too) to the Trash. If a step fails, nothing moves.

The archive is a plain folder, `~/Documents/Meeting Archive` (change it in Settings), with one
folder per meeting: `2026-12-02 1400 Weekly Sync/` with `transcript.txt`, `notes.md`,
`meeting.json` and, if there are follow-ups, `followups.json`. **Window > Meeting Archive** (⇧⌘A) lists and searches all meetings.

To work with the archive in Claude Code: click **Copy Prompt for Claude Code**, paste it into
Claude Code, and add your question. Or run `claude` in the archive folder: the app writes a
`CLAUDE.md` there with the same text.

### Transcription (optional)

With **Write a transcript** on (Settings > Pipeline), the app writes a text transcript next to the recording
(`<name>.txt`) after you click Stop. The transcript button in its row opens it. It runs on this Mac with
Qwen3-ASR 1.7B (Apple Silicon only, about 6 GB memory, about 1/25 of the recording length).
The model detects the language. The first time, it downloads the model (about 2.5 GB); after that it
runs offline.

The transcript shows who talked, in time order: `[01:23] Speaker 2: ...`. A local speaker model
(Nemotron 3 Diarization, up to 8 speakers, downloads once, about 200 MB) tells the voices apart.
With a microphone track, your own voice is `Me: ...` and only the others are split. With
**Fix names and terms with Claude** on, Claude puts in real names where the talk makes them clear
("Hi, Robin" and then that voice answers); other labels stay "Speaker N". A 22 min meeting took
about 80 s, plus 20 s for Claude, with about 6.5 GB peak memory.

Limits: when two people talk at the same time, the words go to one of them. One person can show up
as two speakers (for example after a bad connection). More than 8 voices do not fit.

**Word list.** `~/Music/Sound Recorder/words.txt` holds names, product and team names and acronyms,
one per line. The speech model gets them as hints, so it spells them right. **Edit** opens it.

**Fix names and terms with Claude** (needs [Claude Code](https://claude.com/claude-code), logged in):
after the transcript, `claude -p` (Opus, no tools) finds misheard names and terms. It changes only
those places and lists each change in the log. It adds new terms to the word list, with strict rules: only company terms it is
sure of, no people's names, no well-known words, and at most 5 per meeting. The transcript
text goes to Anthropic; the audio stays on this Mac. If it fails, the transcript stays as it is.
Why: `docs/decisions/0005-*.md`.

**Write meeting notes with Claude** makes Claude write `<name>.summary.md` after each transcript,
as part of the queue (the same as the summary button). It needs Claude Code; the transcript text
goes to Anthropic. If the notes fail, the transcript stays and the row shows the problem.

**Move the audio to the Trash after the transcript** keeps only `<name>.txt`. The audio (`<name>.wav`
and `<name>.tracks/`) goes to the Trash only if the transcript was written, so you can still get it back.

The Homebrew cask installs the helper. Without Homebrew, install it once:

```sh
uv tool install "git+https://github.com/oglimmer/sound-recorder#subdirectory=transcribe"
```

From a clone of this repo, `uv tool install ./transcribe` works too.

The app looks for `sr-transcribe` in the same places as `catap`. Without it, the toggle is off.
Why this model: `docs/decisions/` and the model test in `bench/`.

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
