"""Speaker test: split a recording's "Others" track by voice and transcribe each part.

Usage (with the sr-transcribe environment):
  ~/.local/share/uv/tools/sr-transcribe/bin/python bench/speakers.py <name>.wav [--preset offline] [--words words.txt]

Writes <out>/<stem>.speakers.txt and prints time, memory and speaker counts.
"""

import argparse
import resource
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "transcribe"))
import sr_transcribe as sr  # noqa: E402

DIAR = "mlx-community/Nemotron-3-Diarization"


def peak_gb() -> float:
    return resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1e9  # bytes on macOS


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("wav", type=Path)
    ap.add_argument("--preset", default="offline")
    ap.add_argument("--words", type=Path)
    ap.add_argument("--threshold", type=float, default=0.5)
    ap.add_argument("--out", type=Path, default=Path(__file__).parent / "out")
    a = ap.parse_args()

    from mlx_audio.vad import load as load_diar
    tracks = a.wav.with_suffix(".tracks")
    wave = sr.load_16k(tracks / "others.wav")
    print(f"Others track: {len(wave) / sr.SR / 60:.1f} min")

    t = time.perf_counter()
    diar = load_diar(DIAR, strict=True)
    diar.set_streaming_config(a.preset)
    print(f"Loaded speaker model in {time.perf_counter() - t:.1f} s")
    t = time.perf_counter()
    out = diar.generate(wave, sample_rate=sr.SR, threshold=a.threshold, min_duration=0.3, merge_gap=0.5)
    print(f"Speakers in {time.perf_counter() - t:.1f} s, peak memory {peak_gb():.2f} GB")
    segs = sorted(out.segments, key=lambda s: s.start)
    talk = {}
    for s in segs:
        talk[s.speaker] = talk.get(s.speaker, 0) + s.end - s.start
    for spk, secs in sorted(talk.items()):
        print(f"  Speaker {spk + 1}: {secs / 60:.1f} min in {sum(s.speaker == spk for s in segs)} parts")

    # Join parts of the same speaker with short gaps; cut long ones (the model needs <= 30 s).
    turns = []
    for s in segs:
        if turns and turns[-1][2] == s.speaker and s.start - turns[-1][1] < 1.0:
            turns[-1][1] = max(turns[-1][1], s.end)
        else:
            turns.append([s.start, s.end, s.speaker])
    jobs = []
    for start, end, spk in turns:
        while end - start > 0.2:
            jobs.append((start, min(end, start + 30), spk))
            start += 30
    print(f"{len(turns)} speaker turns, {len(jobs)} parts to transcribe")

    from mlx_audio.stt import load
    words = sr.read_words(a.words)
    model = load(str(sr.local_model()))
    t = time.perf_counter()
    lines = []
    for start, end, spk in jobs:
        text = model.generate(wave[int(start * sr.SR):int(end * sr.SR)], language="English",
                              hotwords=words or None).text.strip()
        if not text or sr.hotword_echo(text, words):
            continue
        if lines and lines[-1][1] == spk and start - lines[-1][3] < 1.5:
            lines[-1][2] += " " + text
            lines[-1][3] = end
        else:
            lines.append([start, spk, text, end])
    print(f"Transcribed in {time.perf_counter() - t:.0f} s, peak memory {peak_gb():.2f} GB")
    a.out.mkdir(exist_ok=True)
    dest = a.out / (a.wav.stem + ".speakers.txt")
    dest.write_text("\n\n".join(f"[{sr.clock(s)}] Speaker {k + 1}: {x}" for s, k, x, _ in lines) + "\n")
    print(f"Wrote {dest}")


if __name__ == "__main__":
    main()
