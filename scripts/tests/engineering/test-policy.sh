#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
ROOT="$TMP/repo"; mkdir -p "$ROOT/scripts/engineering"
for f in pems.sh evidence.sh policy.sh; do cp "$SCRIPT_DIR/../../engineering/$f" "$ROOT/scripts/engineering/$f"; done
P="$ROOT/scripts/engineering/pems.sh"; PASS=0
pass(){ printf 'PASS: %s\n' "$1"; ((PASS+=1)); }
fail(){ printf 'FAIL: %s\n' "$1" >&2; exit 1; }
expect_fail(){ local label=$1; shift; if "$P" "$@" >"$TMP/out" 2>"$TMP/err"; then fail "$label"; fi; pass "$label"; }
"$P" init >/dev/null
"$ROOT/scripts/engineering/policy.sh" >"$TMP/help"; grep -q "Usage:" "$TMP/help" || fail "policy help without arguments"; pass "policy help without arguments exits successfully"
"$P" policy validate >/dev/null; pass 'initialize and validate versioned default policy'
"$P" record add requirement REQ-001 --title 'Requirement' --description 'Description' --status PROPOSED >/dev/null
# Replace the wildcard transition with a constrained transition for this state.
printf '1\ttransition\trequirement:PROPOSED\tAPPROVED\n1\trelease-gate\tprimary\tcontrol:CTRL-001:PASSED\n' >> "$ROOT/.project/policy.tsv"
"$P" policy validate >/dev/null; pass 'validate configured transition and release gate'
expect_fail 'reject transition excluded by project policy' record update requirement REQ-001 --status VERIFIED
expect_fail 'release check blocks a missing gate record' policy release-check
"$P" record add control CTRL-001 --title 'Release check' --description 'Required release control' --status PASSED --evidence 'ci:run-1' >/dev/null
"$P" policy release-check >/dev/null; pass 'release check passes when configured gate is satisfied'
# Required fields are enforced by policy, not only by built-in register rules.
printf '1\trequired\tdecision\ttitle,description,owner\n' >> "$ROOT/.project/policy.tsv"
expect_fail 'enforce project-defined required fields' record add decision DEC-001 --title 'Decision' --description 'Needs accountable owner' --status PROPOSED
expect_fail 'reject risk acceptance by an undeclared role' record add risk RSK-001 --title 'Risk' --description 'Risk description' --status ACCEPTED --owner 'MAINTAINER:alice' --resolution 'Accepted rationale'
printf '1\ttransition\tcontrol:NOT_CONFIGURED\tNOT_A_STATE\n' >> "$ROOT/.project/policy.tsv"
expect_fail 'reject transition to an unknown lifecycle state' policy validate
sed -i '$d' "$ROOT/.project/policy.tsv"
# Malformed policy cannot be accepted.
printf 'bad\tunknown\tkey\tvalue\n' >> "$ROOT/.project/policy.tsv"
expect_fail 'reject malformed policy configuration' policy validate
printf 'Policy regression tests: %d passed\n' "$PASS"
