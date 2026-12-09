---
status: accepted, amended by 0012 (confirmed follow-ups go to Wisp) and 0013 (1:1 points and notes)
date: 2026-12-08
decision-makers: Oliver Zimpasser
---

# Follow-ups: Claude proposes, I confirm

## Context and Problem Statement

The meeting notes list action items for everyone. What I need after a meeting is shorter: what
*I* have to do, including what others promised me and I have to chase. A wrong or vague item in
such a list is worse than none, because I would act on it. How does the app find my follow-ups
without filling a to-do list with guesses?

Along with this, the switches for what happens after Stop moved: the New Recording page has only
"Run the transcript pipeline", and the steps are in Settings > Pipeline. The step list grew to
seven, and the page is for picking the source.

## Decision Drivers

* Only my items: "Me" is the microphone track (0004).
* Nothing counts unless I said yes, in words I can change.
* Works with the queue (0007) and with the automatic move to the archive: a recording may be in
  the archive before I look at its follow-ups.
* The archive stays plain files for Claude Code (0008).

## Considered Options

* Take the "Me" lines from the action items in `notes.md`.
* A separate Claude call with a JSON schema, and a confirm step in the app.

## Decision Outcome

Chosen option: "a separate Claude call, and a confirm step", because the notes are prose for
people (owners can be "(open)", my name can be a label), and a schema gives each item a quote and
a time stamp I can check.

`sr-transcribe <file.txt> --followups` runs `claude -p` (Opus, no tools, `--json-schema`) and
writes `<name>.followups.json`: `text`, `due`, `at`, `quote`. The app reads it into the job
(state `proposed`) and deletes the file. The **Follow-ups** page in the sidebar lists the
proposed ones of all recordings and meetings; I change the text in place, then Confirm or dismiss.
Confirmed ones are open until I tick them done. On the move to the archive, the list goes to
`followups.json` in the meeting folder, and the page edits it there. Dismissed items stay in the
file with `state: "dismissed"`, so a second look does not bring them back.

A synthetic test (2026-12-08): Claude listed the three items for "Me" (one of them a link Marco
promised me) and left out the bug Marco took on himself.

### Consequences

* Good, because nothing reaches my list without a click, and the quote shows why it is there.
* Good, because the automatic archive does not wait for me: the follow-ups move with the meeting.
* Bad, because it is one more Claude call (about 5–20 s) and the transcript text goes to Anthropic.
* Bad, because without a microphone track there is no "Me", so Claude finds fewer items.
* Neutral: the action items in `notes.md` stay as they are; the two lists are not synced.
