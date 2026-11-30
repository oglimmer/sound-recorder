---
status: accepted
date: 2026-11-30
decision-makers: Oliver Zimpasser
---

# Fix names and terms with the Claude CLI, and keep a word list it maintains

## Context and Problem Statement

Qwen3-ASR gets normal words right but misspells names, product names, team names and acronyms
("Cloudberry" for Claude, "Which it Team" for Widget Team, "Dashy" for Dashly). A
comparison with a commercial meeting transcript (2026-11-30 stand-up) showed this as the main
gap. How do we get these words right?

## Decision Drivers

* Names and company terms must be right; they carry the meaning of a stand-up.
* The transcript must not lose or change other content.
* The user rates the Claude CLI (their Claude Code login) as privacy compliant for meeting text.
* The list of terms changes over time and should not need manual upkeep.

## Considered Options

* Hot words for Qwen3-ASR from a word list, plus a Claude CLI step that returns exact replacements and new words.
* Claude CLI rewrites the whole transcript.
* A local LLM for the correction step.
* Hot words only, with a hand-kept list.

## Decision Outcome

Chosen option: "Hot words plus Claude replacements". `~/Music/Sound Recorder/words.txt` feeds
Qwen3-ASR as hot words (`hotwords=` in mlx-audio, folded into the system prompt). With
"Fix names and terms with Claude" on, `sr-transcribe --claude` sends the transcript and the word list
to `claude -p` (Opus, no tools, no MCP, no settings, an empty working folder, structured JSON
output). Claude returns `{old, new}` pairs, copied exactly from the text, and a list of terms. The
helper applies only pairs whose `old` is in the text and appends new terms to words.txt.

Test on the 10 min stand-up: hot words alone fixed Widget Team, Dashly, Acme, Bricks and
DataCo everywhere; the Claude step fixed the rest (Claude, opt-out). Opus found "Bidly" and
"opt-out" where Sonnet guessed wrong, so the helper uses Opus (about 10 s per 10 min meeting).

### Consequences

* Good, because replacements cannot drop or reword content, and the log lists every change.
* Good, because the word list grows by itself and makes the speech model better next time.
* Bad, because the transcript text leaves the Mac (to Anthropic, through the user's Claude Code login).
  The audio stays local. The switch can be turned off.
* Bad, because Claude can still be wrong, and a wrong term in words.txt biases later transcripts.
  The user can edit words.txt.
* Bad, because results differ between runs, and it needs a logged-in `claude` CLI. A failure
  keeps the transcript as it is and shows a problem in the app.

## Pros and Cons of the Options

### Claude CLI rewrites the whole transcript

* Good, because it can also remove stutters and fix grammar.
* Bad, because it can shorten, summarize or change content without notice, and the output is much longer.

### A local LLM for the correction step

* Good, because nothing leaves the Mac.
* Bad, because a model that fits next to Qwen3-ASR in memory knows far fewer company and product names.

### Hot words only, with a hand-kept list

* Good, because fully local and simple.
* Bad, because the list goes stale, and names missing from it stay wrong.

## More Information

Added after the second test (22 min meeting, 2026-11-30):

* Claude added 26 words in one meeting, among them people's names in a doubtful spelling and
  well-known words. The prompt now allows only company terms it is sure of, no people's names and
  no well-known words, and the helper takes at most 5 new words per run.
* With hot words, Qwen3-ASR can write out the word list itself on quiet audio
  ("Dashly, DataCo, Bricks, ..."). The helper drops any text that is mostly hot words.
