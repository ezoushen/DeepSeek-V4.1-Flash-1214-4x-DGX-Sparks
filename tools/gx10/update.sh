#!/usr/bin/env bash
# Merge latest upstream/main into gx10/1214-ring preserving all local patches.
# Usage:
#   tools/gx10/update.sh           # fetch, merge upstream/main, run Rust tests
#   tools/gx10/update.sh --check   # fetch and show incoming commits & PR status only
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

CHECK_ONLY=0
if [[ "${1:-}" == "--check" ]]; then
    CHECK_ONLY=1
elif [[ -n "${1:-}" ]]; then
    printf 'Usage: %s [--check]\n' "$0" >&2
    exit 2
fi

branch="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$branch" != "gx10/1214-ring" ]]; then
    printf 'Expected branch gx10/1214-ring (currently on %s)\n' "$branch" >&2
    exit 1
fi
if [[ -n "$(git status --porcelain)" ]]; then
    printf 'Working tree is dirty; commit or stash before updating.\n' >&2
    exit 1
fi

echo "=== Fetching upstream/main ==="
git fetch upstream main

incoming="$(git log --oneline HEAD..upstream/main)"
if [[ -z "$incoming" ]]; then
    echo "Already up to date with upstream/main ($(git rev-parse --short upstream/main))."
else
    echo "=== Incoming commits on upstream/main ==="
    printf '%s\n' "$incoming"
fi

if command -v gh >/dev/null 2>&1; then
    echo "=== Upstream PR status (drop local patch once merged) ==="
    for pr in 40 43; do
        gh pr view "$pr" -R MiaAI-Lab/DeepSeek-V4.1-Flash-1214-4x-DGX-Sparks \
            --json number,state,title --jq '"  #\(.number) [\(.state)] \(.title)"' 2>/dev/null || true
    done
fi

if [[ "$CHECK_ONLY" == 1 || -z "$incoming" ]]; then
    exit 0
fi

echo "=== Merging upstream/main into gx10/1214-ring ==="
if ! git merge --no-ff upstream/main -m "Merge upstream/main ($(git rev-parse --short upstream/main)) into gx10/1214-ring"; then
    echo ""
    echo "Merge conflicts detected. Resolve them, run:"
    echo "  (cd ds41f-4xgx10-switchless/frontend && cargo test --offline)"
    echo "  git commit"
    echo "Then run: tools/gx10/deploy.sh"
    exit 1
fi

echo "=== Running Rust frontend unit tests ==="
(cd ds41f-4xgx10-switchless/frontend && cargo test --offline)

echo ""
echo "Update complete on gx10/1214-ring ($(git rev-parse --short HEAD))."
echo "Next: git push origin gx10/1214-ring && tools/gx10/deploy.sh"
