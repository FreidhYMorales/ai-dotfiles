#!/usr/bin/env bash
# Structural test: the local-worker benchmark lives in local-models-npu, so this
# repo carries no copy of it (no bench/worker, no bench check, no cheat sheets).
# Run: bash scripts/tests/no-bench-copy.test.sh
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
failures=0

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

# absent PATH: nothing at PATH under the repo root.
absent() { [[ ! -e $ROOT/$1 ]]; }

# unnamed PATTERN: no tracked file outside the history logs (docs/plans/,
# docs/ideas.md) and this test names PATTERN.
unnamed() {
  local hits
  hits=$(git -C "$ROOT" grep -lF -e "$1" -- . ':!docs/plans/' ':!docs/ideas.md' \
    ':!scripts/tests/no-bench-copy.test.sh')
  [[ -z $hits ]] || printf '%s\n' "$hits"
  [[ -z $hits ]]
}

echo "== the benchmark copy is gone =="
assert 'no bench/worker' absent bench/worker
assert 'no bench check' absent scripts/check-bench.sh
assert 'no bench check test' absent scripts/tests/check-bench.test.sh
assert 'no delegate-local cheat sheets' absent plugins/toolkit/skills/delegate-local/cheatsheets

echo "== nothing names it =="
assert 'nothing names bench/worker' unnamed 'bench/worker'
assert 'nothing names check-bench' unnamed 'check-bench'
assert 'nothing names the old cheat sheet path' unnamed 'delegate-local/cheatsheets'

# points FILE: FILE names local-models-npu, the benchmark's home.
points() { grep -qF 'local-models-npu' "$ROOT/$1"; }

echo "== the docs point to the benchmark's home =="
assert 'README points to local-models-npu' points README.md
assert 'local-workers.md points to local-models-npu' points docs/local-workers.md
assert 'delegate-local points to local-models-npu' points plugins/toolkit/skills/delegate-local/SKILL.md

# lists_no_bench_step: the README no longer lists bench validation as a check step.
lists_no_bench_step() { ! grep -qF 'bench task validation' "$ROOT/README.md"; }
assert 'README lists no bench check step' lists_no_bench_step

((failures == 0))
