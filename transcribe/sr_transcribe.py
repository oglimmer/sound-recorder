"""Transcribe a WAV file with Qwen3-ASR 1.7B and write the text next to it.

Usage: sr-transcribe <file.wav> [--language English] [--words words.txt] [--claude /path/to/claude]
       sr-transcribe <file.txt> --claude /path/to/claude   (only fix names and terms in a transcript)
       sr-transcribe <file.txt> --summary --claude /path/to/claude   (write meeting notes to <file>.summary.md)
       sr-transcribe <file.txt> --followups --claude /path/to/claude   (write my follow-ups to <file>.followups.json)
       sr-transcribe <file.txt> --edit "<what to change>" --claude /path/to/claude   (change the transcript as asked)
       sr-transcribe <file.txt> --ask "<question>" --answer out.md --claude /path/to/claude   (answer from the text)
       sr-transcribe --info   (prints the model and where it is stored, as JSON)

Writes <file>.txt. Prints short status lines for the Sound Recorder log. A line that starts
with "Problem: " is a problem that did not stop the run; the app shows it in red.

--words: a word list (names, product and team names, acronyms), one per line. The speech model
gets them as hot words, so it spells them right. With --claude, Claude adds new words to it.
--claude: after the transcript, Claude finds misheard names and terms and fixes only those places.
The text goes to Claude (Anthropic); see docs/decisions/0005-*.md.
--summary: Claude writes meeting notes (summary, decisions, action items) from a transcript.
--prompt NAME=TEXT: use TEXT instead of a built-in system prompt (fix, summary, followups, edit, ask).
--default-prompts prints the built-in ones as JSON. The app passes the ones the user changed in Settings.
--skill NAME=SKILL: the step NAME (as in --prompt) runs the user's Claude skill SKILL instead of its prompt.
The skill gets copies of the meeting files in an empty folder, and must give the same answer as the prompt
(the JSON steps keep their --json-schema).
--allow TOOL: a tool the skill may use (repeatable). Without any, it can only read the meeting files.
--followups: Claude finds the follow-ups for the person who recorded ("Me"): tasks to do and things
to chase (kind "action"), points for the next 1:1 with someone ("oneonone") and notes about
someone ("note"). The app shows them for the user to confirm.
--people: with --followups, a person the user has 1:1s with (the notes in Wisp's People/ folder), so
Claude spells them the same way.
--edit: Claude changes the transcript as the user asks (exact replacements only). The old text is
kept as <file>.original.txt. Used before a meeting goes to the archive, and in the archive.
--also: more files for --edit and --ask, for example the meeting notes. --edit changes them too.
--ask: Claude answers a question from the transcript (and --also files) and writes the answer to
--answer. No file changes.

A speaker model splits the audio by voice: "Speaker 1", "Speaker 2", ... (up to 8). If
<file>.tracks/tracks.json exists (the app recorded the microphone too), the microphone track is
"Me" and only the other track is split. With --claude, Claude puts in names it is sure of.
The model was picked by the test in bench/ (see docs/decisions/0003-*.md).
"""

import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

MODEL = "mlx-community/Qwen3-ASR-1.7B-8bit"
MODEL_NAME = "Qwen3-ASR 1.7B (8-bit)"
# Tells speakers apart (up to 8), see docs/decisions/0006-*.md.
DIAR_MODEL = "mlx-community/Nemotron-3-Diarization"


def say(msg: str) -> None:
    print(msg, flush=True)


SR = 16000
PAUSE_SECONDS = 1.5


def clock(t: float) -> str:
    t = int(max(0, t))
    h, m, sec = t // 3600, t % 3600 // 60, t % 60
    return f"{h}:{m:02d}:{sec:02d}" if h else f"{m:02d}:{sec:02d}"


def load_16k(path: Path):
    import numpy as np
    from mlx_audio.audio_io import read
    audio, _ = read(str(path), dtype="float32", sample_rate=SR, nchannels=1)
    return np.asarray(audio, dtype=np.float32).reshape(-1)


def speech_parts(wave):
    """Speech parts as (start, end) sample ranges, at most 30 s each (Silero VAD)."""
    from mlx_audio.stt.models.cohere_asr.vad import SileroMlxBackend, SpeechRun, merge_runs
    vad, step, found = SileroMlxBackend(), 4096 * 2400, []  # ~10 min, whole 256 ms VAD blocks
    # The VAD keeps one Metal buffer per 32 ms; a whole long recording (seen: 3.8 h) passes
    # Metal's buffer limit. Parts that touch at a cut are joined again by merge_runs.
    for off in range(0, len(wave), step):
        found += [SpeechRun(r.start_sample + off, r.end_sample + off) for r in vad.detect_speech(wave[off:off + step])]
    runs = merge_runs(found, SR, merge_gap_s=1.0, max_chunk_s=30.0)
    return [(r.start_sample, r.end_sample) for r in runs]


def read_words(path: Path | None) -> list[str]:
    """Words from the list: one per line, "#" starts a comment."""
    if not path or not path.is_file():
        return []
    words = (line.split("#", 1)[0].strip() for line in path.read_text(encoding="utf-8").splitlines())
    return list(dict.fromkeys(w for w in words if w))


