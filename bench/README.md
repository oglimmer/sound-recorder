# Transcription model test

Finds the most accurate speech-to-text model for our audio. Models must fit in about 8 GB.

## Steps

1. Record 3 real sessions with Sound Recorder (meetings, calls, videos: what you will really use).
2. Cut a 5 min part of each to `bench/samples/`, as 16 kHz mono WAV:
   `ffmpeg -i in.wav -ss 00:10:00 -t 300 -ar 16000 -ac 1 bench/samples/meeting1.wav`
3. Write the correct text of each part to `bench/samples/<name>.ref.txt` (same name as the WAV).
   Write numbers as digits ("1.2", not "one point two"). Case and punctuation do not count.
   Tip: correct the best model's output instead of typing it all.
4. Run: `cd bench && uv run run.py --lang en samples/*.wav` (use `--lang de` for German).
5. Read `bench/out/results.md`. Lower WER is better. "Time / audio length" below 1 is faster than real time.

Models: Qwen3-ASR 1.7B, Cohere Transcribe 2B, Parakeet TDT v3, Whisper large-v3 turbo.
NVIDIA Nemotron 3.5 Transcribe is not in the test: it is a 30B model and does not fit in 8 GB.

## Speaker test

`bench/speakers.py` runs the speaker model (Nemotron 3 Diarization) on the "Others" track of a
recording and writes `out/<name>.speakers.txt`:

```sh
~/.local/share/uv/tools/sr-transcribe/bin/python bench/speakers.py "<recording>.wav" --words ~/Music/Sound\ Recorder/words.txt
```
