# Test tools (no Claude usage unless stated)

All commands from the repo root after `swift build -c release`.

| What | Command | Claude usage |
|---|---|---|
| Route 32 prompts (model, lane, topic) | `.build/release/Shrike --routetest < Tests/route-prompts.txt \| cut -f1,2,5` and compare with `Tests/route-prompts.expected.txt` | none |
| Route with a history (few-shot, twin rule, topic guard) | `.build/release/Shrike --routetest Tests/fixtures/history < Tests/fixtures/history-prompts.txt` | none |
| Full pipeline with fake Claude | `SHRIKE_CLAUDE=$PWD/Tests/fakeclaude .build/release/Shrike --selftest "prompt" /tmp/shrike-test`; args/prompt land in `/tmp/fakeclaude-last-*.txt` | none |
| On-device engine | `SHRIKE_ENGINE=local .build/release/Shrike --selftest "prompt" /tmp/shrike-test` | none |
| Real run (only when needed, prefer Haiku) | `SHRIKE_MODEL=haiku .build/release/Shrike --selftest "prompt" /tmp/shrike-test` | yes |
| Build + start without taking focus | `./build.sh --bg` | none |
| Screenshot only the Shrike window (no focus) | `swiftc -O Tests/winid.swift -o /tmp/winid && screencapture -x -o -l $(/tmp/winid Shrike) /tmp/shrike.png` | none |

Selftest env overrides (`SHRIKE_MODEL`, `SHRIKE_LANE`, `SHRIKE_ENGINE`) never change the
app's own settings. Always pass a separate data dir so `~/Shrike` (real cards) stays untouched.
