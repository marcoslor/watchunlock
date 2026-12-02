#!/bin/bash
# Runs every K2 Mac check (docs/CONTRIBUTING.md). Each builds under $TMPDIR and
# never touches smartcard-poc/build/ or smartcard-poc/Agent/build/, which hold
# the live installation.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
failed=0
for check in run-protocol-check.sh run-lock-check.sh run-card-check.sh run-xpc-check.sh run-mac-app-check.sh run-mac-e2e-check.sh run-storage-check.sh run-typing-check.sh; do
  echo "==> $check"
  if ! bash "$ROOT/smartcard-poc/Tests/$check"; then
    echo "FAIL: $check"
    failed=$((failed + 1))
  fi
done
echo "==> check-repo-links.sh"
if ! bash "$ROOT/scripts/check-repo-links.sh"; then
  echo "FAIL: check-repo-links.sh"
  failed=$((failed + 1))
fi
if [[ $failed -gt 0 ]]; then
  echo "test-mac: FAIL ($failed of 9 checks failed)"
  exit 1
fi
echo "test-mac: PASS (9 checks)"