WORDS_HEADER = """# Words for Sound Recorder: names, product and team names, acronyms. One per line.
# The speech model gets them as hints. "Fix names and terms with Claude" adds new ones.
# Edit freely. Lines that start with # are skipped.
"""


def add_words(path: Path, new: list[str]) -> list[str]:
    """Appends words that are not in the list yet (any case). Returns the added words."""
    have = {w.casefold() for w in read_words(path)}
    added = []
    for w in (w.strip() for w in new):
        if w and "\n" not in w and len(w) <= 60 and w.casefold() not in have:
            have.add(w.casefold())
            added.append(w)
    if added:
        old = path.read_text(encoding="utf-8") if path.is_file() else WORDS_HEADER
        if not old.endswith("\n"):
            old += "\n"
        tmp = path.with_suffix(".part")
        tmp.write_text(old + "\n".join(added) + "\n", encoding="utf-8")
        tmp.replace(path)
    return added


FIX_MODEL = "opus"  # Opus found more errors than Sonnet and guessed less (test on 2026-11-30).
FIX_SCHEMA = {
    "type": "object",
    "properties": {
        "fixes": {"type": "array", "items": {
            "type": "object",
            "properties": {"old": {"type": "string"}, "new": {"type": "string"}},
            "required": ["old", "new"]}},
        "words": {"type": "array", "items": {"type": "string"}},
        "speakers": {"type": "array", "items": {
            "type": "object",
            "properties": {"label": {"type": "string"}, "name": {"type": "string"}},
            "required": ["label", "name"]}},
    },
    "required": ["fixes", "words", "speakers"],
}
FIX_PROMPT = """You fix speech recognition errors in a meeting transcript. Return JSON only.
fixes: misheard names, product names, team names, company terms and acronyms, and words that are \
clearly misheard (they make no sense where they are). Use the whole meeting and the known words as \
context: a term spelled right in one place shows how to fix it in another. "old" is copied exactly \
from the transcript, with enough words around it that it only matches the wrong place. "new" is the \
same text with only the error fixed. Do not fix grammar, style, repeated words or filler words. Do \
not change timestamps or speaker labels. If you are not sure what was said, leave it.
words: new terms for a word list that helps the speech model next time. Strict rules:
- Only names of this company's products, teams, bots, internal tools and internal acronyms, and \
rare product names a speech model would likely misspell.
- Only if you are sure of the spelling (it is in the known words, or the meeting makes it clear).
- No people's names. No well-known words, products, companies or acronyms (for example AWS, S3, \
Zoom, Slack, Notion, GitLab, Kubernetes, Google Meet). No normal dictionary words.
- No terms already in the known words.
Most meetings add 0 to 3 words. When in doubt, leave it out.
speakers: names for labels like "Speaker 2". "Me" is the person who recorded; never rename it. \
Give a name only when the talk makes it clear, for example: someone says "Hi, Robin" or "Marco, \
you're muted" and that speaker answers next; "thank you, Roman" right after that speaker talked; \
someone introduces themselves. Use the first name as spoken. One name per label, and no name for \
two labels. If you are not sure, leave the label out."""
MAX_NEW_WORDS = 5  # a safety cap per run, so one bad answer cannot flood the list


def fix_with_claude(claude: str, text: str, words: list[str]):
    """Asks Claude for exact replacements, so it cannot drop or rewrite anything else, and for
    speaker names. Returns (fixed text, applied fixes, words Claude found, {label: name})."""
    known = ", ".join(words) if words else "(none yet)"
    r = call_claude(claude, "fix", FIX_MODEL, f"Known words: {known}", text, "The transcript follows on stdin.",
                    {"transcript.txt": text}, FIX_SCHEMA)
    try:
        out = json.loads(r.stdout)
    except json.JSONDecodeError:
        raise RuntimeError((r.stderr or r.stdout).strip()[:300] or f"exit {r.returncode}")
    if out.get("is_error") or not isinstance(out.get("structured_output"), dict):
        raise RuntimeError(str(out.get("result") or out.get("subtype") or "no result")[:300])
    data = out["structured_output"]
    applied = []
    for f in data.get("fixes", []):
        old, new = str(f.get("old", "")), str(f.get("new", ""))
        if old and old != new and old in text:
            text = text.replace(old, new)
            applied.append((old, new))
    names = {}
    for sp in data.get("speakers", []):
        label, name = str(sp.get("label", "")).strip(), str(sp.get("name", "")).strip()
        if re.fullmatch(r"Speaker \d+", label) and name and name != "Me" and name not in names.values():
            names[label] = name
    for label, name in names.items():
        text = re.sub(rf"^(\[[\d:]+\]) {label}:", rf"\1 {name}:", text, flags=re.M)
    return text, applied, [str(w) for w in data.get("words", [])], names


