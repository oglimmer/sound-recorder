---
status: accepted
date: 2026-12-08
decision-makers: Oliver Zimpasser
---

# Confirmed follow-ups go to Wisp, through an inbox folder; the archive lives in Wisp's vault

## Context and Problem Statement

My notes and to-dos are in Wisp, a Markdown editor over one folder (the vault) with a reminder list
in `<vault>/.wisp-reminders.json`. Follow-ups confirmed in Sound Recorder (0011) are to-dos, so they
belong there and not in a second list. And Wisp should show the meeting archive (0008) next to my
notes.

## Decision Drivers

* No lost to-do: Wisp keeps its reminder list in memory and rewrites the whole file on each change.
* Works whether Wisp runs or not.
* Each app keeps owning its own files.

## Considered Options

* Sound Recorder writes `.wisp-reminders.json` directly.
* A new IPC or URL scheme in Wisp.
* An inbox folder in the vault that Wisp merges.

For the archive: a second, read-only root in Wisp; or the archive as a folder in the vault.

## Decision Outcome

Chosen: "an inbox folder", and "the archive in the vault".

On Confirm, Sound Recorder writes `<vault>/.wisp-inbox/sound-recorder-<uuid>.json`:
`{"reminders":[{"id","title","due","list","note","file"}]}`, under a dot name first, then renamed.
Wisp's `read-reminders` merges every `*.json` in the inbox into its list, writes the list, then
deletes the drop; ids already in the list are skipped, so a repeat is harmless. Wisp's watcher lets
inbox events through (other dot entries stay ignored), so a drop shows within a second while Wisp
runs, and at the next start when it does not. Only then is the follow-up removed in Sound Recorder;
if the drop cannot be written, it stays.

Due day: Claude gives `due_date` (it resolves "Friday" from the meeting's date and weekday); I can
change it on the Follow-ups page; with none said, the next work day. List: `todo`, Wisp's default.
The vault is read from Wisp's `config.json` (`baseFolder`).

The archive moves to `<vault>/Meetings` (Settings > Archive > Move the Archive into Wisp), chosen
over a second root because Wisp's file access is built around one vault, and it lets a reminder link
to its meeting notes by vault path. Wisp's smart insert lists the files of a meeting folder (one
with `meeting.json`) by name but does not inline them, so transcripts do not use up its prompt.

### Consequences

* Good, because neither app writes the other's state file, and nothing is lost if Wisp is closed.
* Good, because the reminder links to `Meetings/<meeting>/notes.md`, and Wisp opens it.
* Bad, because the vault is a git repository: transcripts get committed and pushed unless
  `Meetings/` is ignored. The move asks first and says so.
* Bad, because a follow-up confirmed before its recording is archived has no link (its notes are not
  in the vault yet).
* Neutral: Wisp's `config.json` and inbox format are now an interface between two repos.
