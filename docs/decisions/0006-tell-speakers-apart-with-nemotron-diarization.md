---
status: accepted
date: 2026-11-30
decision-makers: Oliver Zimpasser
---

# Tell speakers apart with Nemotron 3 Diarization, and let Claude name them

## Context and Problem Statement

ADR-0004 splits "Me" (microphone) from "Others" (output). In a call, "Others" is many people, so
the transcript had one long "Others" block. A commercial meeting tool labels each person. How do
we tell the other speakers apart?

## Decision Drivers

* Audio stays on the Mac.
* Works for meetings of an hour and more, with up to about 8 people.
* Little extra time and memory next to Qwen3-ASR.
* Real names are better than numbers, but a wrong name is worse than a number.

## Considered Options

* Nemotron 3 Diarization (NVIDIA, in mlx-audio) on the "Others" track, Claude names the labels.
* Sortformer v2.1 (4 speakers, in mlx-audio).
* Pauses only (a new line at each pause of 1.5 s, no labels).
* Claude guesses the speakers from the text alone.

## Decision Outcome

Chosen option: "Nemotron 3 Diarization on the Others track, Claude names the labels". The
helper splits the track where the voice changes and transcribes each part as "Speaker N"
(numbered by first arrival). A recording without a microphone track is split the same way.
The Claude step (ADR-0005) also returns names, only where the talk makes them clear.

Test (22 min office hours, 6 other people, 2026-11-30): the model found 6 speakers in 3 s, and
the speaker changes matched the conversation. It kept a long monologue with the right person in
places where the commercial tool split it between two people. Claude named 4 of the 6 and left 2 as
"Speaker N". The whole run took 98 s with about 6.5 GB peak memory. Test script: `bench/speakers.py`.

### Consequences

* Good, because it is local, fast and needs only a 200 MB model.
* Good, because unsure names stay "Speaker N", not a wrong name.
* Bad, because overlapping speech goes to one speaker only. Short parts inside another speaker's
  part are dropped to avoid the same words twice, so a short interjection can be lost.
* Bad, because one person can split into two labels, and more than 8 voices do not fit.
* Bad, because names come from the text only, so the spelling is as spoken ("Robin", not "Robyn").

## Pros and Cons of the Options

### Sortformer v2.1

* Good, because it is the older, more tested model.
* Bad, because it handles only 4 speakers; the test meeting had 6.

### Pauses only

* Good, because it needs no extra model.
* Bad, because it does not say who talks, and a fast speaker change has no pause.

### Claude guesses speakers from text

* Bad, because the text has no voice information; turn changes without a pause are invisible.