SUMMARY_MODEL = "opus"
SUMMARY_PROMPT = """You write the notes of a meeting from its transcript. The reader may not have been \
in the meeting. In two minutes they must know what was decided, who does what, and what is still open.

About the transcript:
- It comes from speech recognition. Some words are misheard. Read past clear errors and never copy \
them; the known words show how names and terms are spelled. If you cannot tell what was said, leave it out.
- Lines are "[mm:ss] Label: text". "Me" is the person who recorded the meeting. "Speaker N" is \
another person whose name is not known; use the real name only when the talk makes it clear. \
"Others" is one or more other people.
- Two people can talk at the same time, so a few lines can be out of order.

Write Markdown in the main language of the meeting (a German meeting gets German notes, headings \
too). Use this form, and leave out a section that would be empty:

# <title: what the meeting was about, in a few words>
<date and time> · <length> · <people, by name or label>

## Summary
Two to four sentences: why the meeting happened and what came out of it.

## Decisions
- One line per decision. [mm:ss]

## Action items
- [ ] **Owner**: task, due date if one was said. [mm:ss]

## Discussion
### <topic>
- Facts, numbers, arguments, concerns, and who said them where it matters.

## Open questions
- Questions with no answer, risks, things to check later.

Rules:
- Use only what the transcript says. Never make up owners, dates, numbers or decisions. Mark \
doubt with "(unclear)", in the language of the notes.
- A decision is something people agreed on. A proposal or an idea is not a decision; it goes \
to Discussion or Open questions.
- An action item is a task that someone took or was given. Owner "Me" if the recorder took it. \
Owner "(open)" if nobody took it.
- Order Discussion topics as they came up. For a stand-up or status round, make one topic per person instead.
- Keep names, numbers, dates and terms exact.
- Leave out greetings, small talk and call trouble ("you are muted"), unless it changed something.
- Fit the length to the meeting: a 5 minute call gets a few lines, an hour gets more. Write \
short bullets, not prose. No filler such as "The team discussed".
- Give the notes only: no text before or after them, no code fence."""


def meeting_facts(txt: Path, text: str) -> str:
    """Start time (from the file name, which is in UTC), length and speaker labels, for the summary."""
    facts = []
    m = re.search(r"(\d{4}-\d{2}-\d{2})T(\d{2})(\d{2})(\d{2})", txt.stem)
    if m:
        start = dt.datetime.fromisoformat(f"{m[1]}T{m[2]}:{m[3]}:{m[4]}+00:00").astimezone()
        facts.append(f"Start: {start:%Y-%m-%d %H:%M}, {start:%A} (local time)")
    stamps = re.findall(r"^\[(?:(\d+):)?(\d+):(\d+)\]", text, flags=re.M)
    if stamps:
        h, mi, se = stamps[-1]
        facts.append(f"Length: about {max(1, round((int(h or 0) * 3600 + int(mi) * 60 + int(se)) / 60))} min")
    labels = list(dict.fromkeys(re.findall(r"^\[[\d:]+\] ([^:\n]+):", text, flags=re.M)))
    if labels:
        facts.append("Labels in the transcript: " + ", ".join(labels))
    facts.append(f"Recorded from: {txt.stem[:m.start()].rstrip('-') if m else txt.stem}")
    return "\n".join(facts)


def summarize_file(txt: Path, claude: str, words: list[str]) -> None:
    """Writes <file>.summary.md with meeting notes by Claude. Exits non-zero on failure."""
    say("Writing the summary with Claude...")
    t = time.perf_counter()
    text = txt.read_text(encoding="utf-8")
    if not text.strip():
        sys.exit("Problem: the transcript is empty, so there is nothing to summarize.")
    known = ", ".join(words) if words else "(none)"
    facts = f"{meeting_facts(txt, text)}\nKnown words: {known}"
    r = call_claude(claude, "summary", SUMMARY_MODEL, facts, text, "The transcript follows on stdin.", {txt.name: text})
    try:
        out = json.loads(r.stdout)
    except json.JSONDecodeError:
        sys.exit(f"Problem: Claude could not write the summary. ({(r.stderr or r.stdout).strip()[:300] or r.returncode})")
    notes = str(out.get("result") or "").strip()
    if out.get("is_error") or not notes:
        sys.exit(f"Problem: Claude could not write the summary. ({str(out.get('result') or out.get('subtype'))[:300]})")
    notes = re.sub(r"^```(?:markdown|md)?\n(.*)\n```$", r"\1", notes, flags=re.S)  # in case it adds a fence
    dest = txt.with_suffix(".summary.md")
    tmp = dest.with_suffix(".part")
    tmp.write_text(notes + "\n", encoding="utf-8")
    tmp.replace(dest)
    say(f"Summary in {time.perf_counter() - t:.0f} s: {dest}")


