# Shrike – Architecture

Working name, easy to rename.

## Idea

No chats. You type (or "scream") a prompt into one input field, and the app handles
tool use, memory and context on its own. You never need to start a new chat to save
tokens, because every prompt gets a small, freshly built context instead of a growing
history. The full history still exists as files (backup, browsing), but it only goes
into the model's context on request.

Priorities: 1. it just works, 2. good answers on follow-ups, 3. token efficiency.

## Core principle: summaries up front, details on demand

After each task the app saves a compact **task card** instead of the raw history.
Follow-ups get the relevant cards (a few hundred tokens), not the old tool output.
For code, the current truth lives in the files and git, so the agent re-reads them
instead of relying on old tool results. If it needs more, it calls `recall(card_id)`
to load the full raw transcript of that task.

```json
{
  "id": "2026-11-17-03",
  "topic": "aiusagebar",
  "prompt": "Add a dark mode to AIUsageBar",
  "result": "Dark mode added, follows the system setting",
  "changed": ["Sources/MenuView.swift", "Sources/Colors.swift"],
  "commit": "a1b2c3",
  "decisions": ["no manual toggle, system setting only"],
  "open": ["icon looks blurry in dark mode"],
  "raw": "raw/2026-11-17-03.jsonl"
}
```

The `open` field matters most: follow-ups usually refer to exactly that.

## UI (v0.1+)

A normal app window, not a hotkey panel (the panel comes later).

```
┌──────────────┬──────────────────────────────────────────┐
│ TOPICS       │  AIUsageBar                    [≡] [◎]   │  ≡ timeline / ◎ map (later)
│              │                                          │
│ ● AIUsageBar │  ┌ 17.11. 14:02 ───────────────────────┐ │
│   Bewerbung  │  │ "Add a dark mode"                   │ │
│   Kontakte   │  │ ✓ Dark mode added (2 files, a1b2c3) │ │
│   Shrike     │  │ open: icon blurry in dark mode      │ │
│              │  └─────────────────────────────────────┘ │
│ + Inbox      │  ┌ 17.11. 14:20 ───────────────────────┐ │
│   (unsorted) │  │ "make the icon sharper"   ⟳ running │ │
│              │  └─────────────────────────────────────┘ │
│              ├──────────────────────────────────────────┤
│              │  [ just type…                        ⏎ ] │
└──────────────┴──────────────────────────────────────────┘
```

- **Sidebar = topics, not chats.** Topics are created and assigned by the router
  (project slug). Prompts without a clear topic land in "Inbox". Topics can be renamed,
  merged or pinned manually.
- **Input field is global.** You never pick a topic before typing; the router decides.
  The selected topic is only a hint (context bias), never a hard filter.
- **Topic view, v0.1: timeline.** A chat-like chronological list of that topic's task
  cards (prompt, result, changed files, open points). Click a card to expand the full
  answer; "show raw" opens the transcript.
- **Topic view, later: map.** A mind map or graph of cards, linked by shared files,
  decisions and follow-up relations; open points as dangling nodes. Same data, other
  view, so the card format should keep `topic`, `changed`, and a `follows` link
  (card IDs) from the start.
- Running tasks show live progress (tool steps) in their card.

## Pipeline

```
 [1 Input]  app window input field (later also hotkey panel)
     │ prompt (+ selected topic as hint)
     ▼
 [2 Candidate search]  plain code, no model
     recent cards + full-text search (SQLite FTS5) + topic match → ~10 card headers
     ▼
 [3 Router]  Apple Foundation Models, on-device, free
     → RouteDecision (structured)
     ├─ quick local action ─► run directly
     ├─ clarification needed ─► question shown in the card, answer inline
     ▼
 [4 Context builder]  plain code, fixed token budget
     core facts → topic memory → selected cards → last 3 log lines
     ▼
 [5 Executor]  Claude Code CLI headless (claude -p), own subscription
     tools: terminal, files, MCP, skills, recall(card_id), memory_search(query)
     ▼ result + task card JSON
 [6 Memory]  card, log line, raw transcript, index update
     ▼
 [7 Output]  card in the timeline (+ notification when the window is in background)
```

### 1. Input (Swift / SwiftUI)
`NavigationSplitView`: topic sidebar, timeline, input field at the bottom.
Later: global hotkey with a floating `NSPanel` that sends into the same pipeline.

