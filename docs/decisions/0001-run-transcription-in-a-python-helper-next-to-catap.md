---
status: accepted
date: 2026-11-30
decision-makers: Oliver Zimpasser
---

# Run transcription in a Python helper next to catap

## Context and Problem Statement

Sound Recorder is a SwiftUI app. It does not touch audio: it starts the `catap` CLI, which records
through a Core Audio process tap and writes a WAV file at Stop. The CLI cannot stream audio
(no stdout or raw PCM option). We want live transcription. Where does the transcription code run,
and how does it get the audio?

## Decision Drivers

* Best transcription quality with models that fit in about 8 GB.
* Keep the build simple: plain `swiftc` with the command line tools, no Xcode, no SwiftPM.
* Keep macOS 14.2 as the minimum version.
* Small change to a working app.

## Considered Options

* Python helper: uses the catap Python API (`on_buffer=` gives live PCM buffers) and mlx-audio for models.
* Native Swift: own Core Audio tap plus FluidAudio (Parakeet on the Neural Engine) or Apple SpeechAnalyzer.
* whisper.cpp server: a local HTTP server that the app sends WAV chunks to.

## Decision Outcome

Chosen option: "Python helper", because it fits how the app works now (start a process, read its
output, SIGINT to stop) and mlx-audio gives access to all strong open models in one package.

### Consequences

* Good, because the Swift side only reads text lines from a process, like it reads catap logs now.
* Good, because we can swap models without changing the app.
* Bad, because users must install one more Python tool, and the first start downloads a large model.
* Bad, because catap's buffers are in the device format (often 48 kHz stereo); the helper must convert to 16 kHz mono.
* Bad, because two processes (app and helper) must agree on a small output protocol.

## Pros and Cons of the Options

### Native Swift

* Good, because it is one app, with no Python, and FluidAudio runs on the Neural Engine at low power.
* Bad, because it means replacing catap with our own tap code, moving the build to SwiftPM,
  and, for SpeechAnalyzer, raising the minimum to macOS 26.
* Bad, because the model choice is limited to what the Swift SDKs support.

### whisper.cpp server

* Good, because it supports 99 languages and is mature.
* Bad, because it is a separate daemon to manage, and Whisper is less accurate than the newest models.
