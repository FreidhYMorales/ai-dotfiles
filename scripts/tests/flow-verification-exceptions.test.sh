#!/usr/bin/env bash
set -eu
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
pair="$root/plugins/flow/skills/pair/SKILL.md"
verifier="$root/plugins/flow/agents/verifier.md"

rg -Fq 'static-check evidence' "$pair"
rg -Fq 'approved assertion correction' "$pair"
rg -Fq 'characterization test' "$pair"
rg -Fq 'prior verdicts remain unchanged' "$pair"
rg -Fq 'static-check evidence' "$verifier"
rg -Fq 'approved assertion correction' "$verifier"
rg -Fq 'prior verdicts remain unchanged' "$verifier"
