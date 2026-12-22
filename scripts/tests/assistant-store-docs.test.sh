#!/usr/bin/env bash
# Structural test: the docs name the npu-assistant's own engram store, which
# engram-backup and ai-update now carry next to the agents' store.
# Run: bash scripts/tests/assistant-store-docs.test.sh
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
failures=0
# shellcheck disable=SC2088 # the literal text the docs show, not a path to expand
STORE='~/.local/share/npu-assistant/engram'

assert() {
  local label=$1
  shift
  if "$@"; then
    printf 'PASS  %s\n' "$label"
  else
    printf 'FAIL  %s\n' "$label"
    failures=$((failures + 1))
  fi
}

# names FILE: FILE names the assistant's store by its data dir.
names() { grep -qF "$STORE" "$ROOT/$1"; }

# restore_names_it: the recovery guide's restore step names the store it brings back.
restore_names_it() {
  awk '/^## 4\./ { on = 1; next } /^## / { on = 0 } on' "$ROOT/docs/recovery.md" | grep -qF "$STORE"
}

echo "== the docs name the assistant's store =="
assert 'the recovery guide names the assistant store' names docs/recovery.md
assert 'the restore step says it brings the assistant store back' restore_names_it
assert 'the README names the assistant store' names README.md

((failures == 0))
