---
status: accepted
date: 2026-11-30
decision-makers: Oliver Zimpasser
---

# Transcribe after Stop with Qwen3-ASR 1.7B first; live text later

## Context and Problem Statement

ADR-0002 chose two passes: live text while recording, then the best model on the full file.
The model test (`bench/`) is done. We must pick the model for the full-file pass, and decide
whether to build the live pass now.

## Decision Drivers

* Best transcript quality within about 8 GB.
* Ship a working first version fast; live streaming needs changes to the capture path.

## Considered Options

* Qwen3-ASR 1.7B (8-bit, mlx-community/Qwen3-ASR-1.7B-8bit), after Stop only.
* Parakeet TDT v3, after Stop only.
* Build both passes now.

## Decision Outcome

Chosen option: "Qwen3-ASR 1.7B, after Stop only". It had the fewest errors on a real 5 min meeting
(3.7 % WER vs 6.1 % Parakeet and 9.2 % Whisper large-v3 turbo, reference checked by ear at the
disputed places). Parakeet dropped whole phrases several times. The live pass (ADR-0002) is
postponed, not dropped.

### Consequences

* Good, because the app change is small: one more process after Stop, same pattern as catap.
* Good, because the transcript uses the full-file context.
* Bad, because there is no text during the recording yet.
* Bad, because the test used one meeting only, in English. More recordings could change the order.
* Bad, because Cohere Transcribe (a top leaderboard model) was not tested: its weights need a Hugging Face login.

## More Information

Helper: `transcribe/` (`sr-transcribe`), installed with `uv tool install ./transcribe`.
