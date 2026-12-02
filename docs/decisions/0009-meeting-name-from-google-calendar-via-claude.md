---
status: accepted
date: 2026-12-02
decision-makers: Oliver Zimpasser
---

# Take the meeting name from Google Calendar, through Claude Code's connector

## Context and Problem Statement

When a recording moves to the archive (0008), the name field showed the title of the Claude
notes, for example "iOS 27 sync". The calendar calls the same meeting "iOS27 taskforce - weekly".
The archive is meant to be used later, by people and by Claude Code, so the folder name and
`meeting.json` must carry the real meeting name, the one in the calendar.

## Decision Drivers

* The name must be right when the meeting goes into the archive. Renaming later breaks links.
* The user's calendar is Google Calendar. It is already connected to claude.ai.
* The app already uses the `claude` CLI; no new login or API key.
* Only the time may leave the Mac for this, not the transcript.

## Considered Options

* EventKit: read the macOS Calendar app.
* Claude Code with the claude.ai Google Calendar connector.
* Google Calendar API directly, with its own OAuth login in the app.

## Decision Outcome

Chosen option: "Claude Code with the connector", because it uses the calendar and login the user
already has, with no Google account in the macOS Calendar app and no OAuth client in the app.

When the "Move to Archive" sheet opens, the app runs
`claude -p --model haiku --tools ToolSearch --allowedTools <list_events>` in an empty temp folder.
Claude loads the calendar tool with ToolSearch, makes one `list_events` call for the recording's
time and answers with JSON.
The app, not Claude, picks the event: not all-day, the most overlap with the recording, and at
least 5 minutes of it (half, for a recording under 10 minutes). The title goes into the name
field unless the user typed a name. "Move to Archive" waits for the lookup (at most 60 s). No
event or a failure leaves the notes title, and the log says why.

The flags are not like the other Claude calls (tested on 2026-12-02, Claude Code 2.1.334):

* No `--setting-sources ""` and no `--strict-mcp-config`: with either, the claude.ai connectors do
  not load, and Claude answers "the tool is not available".
* `--tools ToolSearch`, not `--tools ""`: the connectors load in the background ("fully async") and
  are not ready when the first turn starts. Claude must load the tool with ToolSearch. With
  `--tools ""` it worked once by luck and then failed in every run; with ToolSearch, 4 of 4 runs
  worked.
* Claude may call only `list_events`: in `-p` mode a tool that is not allowed is refused, and the
  user's settings allow no MCP tools.

### Consequences

* Good, because the folder name and `meeting.json` get the calendar name at the move, in one step.
* Good, because only a time range goes to Claude, and Claude may call only `list_events`.
* Good, because the app picks the event with tested code, so Claude cannot choose the wrong one.
* Bad, because the lookup takes about 7–10 s and needs the internet and a claude.ai login.
* Bad, because the user's Claude Code settings and hooks load for this call.
* Bad, because the tool name `mcp__claude_ai_Google_Calendar__list_events` belongs to claude.ai;
  if it changes, the lookup fails (the name field keeps the notes title, the log says why).
* Neutral: the `# title` in `notes.md` stays as Claude wrote it; it describes the topics.

### Confirmation

`Tests/main.swift` checks the `claude` arguments, the answer parser (a real answer, a fence, an
error, prose) and the pick (two meetings back to back, a 2-minute overlap, an all-day event).
The app's exact arguments were run for the "iOS 27 sync" recording (2026-12-02, 16:59 UTC, 37 min):
Claude returned "1 : 1 Joel/Oli" and "iOS27 taskforce - weekly", and the pick chose the second.
