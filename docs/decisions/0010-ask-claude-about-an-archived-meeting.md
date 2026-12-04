---
status: accepted
date: 2026-12-04
decision-makers: Oliver Zimpasser
---

# Ask Claude about an archived meeting, or let it change the text, in the app

## Context and Problem Statement

A meeting in the archive (0008) can have a wrong name in the transcript and notes, for example
"Jon" for "John". Before, the only fix was the prompt in the "Move to Archive" sheet. The user
also wants quick answers about one meeting without opening Claude Code.

## Decision Outcome

An "Ask Claude…" sheet on the meeting page with two modes:

* **Ask a Question**: `sr-transcribe transcript.txt --ask "<q>" --answer <tmp.md> --also notes.md`.
  Claude gets the transcript and notes, no tools, and answers in Markdown. No file of the
  meeting changes. The user can copy the answer or add it to the end of notes.md (as a
  "## <question>" section).
* **Change the Text**: `sr-transcribe transcript.txt --edit "<request>" --also notes.md`. The same
  exact-replacement edit as before archiving (0005), now over the transcript and the notes in one
  call, so a name fix lands in both. The first old text of each file stays as
  `<file>.original<suffix>`.

Only the meeting's own text goes to Claude, as with the meeting notes.

### Consequences

* Good, because the fix and the question stay in the app, and in one Claude call each.
* Good, because replacements cannot rewrite text the user did not ask about.
* Bad, because a change that is not a replacement (for example "rewrite the summary") is refused;
  Claude says why in its note.
