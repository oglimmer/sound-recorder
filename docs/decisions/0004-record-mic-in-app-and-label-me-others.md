---
status: accepted
date: 2026-11-30
decision-makers: Oliver Zimpasser
---

# Record the microphone in the app and label the transcript "Me" / "Others"

## Context and Problem Statement

In calls (Zoom, Google Meet) the user talks too, but the output device does not carry the user's
own voice. catap records output only. How do we get the user's voice into the recording and
the transcript, and can we tell who said what?

## Decision Drivers

* The microphone must stay usable by the call app (shared, not exclusive).
* No new tools for the user to install.
* The transcript should show who talked.

## Considered Options

* Record the mic in the app (AVAudioEngine), keep two tracks, mix after Stop; transcribe each track apart.
* Record the mic in the app and only mix (one transcript with no speaker labels).
* Speaker diarization (a model that guesses speakers from one mixed track).

## Decision Outcome

Chosen option: "Two tracks, transcribe each apart", because the split by track is exact for
"Me" vs "Others" and needs no extra model besides a voice activity detector (Silero, already in mlx-audio).

### Consequences

* Good, because the labels are reliable with headphones, and macOS shares the mic with the call app.
* Bad, because with speakers (no echo cancelling) the mic also records the others: their words show up twice, once as "Me".
* Bad, because "Others" is one label for everybody on the call.
* Bad, because transcribing short parts one by one is slower (about 8 min per hour vs about 2.5 min) and has less context.
* Bad, because the two tracks run on different device clocks; over long calls they can drift apart a little.
* Bad, because release builds now need the `com.apple.security.device.audio-input` entitlement (`entitlements.plist`).

### Confirmation

`Tests/main.swift` checks the mix offset and length. A test with a fake mic track gave "Me" parts at the right times.
