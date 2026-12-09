---
status: accepted
date: 2026-12-09
decision-makers: Oliver Zimpasser
---

# 1:1 points and notes go to a note per person in Wisp

## Context and Problem Statement

After a meeting I want more than my to-dos (0011). I also want what to bring up in my next 1:1
with someone (feedback, a concern, a career topic), and notes about them (how they are, what
they work on, how they like to work), dated by the meeting. These belong to the person, not to a to-do list or to one meeting.
Where do they go, and how does the app find them?

## Decision Drivers

* Nothing counts unless I said yes (0011).
* Each app keeps owning its own files; nothing is lost if Wisp is closed (0012).
* I prepare a 1:1 by opening one place for that person, and tick off what I covered.
* A Wisp from before this change must not lose a drop.

## Considered Options

* Storage in Wisp: one Markdown note per person, or a hidden JSON file with its own panel.
* Finding them: the follow-ups call with more kinds, or a second Claude call.
* Sections: "Next 1:1", "Takeaways" and "Notes", or only "Next 1:1" and "Notes".

## Decision Outcome

Chosen: "one note per person", "the follow-ups call with kinds", and only "Next 1:1" and "Notes": a takeaway is a note, and a third
section only made me choose between two.

The follow-ups call (`sr-transcribe --followups`) now gives each item a `kind` (`action`,
`oneonone`, `note`) and a `person`. The app passes the people I already have 1:1s with
(`--people`, the note names in `<vault>/People/`), so Claude spells them the same way. On the
Follow-ups page I can change the kind and pick or type the person. Confirm sends:

* an action to Wisp's reminders, as before (0012);
* a 1:1 point or note to `<vault>/.wisp-inbox/one-on-ones/sound-recorder-<uuid>.json`:
  `{"items":[{"id","person","kind","text","meeting","date","file"}]}`.

Wisp merges a drop into `People/<person>.md` (made from a template if new; a name that differs
only in case finds the existing note): a 1:1 point as `- [ ] text — [meeting](link), date` under
`## Next 1:1`, and a note as `- text` under `## Notes`, below one `### <date> — [meeting](link)` heading per meeting (a second Confirm for the
same meeting adds to its heading). The rest of the note is mine and
is not touched. An item whose text is already in the note is skipped, so a repeat is harmless. A
note open in Wisp with unsaved edits is left alone until the next read. Wisp's sidebar has a
third view, **1:1s**, that lists the people with the number of open points.

The drops go to a subfolder because a Wisp from before this change merges every `*.json` at the
top of the inbox as reminders and then deletes it: a 1:1 drop would be lost there. In the
subfolder it waits until Wisp is updated.

Synthetic tests (2026-12-09 and 10): Claude found the actions, a point for the next 1:1 with Anna
and notes about her, and wrote "Marco" as "Marco Rossi", the name in the people list.

An early version had a third kind, `takeaway`, with its own section; it was dropped on
2026-12-10. A saved or dropped `takeaway` is read as a note.

### Consequences

* Good, because a person's note is plain Markdown: I edit it, tick points, and git keeps the history.
* Good, because it is still one Claude call per meeting.
* Bad, because the people's notes are in the vault: if it is a git repository, they get pushed.
* Bad, because a user who changed the follow-ups prompt in Settings keeps the old prompt: Claude then
  fills in kind and person (the schema needs them) without being told what they mean. Reset to
  Default fixes it.
* Neutral: the drop format and the `People/` folder are now an interface between the two repos.
