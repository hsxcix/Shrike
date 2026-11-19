# Shrike

A chat-free AI app for macOS. You type into one field; Shrike picks the topic and the
context itself and runs the task. No chats, no "start a new chat to save tokens":
each prompt gets a small, freshly built context from **task cards** of earlier tasks.

Design and roadmap: [ARCHITECTURE.md](ARCHITECTURE.md).

## v0.1

- App window: topic sidebar, timeline of task cards per topic, one input field
- **Router:** Apple Foundation Models (on-device, free) picks or creates the topic and
  the earlier cards a prompt depends on; fallback without Apple Intelligence
- **Executor:** your own Claude Code CLI in headless mode (`claude -p`), on your own
  Claude subscription (personal use only), in two lanes:
  - **light:** no tools, Shrike's own short system prompt plus `~/.claude/CLAUDE.md`,
    about 5k tokens per task. If the task needs tools or current data, the model replies
    with an escalation marker and Shrike reruns it in the full lane.
  - **full:** normal Claude Code with tools, skills and MCP, about 37k tokens of overhead.
  Apple Intelligence picks the lane automatically; there is no setting for it. All flags
  are per call, so your own Claude Code settings stay untouched.
- **Model per task, chosen by Apple Intelligence:** Haiku for trivial things, Sonnet for
  normal ones, Opus for hard or important ones. Follow-ups never downgrade within a topic.
  Start a prompt with `@opus`, `@sonnet` or `@haiku` to choose yourself.
- **Engine menu** (left of the input field): **Auto** (default, as above), **Apple
  Intelligence only** (answers on-device: free, private, offline, no tools, ~4k context),
  then **Claude Haiku / Sonnet / Opus** to always use one model. `@model` in a prompt wins.
- **Learns from your history:** the router sees your most similar earlier prompts with the
  decision that turned out right (topic after manual moves, lane after escalation, model
  incl. `@` overrides). A near-identical earlier prompt decides lane and model directly.
- Apple Intelligence checks whether the draft refers to the previous card. A text revision
  such as "make it shorter" includes the original answer. A repeated task or a follow-up
  question uses the card summary. The on-device answer engine may trim long answers to fit
  its context window.
- Context cards appear above the input before sending. Click × to remove one, click a
  suggested chip to pin it, or right-click any earlier card and choose **Pin to draft**.
  If routing is still pending when you press Enter, wait for the preview and press Enter again.
- Reply language detected on-device (NaturalLanguage), so German notes don't pull
  English prompts into German
- Task cards, daily log, raw transcripts and routing decisions as plain files in `~/Documents/Shrike`
- Right-click a card: move to another topic (logged as router training signal),
  show transcript, copy answer, delete

## Setup

1. Apple Intelligence on (Systemeinstellungen → Apple Intelligence & Siri).
2. Claude Code CLI installed and logged in:
   ```bash
   curl -fsSL https://claude.ai/install.sh | bash
   ```
   ```bash
   claude
   ```
   Log in once, then quit it. Shrike finds `claude` in `~/.local/bin`, Homebrew,
   or `SHRIKE_CLAUDE`.
3. Build and start:
   ```bash
   ./build.sh
   ```

Needs only the Command Line Tools (no Xcode). Because the SwiftUI/FoundationModels
macros need full Xcode, the code avoids `@State`, `@Observable` and `@Generable`.

## Test without the UI

```bash
.build/release/Shrike --selftest "Make the AIUsageBar icon sharper" /tmp/shrike-test
```

Runs routing → context → executor → card and prints the card JSON.
Point `SHRIKE_CLAUDE` at a fake script to test without using your Claude limits.
`SHRIKE_MODEL` (haiku / sonnet / opus) and `SHRIKE_LANE` (auto / light / full)
override the settings for one selftest run without changing the app's settings.

```bash
.build/release/Shrike --routetest < prompts.txt
```

Routes one prompt per line (model, lane, topic) with Apple Intelligence, no Claude calls.
Add a data dir (`--routetest ~/Documents/Shrike`) to route with that history and its few-shot examples.
`SHRIKE_ENGINE=local` runs a selftest fully on-device (no Claude usage).

## Data (`~/Documents/Shrike`)

```
memory/core.md            extra facts for every task (~/.claude/CLAUDE.md loads anyway)
memory/topics/<topic>.md  optional per-topic memory, you can write these by hand
cards/YYYY/MM/<id>.json   task cards
log/YYYY-MM-DD.md         one line per task
raw/<id>.jsonl            full Claude Code stream for each task
routing/YYYY-MM.jsonl     router decisions and manual corrections (future training data)
```

## License

**All rights reserved**, provided as is without any warranty. See [LICENSE](LICENSE).

In practice I don't really mind if you use it. I just keep all rights and decide case by case. If you want explicit permission (for example to fork, redistribute or build on it), open an issue or contact me on GitHub.
