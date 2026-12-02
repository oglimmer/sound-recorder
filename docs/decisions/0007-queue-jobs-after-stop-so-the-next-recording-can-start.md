---
status: accepted
date: 2026-12-02
decision-makers: Oliver Zimpasser
---

# Queue the work after Stop, so the next recording can start at once

## Context and Problem Statement

Meetings are often back to back. Before, the app mixed, trimmed and transcribed after Stop, and
Record stayed off until all of that was done (minutes for a long meeting). So the start of the
next meeting was lost. How do we let the user record again right after Stop?

## Decision Drivers

* Record must be available right after Stop.
* The speech models need about 6 GB of memory and most of the GPU. Two at once can run out of memory.
* No recording may be lost if the app quits with work still to do.
* Each recording keeps its own results (transcript, summary) and problems.

## Considered Options

* A queue of jobs: one worker, one job at a time, also while a new recording runs; saved in UserDefaults.
* The same queue, but the worker waits while a recording runs.
* Run each job at once, in parallel.

## Decision Outcome

Chosen option: "A queue of jobs, one at a time, also while recording", because transcripts are
ready soon after each meeting, and only one speech model is in memory at a time.

At Stop, the app only stops the mic and takes the mic offset (quick). Then it adds a `Job` with
the settings from that moment. The worker does mix and trim (`prepared`), then the transcript.
The job list is saved in UserDefaults on each change. At app start, a job that was running waits
again (`resumedJobs`), and the app stops its helper processes when it quits. Summary runs per
job and can run at the same time as a transcript, because Claude does not run on this Mac.

### Consequences

* Good, because Record is ready at once after Stop.
* Good, because a quit or crash does not lose work: the job starts again from its last step.
* Good, because each job has its own result buttons and its own problem text.
* Bad, because a transcript can run during a recording. On a slow Mac, this can take CPU from the
  call app. Not seen on Apple Silicon.
* Bad, because the log now mixes jobs. Each line starts with `[<name>]` to keep them apart.
* Bad, because after a restart a stopped transcript starts again from the beginning.

### Confirmation

`Tests/main.swift` checks the line tags, the "Problem:" parse, the job save format and
`resumedJobs`. Test by hand: record, Stop, record again at once, Stop. Both rows get a transcript.
