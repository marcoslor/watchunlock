#!/bin/bash
# Every github.com/<owner>/<repo> link in shipped code and docs must point at
# this project's own repository, the one the security-advisory link in
# .github/ISSUE_TEMPLATE/config.yml names. Catches made-up download links
# (2026-12-02: the setup QR pointed at a GitHub organisation that doesn't exist).
set -euo pipefail
cd "$(dirname "$0")/.."
repo="$(grep -oE 'github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' .github/ISSUE_TEMPLATE/config.yml | head -1)"
[ -n "$repo" ] || { echo "check-repo-links: no repository link in .github/ISSUE_TEMPLATE/config.yml" >&2; exit 1; }
bad=0
while IFS= read -r hit; do
  link="$(printf '%s\n' "$hit" | grep -oE 'github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' | head -1)"
  link="${link%.git}"
  if [ "$link" != "$repo" ]; then
    echo "check-repo-links: $hit" >&2
    echo "  expected $repo" >&2
    bad=1
  fi
done < <(git grep -nE 'https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' -- macos smartcard-poc/Sources smartcard-poc/Agent watch-app/app/src/main README.md docs/INSTALL.md SECURITY.md CONTRIBUTING.md .github ':!.github/workflows' || true)
[ "$bad" = 0 ] && echo "check-repo-links: PASS ($repo)"
exit "$bad"