FOLLOWUP_SCHEMA = {
    "type": "object",
    "properties": {
        "followups": {"type": "array", "items": {
            "type": "object",
            "properties": {
                "kind": {"type": "string", "enum": ["action", "oneonone", "note"]},
                "person": {"type": "string"},
                "text": {"type": "string"},
                "due": {"type": "string"},
                "due_date": {"type": "string"},
                "at": {"type": "string"},
                "quote": {"type": "string"},
            },
            "required": ["kind", "person", "text", "due", "due_date", "at", "quote"]}},
    },
    "required": ["followups"],
}
FOLLOWUP_PROMPT = """You find the follow-ups of one person in a meeting transcript: the person who \
recorded the meeting. Return JSON only.

About the transcript: it comes from speech recognition, so some words are misheard; the known words \
show how names and terms are spelled. Lines are "[mm:ss] Label: text". "Me" is the person who \
recorded. "Speaker N" is another person whose name is not known.

There are three kinds of follow-ups (kind):

"action": something Me has to do after the meeting:
- a task Me took, or one someone gave to Me;
- something Me promised: to send, check, write, decide, ask or tell someone;
- something another person promised to Me that Me should chase (write it as "Get ... from ...").

"oneonone": a point Me should bring up in the next 1:1 (one-on-one meeting) with one person: \
feedback to give, praise, a concern, a career or growth topic, something to ask them about or to \
follow up on with them. Only when the talk gives a clear reason to raise it with that person.

"note": a note about one person for Me's 1:1 notes on them: what they said about their work, \
their mood, their plans, their situation; how they like to work, what they care about, what they \
are good at. Not general facts of the meeting; those are in the meeting notes. Most useful in a 1:1 meeting with that person. Short and \
factual; leave out what is already an action or a 1:1 point.

For each one:
- kind: "action", "oneonone" or "note".
- person: for "oneonone" and "note", the person it is about, by name. Use the spelling from the \
list of 1:1 people when it is one of them. "" if the name is not known (only a "Speaker N" label). \
For "action", the person it is for or from, else "".
- text: one short line that makes sense without the meeting. An action starts with a verb: what, \
and for or from whom. Write it in the main language of the meeting. Keep names, numbers and terms exact.
- due: for an action, the due date or time as it was said ("Friday", "end of the month"), else "".
- due_date: that day as YYYY-MM-DD, worked out from the meeting's start date and weekday ("Friday" \
is the next Friday after the meeting; "end of the month" is its last day). "" if no due date was \
said or the day is unclear, and for the other kinds.
- at: the time stamp where it was said, as "mm:ss" or "h:mm:ss", else "".
- quote: the words in the transcript that show it, copied exactly, at most 25 words.

Rules:
- Use only what the transcript says. Never make up tasks, people, opinions or dates.
- Not tasks of other people, unless Me has to chase them. Not ideas nobody took on.
- If there is no "Me" label, take only what is clearly meant for the person who recorded.
- Never a 1:1 point or note about Me.
- One item per point; merge repeats. Most meetings have 0 to 5 actions and 0 to 3 of each other \
kind. When in doubt, leave it out."""