### 2. Candidate search (Swift, deterministic)
Apple's on-device model has only ~4k tokens of context, so plain code narrows first:
last 5 cards + FTS5 matches (prompt, result, files, decisions) + cards of the selected
topic. Later optional: embeddings via the `NaturalLanguage` framework.

### 3. Router (Apple Foundation Models)
Gets the prompt plus one-line card headers, returns guided-generation output:

```swift
import FoundationModels

@Generable struct RouteDecision {
    @Guide(description: "Topic slug, or 'inbox' if unclear") var topic: String
    @Guide(description: "IDs of relevant previous cards") var cardIDs: [String]
    var kind: Kind                    // .localAction, .agentTask, .question
    var needsClarification: String?   // follow-up question, or nil
}
```

- Behind a `Router` protocol: `AppleRouter` now, `CloudRouter` as fallback,
  `PhiRouter` / `QwenRouter` (MLX) possible later.
- Check `SystemLanguageModel.default.availability`; if Apple Intelligence is off or
  unavailable, use `CloudRouter`.
- **Log every routing decision** (input, candidates, decision, whether it was later
  corrected). This is the training data for a LoRA adapter later (distillation).

### 4. Context builder (Swift, deterministic)
Fixed order, stable parts first so prompt caching applies:
`memory/core.md` → `memory/topics/<topic>.md` → selected cards → recent log lines → prompt.

### 5. Executor (behind an `Executor` protocol)

**v0.x: `ClaudeCLIExecutor`.** Swift starts the installed Claude Code CLI as a
subprocess, no Python sidecar needed:
`claude -p "<built context + prompt>" --output-format stream-json`
- Runs on the user's own Claude subscription (5h / weekly limits), signed in with
  their own account. Personal use only: Anthropic does not allow third-party products
  to offer claude.ai login or subscription limits without approval.
- Same tools, MCP, skills and permissions as Claude Code; `~/.claude/CLAUDE.md` and
  skills load automatically (decide whether Shrike's own memory replaces or
  complements that).
- Shares limits with normal Claude Code use.
- Parse the stream-json events for live progress in the card.

**Later: `APIExecutor`** (Claude Agent SDK or Messages API with an API key,
pay-per-use) for public distribution with bring-your-own-key, or an
Anthropic-approved subscription login if Shrike gets approval.

- Custom tools (as an MCP server Shrike provides): `recall(card_id)`, `memory_search(query)`.
- Ends every task by emitting the task card JSON itself (cheap, a few hundred tokens,
  far more reliable than having the small model summarize a long transcript).
- Optionally updates `memory/topics/<topic>.md` when lasting facts or decisions came up.

### 6. Memory (plain files, readable, backup-friendly)

```
~/Documents/Shrike/             (data, separate from the code in ~/Apps/Shrike)
  memory/core.md                facts about the user
  memory/topics/<topic>.md      one file per topic
  cards/2026/11/17-03.json      task cards
  log/2026-11-17.md             one line per task
  raw/2026-11-17-03.jsonl       full transcript, only loaded via recall
  routing/2026-11.jsonl         logged router decisions (training data)
  index.sqlite                  FTS5 index over cards (rebuildable from files)
  policy.yaml                   what may run without asking
```

### 7. Output
The result appears in the topic timeline. If the window is in the background,
a `UNUserNotification` (later with a text-reply action for clarifications).

### Permissions
`policy.yaml`: reading, search and edits inside allowed folders run freely;
deleting, sending, `git push`, anything outside allowed folders asks first
(inline in the card, or via notification).

## Apple Foundation Models caveats
- Requires Apple Intelligence enabled (Systemeinstellungen → Apple Intelligence & Siri).
- ~4k token context: router only, never the transcript.
- LoRA adapters are tied to the OS model version; retrain after macOS updates that
  change the model. Start without fine-tuning.

## Build order
1. **v0.1** App window: sidebar (topics), timeline, input field → executor →
   result card. Topic chosen manually or "Inbox". Simple log. Usable right away.
2. **v0.2** Task cards with `follows`, `recall`, FTS5 search, context builder.
3. **v0.3** Apple router (auto topic + card selection), logged decisions, cloud fallback.
4. **v0.4** Inline clarifications, notifications, `policy.yaml`.
5. **Later** Apply for Anthropic approval (subscription login) or ship `APIExecutor`
   with bring-your-own-key; hotkey panel, map view per topic, LoRA adapter on routing data,
   optional local executor for simple tasks.

