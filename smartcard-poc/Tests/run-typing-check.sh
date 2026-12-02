#!/bin/bash
# K2 typing-target check (UNLOCK-24, UNLOCK-25, UNLOCK-27). Compiles into $TMPDIR and never touches
# smartcard-poc/build/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/wu-typing.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

swiftc -O \
  "$ROOT/Sources/Shared/TypingTarget.swift" \
  "$ROOT/Tests/TypingTargetCheck/main.swift" \
  -o "$TMPD/TypingTargetCheck"

"$TMPD/TypingTargetCheck"
