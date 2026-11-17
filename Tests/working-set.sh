#!/bin/zsh
set -eu
cd "${0:A:h}/.."

scratch=$(mktemp -d "${TMPDIR:-/tmp}/shrike-working-set.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

sources=(Sources/Shrike/*.swift)
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx26.0" -parse-as-library \
    "${(@)sources:#Sources/Shrike/Views.swift}" Tests/working-set.swift -o "$scratch/working-set"

fake_claude="$PWD/Tests/fakeclaude"
[[ -x "$fake_claude" ]]
SHRIKE_CLAUDE="$fake_claude" SHRIKE_FAKE_OUT="$scratch" SHRIKE_FAKE_STRONGER='' \
    "$scratch/working-set" "$scratch" "$@"
