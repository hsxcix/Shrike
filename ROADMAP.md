# Shrike roadmap

Goal: the flow of a chat (vague follow-ups, "this", "and the other one", dropped screenshots)
without chats. The unit stays the task card; continuity comes from a visible, editable
**working set** instead of a chat thread.

## The core idea: a working set instead of a chat

A chat works because "the context" is obvious: everything above. Shrike has to guess, so
it must **show its guess before sending** and let the user fix it with one click.

- **Working set** = what the next prompt will use: pending attachments + the cards the
  router expects to continue (usually the last card if it is recent).
- Shown as chips **above the input bar**, live while typing:
  `📎 screenshot.png   ↩ how tall is an elephant   ✕`
  Click ✕ to drop, click a card's chip (or drag a card onto the input) to pin it.
- Defaults that make vague prompts work:
  - An attachment added since the last send is always in the working set (the user
    dropped it for a reason). "What's wrong here?" then means the screenshot.
  - The last card stays in the working set for ~15 min, or while the prompt is short or
    deictic ("it", "this", "and…", "das", "und…"). Older or clearly new topic → empty.
  - Router decides only when there is no strong signal, and its pick shows as a chip too.
- Every correction (✕ on a chip, pinning, moving a card) is logged as a training label for
  the router. This is the cheapest source of good routing data we will ever get.

This also fixes today's visible failure: "and the users name" answered without the
previous card, and the user only found out afterwards.

## Phase 1: make context visible and fixable (next)
- [x] Model in the status line, context chip on each card (hover = titles, click = jump)
- [ ] Working-set chips above the input (preview before send, ✕ / pin)
- [ ] Deictic + recency heuristics before the Apple FM router (fast, deterministic, testable)
- [ ] Log chip corrections to `~/Shrike/routing/*.jsonl` as labels
- [ ] Route tests for follow-ups: "and X?", "same for Y", "translate it", German variants

## Phase 2: files and screenshots
Drop, paste (⌘V) or drag into the input; no "attach to message" dialog.
- [ ] Attachment chips in the input bar; files copied to `~/Shrike/files/YYYY/MM/`
- [ ] Background analysis right on drop, on-device and free, before the user sends:
  - images/screenshots: Vision text recognition (OCR) + image classification,
    app/window name for screenshots when available
  - PDFs: PDFKit text; other docs: Spotlight metadata / plain text
  - Result = a small **file card** (summary, OCR text, path) stored like task cards, so
    later prompts can find "the invoice screenshot from Tuesday" without re-reading it
- [ ] Router sees file cards as candidates (same as task cards)
- [ ] Executor: pass the file path and the file card summary; Claude reads the real file
  (light lane: allow only the Read tool for attachments; verify whether `claude -p`
  stream-json input can take image blocks directly, which would avoid tool overhead)
- [ ] Apple-only engine: answer from OCR text; say clearly when the image itself is needed

## Phase 3: better router
- [ ] Eval set from real history: routing log + corrections → `Tests/` fixtures, score
  topic / context / model / lane separately, run on every router change (free)
- [ ] Retrieval with on-device embeddings (NaturalLanguage `NLContextualEmbedding`) over
  card + file-card summaries; FM only reranks the top few (faster, fewer misses)
- [ ] Topic memory: rolling summary per topic, editable, used instead of many old cards
- [x] Fix Opus over-assignment: weighted automatic learning (`Lesson`), cheaper model when
  unsure + model self-escalation (2026-11-17)
- [ ] Tune the `Lesson` thresholds on real history (simpler-than-picked, rephrase window)
- [ ] Later: LoRA adapter for the on-device model, trained on the logged corrections

## Phase 4: beyond the window
- [ ] Global hotkey panel (type or drop a file from anywhere, e.g. screenshot → ask)
- [ ] Notifications when long tasks finish; inline clarifying questions on the card
- [ ] Mind-map / thread view built from `follows` links (the "chat" view, computed)
- [ ] More model providers, benchmarks per task type
