# Shrike: notes for Claude

Read this first for any Shrike task, and keep it up to date here.
Design and history: ARCHITECTURE.md. Plan: ROADMAP.md (working set, files, router; tick items off there). Usage: README.md. Test tools: Tests/README.md.

## What it is
Chat-free macOS AI app: one input field, Apple Intelligence (on-device) routes each prompt
(topic, earlier task cards as context, lane, Claude model), the user's own Claude Code CLI
(`claude -p`, Claude Pro subscription) executes. History = task cards in `~/Documents/Shrike`, no chats.
Vision: Shrike as the only interface (ask, get an answer; graph, web, models, Mac actions).
Next big feature: knowledge graph from cards (facts in English, sourced), see ROADMAP Phase 4.
Private repo github.com/hsxcix/Shrike, license all rights reserved (same as AIUsageBar).

## Code map (Sources/Shrike)
- `Views.swift`: app entry (`--selftest`, `--routetest`), window, sidebar, timeline, cards,
  engine selector (wide glass capsule, toolbar center), input bar, toolbar (permissions, folder)
- `WorkingSet.swift`: per-window draft, debounced routing preview, pin/remove corrections
- `AppState.swift`: prepare route (combine the general router and focused follow-up result), then
  submit the visible card selection → model rules → context → executor loop → save card/log
- `FollowUp.swift`: Apple Foundation Models checks the latest card for a reference and, if
  confirmed, classifies the follow-up as a revision, a repeat for a new subject, or a continuation.
- `Router.swift`: `AppleRouter` (FoundationModels, dynamic schema, greedy), few-shot
  examples + twin rule + unrelated-topic guard + current-info → full lane, `FallbackRouter`
- `Learning.swift`: `Lesson` = what the router learns per card, automatic and weighted
  (user @pick 3, outcome 2: escalation / rephrased right after / simpler than picked; router
  pick 1). Examples, twin rule and follow-up model floor use the learned tier, not the raw
  pick (stops the Opus self-reinforcement). Inspect: `Shrike --learned [dir]`
- `ContextBuilder.swift`: per-prompt context, light/full system prompts, card parsing,
  language detection (NaturalLanguage)
- `Executor.swift`: `ClaudeCLIExecutor` (light/full flags, stream-json parsing)
- `LocalExecutor.swift`: `AppleLocalExecutor` (on-device answers, "Apple Intelligence only")
- `Store.swift` (files in ~/Documents/Shrike), `Models.swift` (TaskCard with tolerant decoding)

## Build constraints
- Only Command Line Tools, no Xcode: SwiftUI/FoundationModels macros are unavailable.
  No `@State`, `@Observable`, `@Generable`, `#Preview`; use `Box<T>` / ObservableObject,
  `DynamicGenerationSchema`. Package tools-version 6.2, macOS 26, Swift 5 language mode.
- SwiftUI `Menu` in the toolbar collapses to an icon-only/empty glass circle on current macOS.
  For a toolbar control with text use a `Button` that pops up an `NSMenu` (see `EngineMenu`).
- New TaskCard fields: add them to the tolerant `init(from:)` in Models.swift, otherwise
  old cards silently disappear.

## How to work on it (user preferences)
- Save Claude usage when testing: free first (`--routetest`, fake CLI, `SHRIKE_ENGINE=local`),
  real runs only a few, Haiku, no Opus or full lane without reason. See Tests/README.md.
- Restart the app for tests with `./build.sh --bg` (background, no focus); screenshot only
  the Shrike window via Tests/winid.swift. Plain `./build.sh` is for the user (comes to front).
- Selftests always with a separate data dir; never touch the user's cards in ~/Documents/Shrike.
- No settings for lane or model: Apple Intelligence decides. Only the engine selector in the toolbar
  (Auto / Apple Intelligence only / Claude Haiku, Sonnet, Opus) and `@opus`/`@sonnet`/`@haiku`.
- Commit with the attribution line, push to the private repo after each finished step.

## Known issues / next ideas
- Model choice: router picks the cheaper model when unsure; Haiku/Sonnet (router picks only)
  can answer `[[SHRIKE_STRONGER]]` before working to escalate one tier (card shows "Sonnet ↑").
  User wants learning fully automatic: no rating buttons or choices for the user.
  Routing log (`~/Documents/Shrike/routing/*.jsonl`) is future training data (LoRA adapter).
- On-device engine: weak German rewrites, short English follow-ups can switch the language.
- Full lane always ~37k tokens of Claude Code overhead; light lane ~5k (mostly
  ~/.claude/CLAUDE.md). Possible: include CLAUDE.md only when relevant.
- Full lane may write anywhere (incl. ~/.claude/CLAUDE.md, which tells Claude to self-update).
  User decided 2026-11-17: no deny rules/sandbox for now, editing other files can be wanted.
  Light lane stays tool-free.
- Router direction (decided 2026-11-17): keep Apple FM as default, make the router
  swappable (local 8-14B via Ollama/LM Studio, Haiku API only for unsure cases, never
  `claude -p` as router), compare on an eval set first. Prefer focused yes/no model
  questions over hardcoded word lists (e.g. follow-up detection). See ROADMAP Phase 1/3.
- Not built yet: see ROADMAP.md (also policy.yaml).
