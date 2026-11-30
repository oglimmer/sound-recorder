"""Compare speech-to-text models on your own recordings.

Usage:
  uv run run.py [--lang en] [--models qwen,cohere,...] audio1.wav audio2.wav ...

For each audio file, an optional reference transcript "<file>.ref.txt" next to it
gives the word error rate (WER). Without it, you only get speed and memory.
Each model runs in its own process, so its memory use is measured alone.
Output: out/<model>/<file>.txt and a table in out/results.md.
"""

import argparse
import json
import re
import subprocess
import sys
import time
from pathlib import Path

# name -> (Hugging Face repo, how the model wants the language, or None if it detects it)
MODELS = {
    "qwen3-asr-1.7b": ("mlx-community/Qwen3-ASR-1.7B-8bit", "name"),
    "cohere-transcribe": ("CohereLabs/cohere-transcribe-03-2026", "code"),
    "parakeet-v3": ("mlx-community/parakeet-tdt-0.6b-v3", None),
    "whisper-v3-turbo": ("mlx-community/whisper-large-v3-turbo-asr-fp16", "code"),
}
LANG_NAMES = {"en": "English", "de": "German", "fr": "French", "es": "Spanish", "it": "Italian",
              "pt": "Portuguese", "ja": "Japanese", "ko": "Korean", "zh": "Chinese", "ru": "Russian"}
OUT = Path(__file__).parent / "out"
FILLERS = {"uh", "um", "uhm", "hmm", "mm", "ah", "er", "eh"}


def normalize(text: str) -> str:
    text = text.lower().replace("’", "'")
    text = re.sub(r"[^\w\s']", " ", text)
    # Filler words do not count: some models write them, some do not.
    return " ".join(w for w in text.split() if w not in FILLERS)


def run_one(name: str, lang: str, files: list[str]) -> None:
    """Child process: load one model, transcribe all files, print one JSON line per file."""
    import mlx.core as mx
    import soundfile as sf
    from mlx_audio.stt import load

    repo, lang_style = MODELS[name]
    t = time.perf_counter()
    model = load(repo)
    load_s = time.perf_counter() - t
    kw = {}
    if lang_style == "name":
        kw["language"] = LANG_NAMES.get(lang, lang)
    elif lang_style == "code":
        kw["language"] = lang
    for f in files:
        mx.reset_peak_memory()
        t = time.perf_counter()
        result = model.generate(f, **kw)
        secs = time.perf_counter() - t
        out = OUT / name / (Path(f).stem + ".txt")
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(result.text.strip() + "\n")
        print(json.dumps({"file": f, "load_s": load_s, "secs": secs,
                          "audio_s": sf.info(f).duration,
                          "peak_gb": mx.get_peak_memory() / 1e9, "out": str(out)}), flush=True)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", default="en", help="language code (en, de, ...) or auto")
    ap.add_argument("--models", default=",".join(MODELS), help="comma list from: " + ", ".join(MODELS))
    ap.add_argument("--child", help=argparse.SUPPRESS)
    ap.add_argument("files", nargs="+")
    a = ap.parse_args()
    if a.child:
        return run_one(a.child, a.lang, a.files)

    import jiwer

    rows = []
    for name in a.models.split(","):
        print(f"== {name}", file=sys.stderr, flush=True)
        p = subprocess.run([sys.executable, __file__, "--child", name, "--lang", a.lang, *a.files],
                           capture_output=True, text=True)
        if p.returncode != 0:
            print(p.stderr[-2000:], file=sys.stderr)
            rows.append(f"| {name} | FAILED (see log above) | | | | |")
            continue
        for line in p.stdout.splitlines():
            if not line.startswith("{"):
                continue
            r = json.loads(line)
            ref = Path(r["file"]).with_suffix(".ref.txt")
            wer = "-"
            if ref.exists():
                wer = f"{100 * jiwer.wer(normalize(ref.read_text()), normalize(Path(r['out']).read_text())):.1f} %"
            rows.append(f"| {name} | {Path(r['file']).name} | {wer} | {r['secs'] / r['audio_s']:.3f} "
                        f"| {r['peak_gb']:.1f} | {r['load_s']:.0f} |")
            print(rows[-1], file=sys.stderr, flush=True)

    table = "\n".join(["| Model | File | WER | Time / audio length | Peak memory (GB) | Load (s) |",
                       "|---|---|---|---|---|---|", *rows])
    OUT.mkdir(exist_ok=True)
    (OUT / "results.md").write_text(table + "\n")
    print(table)


if __name__ == "__main__":
    main()
