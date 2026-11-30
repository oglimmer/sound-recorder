---
status: accepted
date: 2026-11-30
decision-makers: Oliver Zimpasser
---

# Two-pass transcription: fast model live, best model on the full file after Stop

## Context and Problem Statement

We want the best transcript quality and also text while recording. A live model sees only a few
seconds of audio at a time, so it is less accurate than a model that reads the full file.

## Decision Drivers

* The saved transcript must be as accurate as possible.
* Text should show up while recording.
* Models must fit in about 8 GB.

## Considered Options

* Two passes: a fast live model for the screen, then the most accurate model on the full WAV after Stop.
* One live model only: its text is the saved transcript.

## Decision Outcome

Chosen option: "Two passes", because only it gives both live text and the best saved transcript.
The models for each pass are picked by a test on real recordings (`bench/`), not by public
leaderboards, which use mostly clean read English.

### Consequences

* Good, because the saved transcript uses full-file context and the strongest model.
* Bad, because the final transcript is ready only some time after Stop.
* Bad, because the live text and the final text can differ.
* Bad, because two models may need memory at the same time when Stop happens.

### Confirmation

`bench/run.py` measures word error rate, speed and memory per model on our own recordings.

## More Information

Open: which languages we need. Qwen3-ASR covers 11 languages in the mlx-audio build, Cohere 14,
Parakeet v3 25 European ones, Whisper 99.
NVIDIA Nemotron 3.5 Transcribe leads the Open ASR Leaderboard (Nov 2026) but is a 30B model and does not fit in 8 GB.
