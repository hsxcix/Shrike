# Test tools (no Claude usage unless stated)

Run `zsh Tests/working-set.sh` for the working-set tests. They cover draft changes while
routing is in flight and check the executor prompt, saved card and routing log using the fake CLI.
Run `zsh Tests/working-set.sh Tests/fixtures/follow-ups.tsv` to also evaluate the on-device
follow-up classifier with the full routing preview. The fixture checks German and English
revisions, repeats, continuations and standalone requests. It reports classification, chip
selection and latency per case. It uses no Claude calls.

All commands from the repo root after `swift build -c release`.

| What | Command | Claude usage |
|---|---|---|
| Route 32 prompts (model, lane, topic) | `.build/release/Shrike --routetest < Tests/route-prompts.txt \| cut -f1,2,5` and compare with `Tests/route-prompts.expected.txt` | none |
| Route with a history (few-shot, twin rule, topic guard) | `.build/release/Shrike --routetest Tests/fixtures/history < Tests/fixtures/history-prompts.txt` | none |
| Full pipeline with fake Claude | `SHRIKE_CLAUDE=$PWD/Tests/fakeclaude .build/release/Shrike --selftest "prompt" /tmp/shrike-test`; args/prompt land in `/tmp/fakeclaude-last-*.txt` | none |
| On-device engine | `SHRIKE_ENGINE=local .build/release/Shrike --selftest "prompt" /tmp/shrike-test` | none |
| Real run (only when needed, prefer Haiku) | `SHRIKE_MODEL=haiku .build/release/Shrike --selftest "prompt" /tmp/shrike-test` | yes |
| What the router learns per card (weights, corrected model/lane) | `.build/release/Shrike --learned [data dir]` (default ~/Documents/Shrike, read-only) | none |
| Model escalation with fake Claude | `SHRIKE_FAKE_STRONGER=1 SHRIKE_CLAUDE=$PWD/Tests/fakeclaude .build/release/Shrike --selftest "prompt" /tmp/shrike-test`; Haiku answers `[[SHRIKE_STRONGER]]`, models used land in `/tmp/fakeclaude-models.txt` | none |
| Build + start without taking focus | `./build.sh --bg` | none |
| Screenshot only the Shrike window (no focus) | `swiftc -O Tests/winid.swift -o /tmp/winid && screencapture -x -o -l $(/tmp/winid Shrike) /tmp/shrike.png` | none |

Selftest env overrides (`SHRIKE_MODEL`, `SHRIKE_LANE`, `SHRIKE_ENGINE`) never change the
app's own settings. Always pass a separate data dir so `~/Documents/Shrike` (real cards) stays untouched.