def followups_file(txt: Path, claude: str, words: list[str], people: list[str] | None = None) -> None:
    """Writes <file>.followups.json: the follow-ups for "Me" found by Claude (actions, and notes and
    points for the 1:1s with `people` and others). Exits non-zero on failure."""
    say("Finding your follow-ups with Claude...")
    t = time.perf_counter()
    text = txt.read_text(encoding="utf-8")
    dest = txt.with_suffix(".followups.json")
    found = []
    if text.strip():
        known = ", ".join(words) if words else "(none)"
        one_on_ones = ", ".join(people) if people else "(none)"
        r = call_claude(claude, "followups", SUMMARY_MODEL,
                        f"{meeting_facts(txt, text)}\nKnown words: {known}\nPeople Me has 1:1s with: {one_on_ones}", text,
                        "The transcript follows on stdin.", {txt.name: text}, FOLLOWUP_SCHEMA)
        try:
            out = json.loads(r.stdout)
        except json.JSONDecodeError:
            sys.exit(f"Problem: Claude could not find the follow-ups. ({(r.stderr or r.stdout).strip()[:300] or r.returncode})")
        data = out.get("structured_output")
        if out.get("is_error") or not isinstance(data, dict):
            sys.exit(f"Problem: Claude could not find the follow-ups. ({str(out.get('result') or out.get('subtype'))[:300]})")
        for f in data.get("followups", []):
            item = {k: str(f.get(k, "")).strip() for k in ("kind", "person", "text", "due", "due_date", "at", "quote")}
            if item["kind"] == "takeaway":
                item["kind"] = "note"
            if item["kind"] not in ("action", "oneonone", "note"):
                item["kind"] = "action"
            if re.fullmatch(r"(Me|Speaker \d+|Others)", item["person"]):
                item["person"] = ""
            if item["kind"] != "action" or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", item["due_date"]):
                item["due_date"] = ""
            if item["text"]:
                found.append(item)
    tmp = dest.with_suffix(".part")
    tmp.write_text(json.dumps({"followups": found}, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    tmp.replace(dest)
    say(f"Follow-ups: {len(found)} in {time.perf_counter() - t:.0f} s")
    for f in found:
        about = f" ({f['person']})" if f["person"] else ""
        say(f"  {f['kind']}{about}: {f['text']}")


def hotword_echo(text: str, words: list[str]) -> bool:
    """True if the text is the hot word list itself. On quiet audio the model can write out its
    hints (seen: "Dashly, DataCo, Bricks, Flowly, ..."). Such text is dropped."""
    if not words:
        return False
    known = {w.casefold() for w in words}
    items = [i.strip(" .!?;:").casefold() for i in text.split(",")]
    items = [i for i in items if i]
    hits = sum(i in known for i in items)
    return hits >= 3 and hits >= 0.6 * len(items)


def speaker_parts(diar, wave) -> list[tuple[int, int, int]]:
    """Speech parts as (start, end, speaker) sample ranges, at most 30 s each, from the speaker model.
    Speakers are numbered from 0 in the order they first talk."""
    out = diar.generate(wave, sample_rate=SR, threshold=0.5, min_duration=0.3, merge_gap=0.5)
    segs = sorted(out.segments, key=lambda g: g.start)

    def covered(g) -> bool:
        # A short part inside another speaker's part is mostly the same audio (people talk at the
        # same time); transcribing it gives the same words twice.
        if g.end - g.start >= 1.0:
            return False
        return any(o.speaker != g.speaker and o.start <= g.start + 0.1 and o.end >= g.end - 0.1 for o in segs)

    turns = []  # [start s, end s, speaker]
    for g in segs:
        if covered(g):
            continue
        if turns and turns[-1][2] == g.speaker and g.start - turns[-1][1] < 1.0:
            turns[-1][1] = max(turns[-1][1], g.end)
        else:
            turns.append([g.start, g.end, g.speaker])
    parts = []
    for a, b, spk in turns:
        while b - a > 0.2:
            parts.append((int(a * SR), int(min(b, a + 30) * SR), spk))
            a += 30
    return parts


def load_diarizer():
    """The speaker model, or None if it cannot load. Downloads it once (about 200 MB)."""
    from huggingface_hub import snapshot_download
    from mlx_audio.vad import load
    try:
        try:
            path = snapshot_download(DIAR_MODEL, local_files_only=True)
        except Exception:
            say("Downloading the speaker model (once, about 200 MB)...")
            path = snapshot_download(DIAR_MODEL)
        diar = load(path, strict=True)
        diar.set_streaming_config("offline")
        return diar
    except Exception as e:  # noqa: BLE001 - without it, the transcript still works
        say(f"Problem: the speaker model could not load, so speakers are not told apart. ({e})")
        return None


def transcribe_parts(model, sources, language: str | None, words: list[str]) -> str:
    """sources: (label, 16 kHz audio, start in the final file). A label of None means the track
    has several people: the speaker model splits it into "Speaker 1", "Speaker 2", ...
    Returns lines like "[01:23] Me: ..." in time order."""
    jobs = []  # (time in the final file, label, audio)
    diar = None
    for label, wave, offset in sources:
        if label is None:
            diar = diar or load_diarizer()
        if label is None and diar is not None:
            parts = speaker_parts(diar, wave)
            if parts:
                say(f"Speakers: {len({p[2] for p in parts})}")
            for s, e, spk in parts:
                jobs.append((s / SR + offset, f"Speaker {spk + 1}", wave[s:e]))
        else:
            for s, e in speech_parts(wave):
                jobs.append((s / SR + offset, label or "Others", wave[s:e]))
    jobs.sort(key=lambda j: j[0])
    if not jobs:
        return ""
    if language is None:
        # Short parts can fool language detection, so detect once on the longest part.
        longest = max(jobs, key=lambda j: len(j[2]))
        language = model.generate(longest[2]).language or None
        if isinstance(language, list):
            language = language[0] if language else None
        if language:
            say(f"Language: {language}")
    say(f"Transcribing {len(jobs)} speech parts...")
    turns = []  # [time, label, text, end time]
    for i, (t, name, audio) in enumerate(jobs, 1):
        text = model.generate(audio, language=language, hotwords=words or None).text.strip()
        end = t + len(audio) / SR
        if hotword_echo(text, words):
            say(f"  Dropped the word list echo at {clock(t)}")
            text = ""
        if text:
            # Same speaker: one paragraph, but a pause starts a new line ("Me" never splits).
            if turns and turns[-1][1] == name and (name == "Me" or t - turns[-1][3] < PAUSE_SECONDS):
                turns[-1][2] += " " + text
                turns[-1][3] = end
            else:
                turns.append([t, name, text, end])
        if i % max(1, len(jobs) // 10) == 0:
            say(f"  {i}/{len(jobs)}")
    return "\n\n".join(f"[{clock(t)}] {name}: {text}" for t, name, text, _ in turns)


def transcribe_tracks(model, tracks: Path, language: str | None, words: list[str]) -> str:
    """The app recorded the microphone too: "Me" from mic.wav, the others split by speaker."""
    meta = json.loads((tracks / "tracks.json").read_text())
    shift = float(meta.get("trim_start", 0))
    return transcribe_parts(model, [
        (None, load_16k(tracks / meta["others"]), -shift),
        ("Me", load_16k(tracks / meta["me"]), float(meta["me_offset"]) - shift),
    ], language, words)


def local_model():
    """Path of the downloaded model, or None. Makes no network call."""
    from huggingface_hub import snapshot_download
    from mlx_audio.utils import DEFAULT_ALLOW_PATTERNS
    try:
        return Path(snapshot_download(MODEL, local_files_only=True, allow_patterns=DEFAULT_ALLOW_PATTERNS))
    except Exception:
        return None


def info() -> None:
    """For the app: the model and where it is stored. A list, so the app can offer a choice later."""
    from huggingface_hub.constants import HF_HUB_CACHE
    path = local_model()
    # The snapshot folder holds links into blobs/; the model folder holds both.
    folder = path.parent.parent if path else Path(HF_HUB_CACHE) / ("models--" + MODEL.replace("/", "--"))
    # Files are links, possibly into a cache shared by all models: count each real file once.
    size = sum(f.stat().st_size for f in {f.resolve() for f in path.rglob("*")} if f.is_file()) if path else 0
    print(json.dumps({"models": [{"id": MODEL, "name": MODEL_NAME, "path": str(folder),
                                  "downloaded": path is not None, "bytes": size}]}))


EDIT_PROMPT = """You change a meeting transcript, and sometimes its meeting notes, the way the \
user asks. You get the user's request and the documents. Each document starts with a line \
"=== <file name> ===". That line is not part of the document.

Give the changes as exact replacements:
- "old" is a piece of a document, copied exactly (same spelling, case and spaces). Never \
include a "=== ... ===" line.
- "new" is the text that goes in its place. "" deletes it. To delete whole lines, include the \
line break at the end of "old".
- Each change replaces every place where "old" occurs, in every document. Make "old" long \
enough that it matches only the places you mean (for a name, add the words around it when the \
name is also part of other words). A name fix usually needs a change for each spelling and \
form, in the transcript and in the notes.
- Change only what the request asks for. In the transcript, keep the "[mm:ss] Label:" form of each line.
- If the request cannot be done with replacements, or nothing needs a change, give no changes \
and say why in "note"."""
EDIT_SCHEMA = {
    "type": "object",
    "properties": {
        "changes": {"type": "array", "items": {
            "type": "object",
            "properties": {"old": {"type": "string"}, "new": {"type": "string"}},
            "required": ["old", "new"],
        }},
        "note": {"type": "string"},
    },
    "required": ["changes"],
}


def apply_changes(text: str, changes) -> tuple[str, list[tuple[str, str, int]]]:
    """Applies exact replacements in order. Returns the text and (old, new, count) for each one that matched."""
    applied = []
    for c in changes:
        old, new = str(c.get("old", "")), str(c.get("new", ""))
        n = text.count(old) if old and old != new else 0
        if n:
            text = text.replace(old, new)
            applied.append((old, new, n))
    return text, applied


def documents(files: list[Path]) -> str:
    """The files for Claude, each after a "=== <name> ===" line."""
    return "\n\n".join(f"=== {f.name} ===\n{f.read_text(encoding='utf-8')}" for f in files)


def edit_file(txt: Path, claude: str, request: str, words: list[str], also: list[Path] | None = None) -> None:
    """Changes the transcript (and the `also` files) as the user asks. Keeps the old text of each
    changed file in <file>.original<suffix>. Exits non-zero on failure."""
    files = [txt] + [f for f in (also or []) if f.is_file()]
    say("Changing the text with Claude...")
    t = time.perf_counter()
    texts = [f.read_text(encoding="utf-8") for f in files]
    known = ", ".join(words) if words else "(none)"
    r = call_claude(claude, "edit", FIX_MODEL, f"The user's request:\n{request}\n\nKnown words: {known}", documents(files),
                    "The documents follow on stdin.", dict(zip((f.name for f in files), texts)), EDIT_SCHEMA)
    try:
        out = json.loads(r.stdout)
    except json.JSONDecodeError:
        sys.exit(f"Problem: Claude could not change the text. ({(r.stderr or r.stdout).strip()[:300] or r.returncode})")
    data = out.get("structured_output")
    if out.get("is_error") or not isinstance(data, dict):
        sys.exit(f"Problem: Claude could not change the text. ({str(out.get('result') or out.get('subtype'))[:300]})")
    if data.get("note"):
        say(f"Claude: {data['note']}")
    total = 0
    for f, text in zip(files, texts):
        new, applied = apply_changes(text, data.get("changes", []))
        if not applied:
            continue
        original = f.with_suffix(".original" + f.suffix)
        if not original.exists():  # a second edit keeps the first original
            original.write_text(text, encoding="utf-8")
        write_text(f, new)
        total += sum(n for _, _, n in applied)
        say(f"{f.name}:")
        for old, new_, n in applied:
            say(f"  {old.strip()[:80]!r} -> {new_.strip()[:80]!r} ({n}x)")
    say(f"Claude changed {total} places in {time.perf_counter() - t:.0f} s")


ASK_PROMPT = """You answer a question about one meeting. You get the question and the meeting's \
documents: the transcript, and the meeting notes if there are any. Each document starts with a \
line "=== <file name> ===".

- Answer from the documents only. If they do not have the answer, say so.
- Speaker labels such as "Speaker 1" are not names. "Me" is the person who recorded the meeting.
- Answer in the language of the question. Use Markdown. Keep it short: lead with the answer.
- Give the answer only: no text before or after it, no code fence."""

# The system prompts by name. --prompt NAME=TEXT replaces one for this run.
PROMPTS = {"fix": FIX_PROMPT, "summary": SUMMARY_PROMPT, "followups": FOLLOWUP_PROMPT, "edit": EDIT_PROMPT,
           "ask": ASK_PROMPT}

# From --skill and --allow: the steps that run a user's Claude skill instead of their prompt.
SKILLS: dict[str, str] = {}
ALLOW: list[str] = []
# What a skill must answer in each step. The JSON steps also get the step's --json-schema.
SKILL_ANSWER = {
    "fix": "Answer in the JSON form: fixes = exact replacements in the transcript (old copied exactly, new); "
           'words = new terms for the word list; speakers = names for labels like "Speaker 2".',
    "summary": "Reply with the meeting notes only, in Markdown.",
    "followups": 'Answer in the JSON form: followups = the follow-ups of "Me", each with kind (action, oneonone '
                 'for a point for the next 1:1 with someone, or note about someone), person (name or ""), '
                 'text, due, due_date (YYYY-MM-DD or ""), at (mm:ss) and quote (words copied exactly from the transcript).',
    "edit": "Answer in the JSON form: changes = exact replacements (old copied exactly from a file, new); "
            "note = why, if nothing changes.",
    "ask": "Reply with the answer only, in Markdown.",
}


def skill_cmd(claude: str, skill: str, model: str, request: str, schema: dict | None = None) -> list[str]:
    """The claude command for a skill. The user's settings load (else the skill is not found), and with
    them their allow rules. So --tools keeps only reading tools and the --allow ones, and no connector
    loads unless an --allow tool is one (mcp__...)."""
    built_in = ["Skill", "Read", "Glob", "Grep"] + [t.split("(")[0] for t in ALLOW if not t.startswith("mcp__")]
    strict = [] if any(t.startswith("mcp__") for t in ALLOW) else ["--strict-mcp-config"]
    return [claude, "-p", "--model", model, "--no-session-persistence", "--output-format", "json",
            *(["--json-schema", json.dumps(schema)] if schema else []),
            "--tools", ",".join(built_in), *strict, "--allowedTools", "Skill", *ALLOW, "--", f"/{skill.lstrip('/')} {request}"]


def call_claude(claude: str, step: str, model: str, request: str, stdin_text: str, stdin_note: str,
                files: dict[str, str], schema: dict | None = None) -> subprocess.CompletedProcess:
    """Runs one step: with its system prompt (no tools, the text on stdin), or with the user's skill
    (copies of `files` in an empty folder that it may read). Returns claude's --output-format json run."""
    with tempfile.TemporaryDirectory() as empty:  # also so Claude sees no project files or CLAUDE.md
        if SKILLS.get(step):
            say(f"Using the skill {SKILLS[step]}...")
            for name, text in files.items():
                (Path(empty) / name).write_text(text, encoding="utf-8")
            cmd = skill_cmd(claude, SKILLS[step], model, f"{request}\n\nThe files are in this folder: "
                            f"{', '.join(files)}. {SKILL_ANSWER[step]}", schema)
            stdin_text = ""
        else:
            cmd = [claude, "-p", "--model", model, "--tools", "", "--strict-mcp-config", "--setting-sources", "",
                   "--no-session-persistence", "--output-format", "json",
                   *(["--json-schema", json.dumps(schema)] if schema else []),
                   "--system-prompt", PROMPTS[step], f"{request}\n\n{stdin_note}"]
        return subprocess.run(cmd, input=stdin_text, capture_output=True, text=True, cwd=empty, timeout=900)


def ask_file(txt: Path, claude: str, question: str, answer: Path, also: list[Path] | None = None) -> None:
    """Writes Claude's answer to `question` about the transcript (and the `also` files) to `answer`.
    Changes no other file. Exits non-zero on failure."""
    files = [txt] + [f for f in (also or []) if f.is_file()]
    say("Asking Claude...")
    t = time.perf_counter()
    facts = f"{meeting_facts(txt, txt.read_text(encoding='utf-8'))}\n\nThe question:\n{question}"
    r = call_claude(claude, "ask", SUMMARY_MODEL, facts, documents(files), "The documents follow on stdin.",
                    {f.name: f.read_text(encoding="utf-8") for f in files})
    try:
        out = json.loads(r.stdout)
    except json.JSONDecodeError:
        sys.exit(f"Problem: Claude could not answer. ({(r.stderr or r.stdout).strip()[:300] or r.returncode})")
    text = str(out.get("result") or "").strip()
    if out.get("is_error") or not text:
        sys.exit(f"Problem: Claude could not answer. ({str(out.get('result') or out.get('subtype'))[:300]})")
    text = re.sub(r"^```(?:markdown|md)?\n(.*)\n```$", r"\1", text, flags=re.S)
    answer.write_text(text + "\n", encoding="utf-8")
    say(f"Answer in {time.perf_counter() - t:.0f} s")


def main() -> None:
    ap = argparse.ArgumentParser(prog="sr-transcribe", description=__doc__.splitlines()[0])
    ap.add_argument("wav", type=Path, nargs="?", help="the recording, or a .txt transcript to fix with --claude")
    ap.add_argument("--language", help="for example English or German (default: detect)")
    ap.add_argument("--info", action="store_true", help="print the model and where it is stored, as JSON")
    ap.add_argument("--words", type=Path, help="word list file (hot words); created if missing")
    ap.add_argument("--claude", help="path of the claude CLI: fix names and terms after the transcript")
    ap.add_argument("--summary", action="store_true", help="with a .txt file and --claude: write meeting notes")
    ap.add_argument("--prompt", action="append", default=[], metavar="NAME=TEXT",
                    help=f"use TEXT as the system prompt NAME ({', '.join(PROMPTS)}) (repeatable)")
    ap.add_argument("--skill", action="append", default=[], metavar="NAME=SKILL",
                    help="the step NAME runs this Claude skill instead of its prompt (repeatable)")
    ap.add_argument("--allow", action="append", default=[], metavar="TOOL",
                    help="with --skill: a tool the skill may use (repeatable)")
    ap.add_argument("--default-prompts", action="store_true", help="print the built-in system prompts as JSON")
    ap.add_argument("--followups", action="store_true",
                    help="with a .txt file and --claude: write my follow-ups to <file>.followups.json")
    ap.add_argument("--people", action="append", default=[], metavar="NAME",
                    help="with --followups: a person the user has 1:1s with (repeatable)")
    ap.add_argument("--edit", help="with a .txt file and --claude: change the transcript as this text asks")
    ap.add_argument("--also", type=Path, action="append", default=[],
                    help="with --edit or --ask: another file of the meeting, such as notes.md (repeatable)")
    ap.add_argument("--ask", help="with a .txt file and --claude: answer this question from the text")
    ap.add_argument("--answer", type=Path, help="with --ask: write the answer to this file")
    a = ap.parse_args()
    if a.info:
        return info()
    if a.default_prompts:
        return print(json.dumps(PROMPTS))
    for p in a.prompt:
        name, _, text = p.partition("=")
        if name not in PROMPTS:
            ap.error(f"--prompt: unknown name {name!r}, use one of: {', '.join(PROMPTS)}")
        if text.strip():
            PROMPTS[name] = text.strip()
    for p in a.skill:
        name, _, skill = p.partition("=")
        if name not in PROMPTS:
            ap.error(f"--skill: unknown step {name!r}, use one of: {', '.join(PROMPTS)}")
        if skill.strip():
            SKILLS[name] = skill.strip()
    ALLOW.extend(t for t in a.allow if t.strip())
    if a.wav is None:
        ap.error("give a WAV file, or --info")
    if not a.wav.is_file():
        sys.exit(f"File not found: {a.wav}")
    words = read_words(a.words)
    out = a.wav.with_suffix(".txt")
    if a.wav.suffix == ".txt":
        if not a.claude:
            ap.error("a .txt file needs --claude")
        if a.ask and a.ask.strip():
            if not a.answer:
                ap.error("--ask needs --answer")
            return ask_file(a.wav, a.claude, a.ask.strip(), a.answer, a.also)
        if a.edit and a.edit.strip():
            return edit_file(a.wav, a.claude, a.edit.strip(), words, a.also)
        if a.followups:
            return followups_file(a.wav, a.claude, words, [p.strip() for p in a.people if p.strip()])
        if a.summary:
            return summarize_file(a.wav, a.claude, words)
        return fix_file(out, a.claude, words, a.words)

    # Progress bars write many lines into the app log; keep the output short.
    os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")
    os.environ.setdefault("TRANSFORMERS_VERBOSITY", "error")
    from huggingface_hub import snapshot_download
    from mlx_audio.stt import load
    from mlx_audio.utils import DEFAULT_ALLOW_PATTERNS

    path = local_model()
    if path:
        say("Loading transcription model...")
    else:
        say("Downloading transcription model (once, about 2.5 GB)...")
        path = snapshot_download(MODEL, allow_patterns=DEFAULT_ALLOW_PATTERNS)
    model = load(path)
    if words:
        say(f"Hot words: {len(words)} from {a.words}")
    t = time.perf_counter()
    tracks = a.wav.with_suffix(".tracks")
    if (tracks / "tracks.json").is_file():
        text = transcribe_tracks(model, tracks, a.language, words)
    else:
        text = transcribe_parts(model, [(None, load_16k(a.wav), 0.0)], a.language, words)

    write_text(out, text)
    say(f"Transcribed in {time.perf_counter() - t:.0f} s: {len(text.split())} words")
    if a.claude:
        del model  # free the memory before Claude runs
        fix_file(out, a.claude, words, a.words)
    say(f"Transcript: {out}")


def write_text(out: Path, text: str) -> None:
    tmp = out.with_suffix(".txt.part")
    tmp.write_text(text.rstrip("\n") + "\n", encoding="utf-8")
    tmp.replace(out)


def fix_file(out: Path, claude: str, words: list[str], words_file: Path | None) -> None:
    """Fixes names and terms in the transcript with Claude. A failure keeps the transcript as it is."""
    say("Fixing names and terms with Claude...")
    t = time.perf_counter()
    try:
        text, applied, found, names = fix_with_claude(claude, out.read_text(encoding="utf-8"), words)
    except Exception as e:  # noqa: BLE001 - any failure: keep the transcript, tell the user
        say(f"Problem: Claude could not fix the transcript. It is kept as it is. ({e})")
        return
    if applied or names:
        write_text(out, text)
    if names:
        say("Speaker names: " + ", ".join(f"{k} = {v}" for k, v in names.items()))
    say(f"Claude fixed {len(applied)} places in {time.perf_counter() - t:.0f} s:")
    for old, new in applied:
        say(f"  {old} -> {new}")
    if words_file:
        added = add_words(words_file, found[:MAX_NEW_WORDS])
        if added:
            say(f"New words in {words_file.name}: {', '.join(added)}")


if __name__ == "__main__":
    main()
