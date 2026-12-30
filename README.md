<p align="center">
  <img src="Art/Banner.png" width="100%" alt="Open Supervision. See what your coding agents did.">
</p>

<p align="center">
  <strong>Review Claude Code, Codex and Grok Build activity on your Mac.</strong><br>
  No new agent permissions. No account. No model required.
</p>

<p align="center">
  <a href="#build-for-mac">Build for Mac</a> ·
  <a href="#your-first-review">First review</a> ·
  <a href="#what-gets-flagged">Detection rules</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#local-models">Local AI</a> ·
  <a href="LICENSE">MIT</a>
</p>

## Did the agent do what you asked?

You asked for a new title field. Your coding agent edited the form, updated the tests and added a database migration. Was the migration necessary? Did it run?

**Open Supervision** puts the recorded action, the available request excerpt and the tool result side by side. Start with the highest-impact actions. Open the surrounding session when you need more context. Keep working while the menu bar monitor watches for new activity.

> **Example** · A database file edit gets a medium flag. A request to execute a SQL write gets a high flag. Neither tells you which database changed, whether a change succeeded or who approved it.

## Build for Mac

The [macOS source](https://github.com/ethanplusai/open-supervision/tree/feat/macos-app) is available for review on the feature branch.

**Apple silicon · macOS 26 or later · Xcode 26 with command line tools**<br>
The reader uses the developer tools’ Python 3. No Python packages or JavaScript dependencies are required. A local `zstd` installation adds support for compressed Codex archives.

```sh
git clone --branch feat/macos-app https://github.com/ethanplusai/open-supervision.git
cd open-supervision
sh test.sh
sh build.sh "$HOME/Applications/Open Supervision.app"
open "$HOME/Applications/Open Supervision.app"
```

The build creates an ad hoc signed app for your own Mac. There’s no prebuilt installer. For an update, build to a fresh path and quit the previous version before replacing it. Quitting clears the in-memory chat.

<details>
<summary>Try a fictional session before reading your own logs</summary>

```sh
PREVIEW=1 sh build.sh "$HOME/Applications/Supervision Preview.app"
open "$HOME/Applications/Supervision Preview.app"
```

This preview has separate preferences and omits the transcript readers. It includes fictional actions and outcomes. Optional chat still uses your local Ollama installation.

</details>

## Your first review

1. **Monitor** shows recent activity and the actions most worth checking. Use **History** to scan older logs and supported archives. The saved scan is a snapshot. Use **Rescan** to update it.
2. **Review** sorts by severity, then time. Filter by client and category, search for a project or action, or switch to newest first.
3. **View session activity** shows the surrounding tool calls. On a historical event, **Read request from original log** asks the reader for the available excerpt. Delegated instructions are labeled separately.
4. **Ask locally** for a second look. Selecting an event attaches it to the conversation. Remove the attachment to return to broader questions.
5. **Mark reviewed** changes your local queue. Reopen it under Reviewed. A different recorded outcome can bring the action back.

| Shortcut | Action |
| --- | --- |
| ⌘1–5 | Monitor, Review, Activity, Agents, Ask locally |
| ⌘F | Search the current activity or review list |
| ⌘R | Refresh the recent sample |
| ⌘⇧P | Pause or resume monitoring |
| ⌘K | Open the local conversation |
| ⌘Q | Quit and stop monitoring |

Closing the window leaves the menu bar monitor running. Pausing stops new checks. Resuming samples recent logs again, including activity recorded during the pause.

## What gets flagged

Severity estimates **potential impact**. A flag by itself says nothing about authorization or intent. Failed and declined actions can still be useful evidence.

| Priority | Examples | What to verify |
| --- | --- | --- |
| High | SQL write requests, deployment commands, force pushes, recursive deletion | Target, scope, approval and actual outcome |
| Medium | Instruction files, migration files, release configuration, edits after a review-only request | Whether the request covered this change and future behavior |
| Routine | Inspections, builds, ordinary edits and other recognized tool calls | Context around an action you’re investigating |

Rules run locally and can be inspected in [monitor.py](https://github.com/ethanplusai/open-supervision/blob/feat/macos-app/monitor.py). They recognize specific tool and command patterns. An unfamiliar wrapper, script or unlogged change can go undetected. Routine actions can still contain mistakes. A tool reporting success is not independent verification of its effects.

## Coverage

| Source | Recent sample | History scan |
| --- | --- | --- |
| Claude Code | Main JSONL sessions | Main logs and matching subagent logs |
| Codex | Recent JSONL sessions | Current, archived and supported compressed sessions |
| Grok Build | Dated tool events | Supported exports with timestamps |

**Recent** checks about every 30 seconds while awake. It samples the last 2 MiB of up to 48 recently modified logs from the last day. A poll returns up to 200 flagged and 600 routine actions. Previously observed flags can remain in memory until they age out. The app reuses unchanged samples for up to two minutes.

**History** reads supported log files beyond the recent window. It reuses unchanged local summaries and pages through the results. Session logs checked and sessions containing recognized actions are different counts. The gap count includes partial logs, oversized records, undated events and unreadable files. See [history.py](https://github.com/ethanplusai/open-supervision/blob/feat/macos-app/history.py) for storage and record limits. The app cannot inspect activity that was never recorded.

## Privacy

- **Read-only by design.** The app reads supported session files. It doesn’t open agent databases, call coding agents, modify your projects, install hooks or execute instructions found in logs.
- **Local index.** A history scan saves compressed action summaries under `~/.local/state/open-supervision/`. These include dates, project and file labels, opaque identifiers and outcomes. Treat this directory as private. The index excludes raw commands, transcript bodies and request excerpts. Quit the app before moving the index folder to Trash to clear it.
- **On-demand context.** Request excerpts are filtered on a best-effort basis. Review them for sensitive information. Chat stays in memory. macOS preferences hold review markers and app settings.
- **No analytics or remote model fallback.** The optional model client talks to Ollama at `127.0.0.1:11434`. Your coding clients and local Ollama process have their own privacy settings.

## Local models

The monitor, history, filters and rule-based summaries work without a model. For natural-language answers, start Ollama with a supported model already installed. Open **Agents** to check the detected model. The app checks the local model identity and memory tier. It never downloads weights.

| Installed memory | Eligible models, in addition to smaller options |
| --- | --- |
| 8 GB | Qwen3 1.7B, Qwen3 0.6B, SmolLM2 360M |
| 12 GB | Qwen3 8B |
| 16 GB | Gemma 4 12B, Qwen3.5 9B |

These are selection thresholds, not performance guarantees. Only the exact builds in [LocalAdvisor.swift](https://github.com/ethanplusai/open-supervision/blob/feat/macos-app/LocalAdvisor.swift) are accepted. If no compatible model answers, the app shows a rule-based summary. Automatic explanations are optional and off by default. They apply to recent flags. Historical scans do not automatically send the entire index to a model.

## Contributing

A useful detection test includes a fictional request, a matching tool call and an ordinary look-alike that should stay unflagged. Add a small test and run `sh test.sh` before opening a pull request. Use `sh test.sh --smoke` for an optional synthetic check against a running local model.

**Please keep real transcripts, private paths, credentials and client details out of issues and pull requests.**

[MIT License](LICENSE) · Built for macOS.
