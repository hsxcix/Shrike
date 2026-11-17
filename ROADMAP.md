# Shrike roadmap

Goal: the flow of a chat (vague follow-ups, "this", "and the other one", dropped screenshots)
without chats. The unit stays the task card; continuity comes from a visible, editable
**working set** instead of a chat thread.

Long-term vision: Shrike becomes the only interface. Ask a question, get an answer, from
the knowledge graph, the web or other models; no more digging through Finder, apps or
chats. Taken to the extreme: a fullscreen prompt for everything ("what time is it",
"which Wi-Fi networks are around", "connect to that one").

## The core idea: a working set instead of a chat

A chat works because "the context" is obvious: everything above. Shrike has to guess, so
it must **show its guess before sending** and let the user fix it with one click.

- **Working set** = what the next prompt will use: pending attachments + the cards the
  router expects to continue (usually the last card if it is recent).
- Shown as chips **above the input bar**, live while typing:
  `📎 screenshot.png   ↩ how tall is an elephant   ✕`
  Click ✕ to drop, click a card's chip or use **Pin to draft** in its context menu to pin it.
- Defaults that make vague prompts work:
  - An attachment added since the last send is always in the working set (the user
    dropped it for a reason). "What's wrong here?" then means the screenshot.
  - The last card stays in the working set when the focused follow-up question says so
    (see Phase 1); recency is an input to that question, not a fixed cutoff.
  - Router decides only when there is no strong signal, and its pick shows as a chip too.
- Draft corrections (✕ on a chip, pinning) are logged on send with the suggested and used
  card IDs. Moving a card is logged when it happens. These are labels for the router.

This also fixes today's visible failure: "and the users name" answered without the
previous card, and the user only found out afterwards.

## Phase 1: make context visible and fixable (next)
- [x] Model in the status line, context chip on each card (hover = titles, click = jump)
- [x] Working-set chips above the input (preview from the current router, ✕ / pin)
- [ ] Follow-up detection by focused local-model questions instead of word lists
  (word lists break on unexpected phrasing and languages; small models do well on narrow
  questions, badly on many fields at once):
  1. "Here is the last card (title, result), N minutes ago. Does the new prompt refer to
     it? yes/no" (time since last card is an input, not a hard 15-min rule)
  2. Only if yes: which kind? edit the previous result (shorter, translate) → full previous
     answer goes along / same question for something else / continue the topic → summary
  - Run while typing, so chips are ready before Enter. Measured 2026-11-17: full router
    call ~1 s on M5; a yes/no question should be well below that
  - Only hard rule kept: a file dropped since the last send is always in the working set
- [x] Log chip corrections to `~/Shrike/routing/*.jsonl` as labels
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
- [ ] Router protocol with swappable implementations (like the executor): `AppleRouter`,
  `LocalLLMRouter` (Ollama / LM Studio HTTP on localhost, 8-14B model at 4-bit, ~5-9 GB RAM,
  JSON-schema output), `HaikuAPIRouter` (own API key, not `claude -p`: CLI overhead + limit)
- [ ] Compare them on the eval set before switching; likely hybrid: rules + embeddings first,
  local model for normal cases, escalate to Haiku API only when unsure
- [ ] Same local model can run the graph pipeline (Phase 4: fact extraction, linking) for free
- [ ] Watch on the MacBook Air: RAM while loaded (unload after idle), cold-start latency,
  thermal throttling (no fan) during background batches
- [ ] Later: LoRA adapter for the local router model, trained on the logged corrections

## Phase 4: knowledge graph (Zettelkasten, Karpathy-style LLM wiki)
Cards are the raw log. In the background, a cheap model distills them into small linked
nodes; the next prompt pulls only the nodes it needs. The graph may grow as large as it
likes: the model never reads all of it, it enters via retrieval and follows links.

**Node types** (plain Markdown files with front matter and `[[links]]`, Obsidian-compatible,
in `~/Shrike/graph/`):
- **Card** = source node (exists already). `result`, `decisions` and `open` are the raw
  material for facts. Prompt and answer stay together; a bare prompt carries little info.
- **Fact** = one atomic statement, written by the model for the model. **English** by
  default (language does not matter, the user never reads these directly; Shrike answers
  in the user's language). Every fact links to its source card or URL.
- **Source** = a web page or document with URL and the claims it supports, created when a
  task looked something up. The model already knows general knowledge, but not *where* it
  stands; a link makes answers checkable.
- **Hub** = topic, project, person, place (structure note). Links to its facts; summary
  maintained by the model (replaces Phase 3 "topic memory").

**What to store:** first what only the user's life contains (projects and their state,
decisions, preferences, people, open tasks, where files are). General knowledge only as a
Source node with a link, never as an uncited fact.

**Pipeline per new card** (background, batched, never blocks the answer):
- [ ] Extract candidate facts and sources from the card (Haiku; on-device model is too
  weak for German input and nuance, try it again later or with a custom local model)
- [ ] Find neighbours with on-device embeddings (`NLEmbedding` / `NLContextualEmbedding`, free)
- [ ] Cheap model decides per candidate: **new / updates existing / contradicts**, sets
  links and hubs. Update instead of append, or the graph fills with duplicates
- [ ] Contradictions keep both facts, newer one wins, older one marked superseded with link
- [ ] Nightly lint: stale, duplicate, orphaned and unsourced nodes (Haiku or local)

**Retrieval:**
- [ ] Embeddings pick entry nodes, then follow 1-2 link hops; compact facts go into the
  context, full cards only on demand
- [ ] Working-set chips (Phase 1) also show graph nodes used, so context stays visible
- [ ] Measure: answers with graph context vs. cards only, tokens per task

**Later:** graph view (or just open `~/Shrike/graph` in Obsidian), import of existing notes
and files as Source nodes, per-node "forget".

## Phase 5: beyond the window
- [ ] Global hotkey panel (type or drop a file from anywhere, e.g. screenshot → ask)
- [ ] Notifications when long tasks finish; inline clarifying questions on the card
- [ ] Mind-map / thread view built from `follows` links (the "chat" view, computed)
- [ ] More model providers (other frontier APIs, custom local models), benchmarks per task type
- [ ] System actions as tools (time, Wi-Fi scan/connect, open/find files, settings) so
  everyday Mac tasks run through the prompt; fullscreen "terminal" mode
