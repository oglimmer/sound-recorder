---
status: accepted
date: 2026-12-02
decision-makers: Oliver Zimpasser
---

# Keep the meeting archive as plain folders that Claude Code can read

## Context and Problem Statement

Recordings pile up in `~/Music/Sound Recorder` with names like `Jabra Speak 710-2026-11-30T122938`.
The user needs a long-term archive with real meeting names. It must be searchable in the app, and
Claude Code must be able to work with it ("what did we decide about X last month?").

## Decision Drivers

* Claude Code reads files and uses `rg`. It cannot read an app database without a tool.
* The archive must outlive the app, and backups (iCloud Documents, Time Machine) must just work.
* Audio is about 600 MB per hour; the archive must stay small.
* Archiving must not lose data if a step fails.

## Considered Options

* Plain folders: one per meeting with `transcript.txt`, `notes.md`, `meeting.json`, and a `CLAUDE.md` guide.
* A SQLite database with full-text search, plus an MCP server for Claude Code.
* Keep files where they are and only add names in an index file.

## Decision Outcome

Chosen option: "Plain folders", because Claude Code, Finder, Spotlight and `rg` can all read
them with no extra tool, and the folder name (`YYYY-MM-DD HHMM <name>`) sorts by date.

The move: an optional user prompt goes to Claude, which answers with exact replacements only (as
in 0005), so it cannot drop or rewrite text it was not asked to; the old text stays as
`transcript.original.txt`. Claude writes notes if there are none, or if the text changed. The
files are copied into a hidden folder, which is renamed into place; only then do the recording
files go to the Trash. "Copy Prompt for Claude Code" copies the same guide as `CLAUDE.md`.

### Consequences

* Good, because Claude Code works on the archive with a pasted prompt, or by running in the folder.
* Good, because a failed Claude call or copy leaves the recording as it was.
* Good, because the archive is small: text only.
* Bad, because the app search reads all text into memory and scans it on each key. Fine for
  hundreds of meetings; thousands would need an index.
* Bad, because the audio is gone after the Trash is emptied, so a transcript cannot be redone.
* Bad, because a prompt that needs a rewrite (for example "translate it") does not work: only
  exact replacements are applied.

### Confirmation

`Tests/main.swift` checks names, times, the folder write (with a taken name), loading and search.
`sr-transcribe <file.txt> --edit "Write Jon as John" --claude <claude>` was run on a test file:
it changed "Jon" and kept "Jonathan", and kept the original.