## Status (v0.1, 2026-11-17)
Built: app window, Apple router (dynamic schema, no macros), context builder,
`claude -p` executor with live steps, task cards, log, raw transcripts, routing log,
manual topic moves, `--selftest`. Router test: creates topics ("aiusagebar",
"job-applications"), links follow-ups to the previous card, sends one-offs to inbox.
Not yet: inline clarifications, notifications, `policy.yaml`, recall MCP server
(the agent reads raw transcripts directly via their path instead), topic memory editing.

## Lanes (v0.2, 2026-11-17)
Measured with "how many km is a mile?" / a two-sentence explanation:

| | Overhead per task | Notes |
|---|---|---|
| full (`claude -p` as is) | ~37k tokens | Claude Code system prompt, tool definitions, skills, MCP, CLAUDE.md |
| light (`--system-prompt`, `--tools ""`, `--strict-mcp-config`, `--disable-slash-commands`, `--setting-sources ""`) | ~1k tokens, ~5k with `~/.claude/CLAUDE.md` | per call only, user settings untouched; `--bare` breaks the subscription login |

- Router picks the lane (23/24 correct on a mixed EN/DE test set; miss: "what time is it
  in Tokyo", caught by escalation). Keyword fallback without Apple Intelligence.
- Escalation: light lane replies `[[SHRIKE_ESCALATE]]` when it needs tools or current
  data; Shrike reruns in full and the card shows `light→full`.
- Follow-up safety net: short prompts with back-references ("the second one", "nochmal")
  within 30 min of the latest card continue that card; the small router missed these.
- Reply language detected on-device and stated in the task.
- Tested on Haiku, Sonnet, Opus and default: light answers, follow-ups, escalation, full lane.

## Model choice (v0.3, 2026-11-17)
- Router also returns `model` (haiku / sonnet / opus), instructed that difficulty, not tool
  use, decides. Greedy decoding: the same prompt always gets the same decision.
- On a 32-prompt EN/DE set: no hard task got too weak a model; misses go the safe way
  (e.g. "install ffmpeg", "rename PDFs" → opus). Phrasing matters: "show git status, do not
  change anything" → opus, "check my git status" → haiku.
- Follow-ups never downgrade within a topic; `@opus` / `@sonnet` / `@haiku` prefix overrides.
- Context cards from other topics (and stray inbox cards) are dropped; the newest card
  carries its verbatim answer (≤ ~1k tokens) so text follow-ups stay in the light lane.
- Measured chain (email → shorter → @opus warmer → German): 4.8k / 5.2k / 5.5k / 6.1k tokens,
  all light lane; before the verbatim answer, step 4 escalated to full at 85k.

## History and engines (v0.4, 2026-11-17)
- Few-shot: up to 4 most similar earlier prompts (word overlap ≥ 0.15) with their corrected
  outcome go into the router prompt. Twin rule: overlap ≥ 0.35 sets lane and model directly,
  because the 3B model does not reliably follow examples.
- Unrelated-topic guard: an existing topic with no attached cards and no shared words → inbox.
- Test (fake history): "install ffmpeg" opus→haiku, "rename PDFs" opus→sonnet,
  "time in Tokyo" light→full; 32-prompt set without history unchanged.
- Engine menu in the input bar (toolbar menus collapse to icons on current macOS):
  auto / local (AppleLocalExecutor: on-device answer + guided card) / haiku / sonnet / opus.
- Local engine gets the user's macOS name; reply language hint only for prompts with
  ≥ 5 words, so short follow-ups keep the language of the text they edit.

## Future: many models
Support models beyond Claude (other providers, local MLX models) behind the
`Executor` protocol, and pick the model per task. Idea: benchmark models on Shrike's
own task types (from the logged cards and routing data) to learn which model is best
at what, and let the router choose by task type, quality and cost.

## Open questions
- Executor model choice per task (cheap vs. strong), decided by the router?
- How to correct a wrong topic assignment (drag card to another topic → logged as
  training signal).
- Sync across devices (iCloud Drive for `~/Documents/Shrike`?) or Mac only.
