"""List the places where the reference and the models disagree, with the time in the audio.

Make the list:  uv run disagree.py samples/meeting1.wav
Apply answers:  uv run disagree.py samples/meeting1.wav --apply "1r, 2p, 3q, 4=some other words"
  r = the reference is right, p = Parakeet is right, q = Qwen is right, =text = all wrong, this is right.
Applying rewrites samples/<name>.ref.txt (the old one is kept as .ref.bak.txt).
"""

import argparse
import difflib
import json
import re
from pathlib import Path

from run import OUT, normalize

OTHERS = {"p": "parakeet-v3", "q": "qwen3-asr-1.7b"}


def pos_maps(ref, other):
    """Map ref positions to other positions: one map for span starts, one for span ends.
    Inserted words sit at one ref position, so starts and ends must be mapped apart."""
    left, right = {}, {}
    ops = difflib.SequenceMatcher(None, ref, other, autojunk=False).get_opcodes()
    for op, i1, i2, j1, j2 in ops:
        if op == "equal":
            for k in range(i2 - i1 + 1):
                left[i1 + k] = right[i1 + k] = j1 + k
    for op, i1, i2, j1, j2 in ops:
        if op != "equal":
            left[i1], right[i2] = j1, j2
    return left, right


def diff_spans(ref, other):
    return [(i1, i2) for op, i1, i2, _, _ in
            difflib.SequenceMatcher(None, ref, other, autojunk=False).get_opcodes() if op != "equal"]


def parakeet_word_times(wav):
    from mlx_audio.stt import load
    result = load("mlx-community/parakeet-tdt-0.6b-v3").generate(wav)
    words, times = [], []
    for s in result.sentences:
        for t in s.tokens:
            if t.text.startswith(" ") or not words:
                words.append(t.text)
                times.append(t.start)
            else:
                words[-1] += t.text
    out_w, out_t = [], []
    for w, t in zip(words, times):
        for n in normalize(w).split():
            out_w.append(n)
            out_t.append(t)
    return out_w, out_t


def make(wav: Path):
    ref_file = wav.with_suffix(".ref.txt")
    ref = normalize(ref_file.read_text()).split()
    texts = {k: normalize((OUT / m / (wav.stem + ".txt")).read_text()).split() for k, m in OTHERS.items()}
    p_words, p_times = parakeet_word_times(str(wav))
    texts["p"] = p_words  # same model, and these words carry times
    maps = {k: pos_maps(ref, v) for k, v in texts.items()}

    spans = sorted(s for v in texts.values() for s in diff_spans(ref, v))
    merged = []
    for s, e in spans:
        if merged and s <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], e)
        else:
            merged.append([s, e])

    items, lines = [], [f"# Disagreements in {wav.name}", "",
                        "Answer per number: r = reference right, p = Parakeet right, q = Qwen right, "
                        "=text if all are wrong.", ""]
    for n, (s, e) in enumerate(merged, 1):
        alt = {k: texts[k][maps[k][0][s]:maps[k][1][e]] for k in texts}
        t = p_times[min(maps["p"][0][s], len(p_times) - 1)] if p_times else 0
        before, after = " ".join(ref[max(0, s - 3):s]), " ".join(ref[e:e + 3])
        items.append({"n": n, "s": s, "e": e, "alt": alt})
        lines.append(f"{n}. [{int(t // 60)}:{int(t % 60):02d}] …{before} **[ ]** {after}…")
        lines.append(f"   - r: {' '.join(ref[s:e]) or '(nothing)'}")
        for k in ("p", "q"):
            lines.append(f"   - {k}: {' '.join(alt[k]) or '(nothing)'}")
    (OUT / f"{wav.stem}.check.md").write_text("\n".join(lines) + "\n")
    (OUT / f"{wav.stem}.check.json").write_text(json.dumps({"ref": ref, "items": items}))
    print("\n".join(lines))


def apply(wav: Path, answers: str):
    data = json.loads((OUT / f"{wav.stem}.check.json").read_text())
    ref, items = data["ref"], {i["n"]: i for i in data["items"]}
    choice = {}
    for part in answers.split(","):
        m = re.fullmatch(r"\s*(\d+)\s*(r|p|q|=.*?)\s*", part)
        if not m:
            raise SystemExit(f"Cannot read answer: {part!r}. Use for example: 1r, 2p, 3q, 4=right words")
        choice[int(m[1])] = m[2]
    for n in sorted(choice, reverse=True):
        it, c = items[n], choice[n]
        if c.startswith("="):
            new = normalize(c[1:]).split()
        elif c in ("p", "q"):
            new = it["alt"][c]
        else:
            continue
        ref[it["s"]:it["e"]] = new
    ref_file = wav.with_suffix(".ref.txt")
    ref_file.with_suffix(".bak.txt").write_text(ref_file.read_text())
    ref_file.write_text(" ".join(ref) + "\n")
    print(f"Updated {ref_file} ({len(choice)} answers applied)")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("wav", type=Path)
    ap.add_argument("--apply")
    a = ap.parse_args()
    apply(a.wav, a.apply) if a.apply else make(a.wav)
