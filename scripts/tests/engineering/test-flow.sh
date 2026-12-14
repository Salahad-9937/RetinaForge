#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
ROOT="$TMP/repo"; mkdir -p "$ROOT/scripts/engineering"; cp "$SCRIPT_DIR/../../engineering/pems.sh" "$ROOT/scripts/engineering/pems.sh"; cp "$SCRIPT_DIR/../../engineering/evidence.sh" "$ROOT/scripts/engineering/evidence.sh"; cp "$SCRIPT_DIR/../../engineering/policy.sh" "$ROOT/scripts/engineering/policy.sh"; chmod +x "$ROOT/scripts/engineering/pems.sh"
P="$ROOT/scripts/engineering/pems.sh"; PASS=0
pass(){ printf 'PASS: %s\n' "$1"; ((PASS+=1)); }
expect_fail(){ local label=$1; shift; if "$P" "$@" >"$TMP/out" 2>"$TMP/err"; then printf 'FAIL: %s\n' "$label" >&2; exit 1; fi; pass "$label"; }
"$P" init >/dev/null; pass 'initialize sequence register'
"$P" flow add STEP-001 --title 'Define requirements' --trigger 'new project or changed scope' >/dev/null
"$P" flow add STEP-002 --title 'Architecture review' --depends-on STEP-001 --trigger 'requirements accepted' >/dev/null
"$P" flow add STEP-003 --title 'Implementation' --depends-on STEP-002 --trigger 'design accepted' >/dev/null
"$P" flow add STEP-004 --title 'Verification' --depends-on STEP-003 --trigger 'implementation submitted' >/dev/null
expect_fail 'cannot start work with unfinished dependency' flow start STEP-002
"$P" flow ready | grep -Fq STEP-001 || { echo 'FAIL: first step should be ready' >&2; exit 1; }; pass 'derive ready work from dependency graph'
"$P" flow start STEP-001 >/dev/null
"$P" flow submit STEP-001 >/dev/null
expect_fail 'cannot verify without evidence' flow verify STEP-001 --evidence -
"$P" flow verify STEP-001 --evidence 'review:requirements-accepted' >/dev/null
"$P" flow start STEP-002 >/dev/null
"$P" flow submit STEP-002 >/dev/null
"$P" flow verify STEP-002 --evidence 'review:architecture' >/dev/null
"$P" flow start STEP-003 >/dev/null
"$P" flow submit STEP-003 >/dev/null
"$P" flow verify STEP-003 --evidence 'commit:implementation' >/dev/null
"$P" flow start STEP-004 >/dev/null
"$P" flow submit STEP-004 >/dev/null
"$P" flow verify STEP-004 --evidence 'test:verification' >/dev/null
pass 'execute dependency-ordered workflow with evidence gate'
"$P" flow invalidate STEP-002 --reason 'architecture decision changed' >/dev/null
"$P" flow show STEP-002 | grep -Fq $'STEP-002\tArchitecture review\tSTEP-001\trequirements accepted\tSTALE' || { echo 'FAIL: upstream item stale' >&2; exit 1; }
"$P" flow show STEP-003 | grep -Fq $'STEP-003\tImplementation\tSTEP-002\tdesign accepted\tSTALE' || { echo 'FAIL: downstream stale propagation' >&2; exit 1; }
"$P" flow show STEP-004 | grep -Fq $'STEP-004\tVerification\tSTEP-003\timplementation submitted\tSTALE' || { echo 'FAIL: transitive stale propagation' >&2; exit 1; }
pass 'invalidate downstream completed work transitively'
expect_fail 'cannot start stale work until dependency passes again' flow start STEP-003
# Workflow register mutations must use the shared recoverable transaction journal.
[[ ! -e "$ROOT/.project/.pems-transaction" ]] || { echo 'FAIL: workflow transaction journal left behind' >&2; exit 1; }; pass 'workflow mutations commit and clear transaction journal'
cp "$ROOT/.project/workflow.tsv" "$TMP/workflow.before-cycle"
awk -F '	' -v OFS='	' 'NR==1{print;next}$1=="STEP-001"{$3="STEP-004"}{print}' "$ROOT/.project/workflow.tsv" > "$TMP/workflow.cycle"
mv "$TMP/workflow.cycle" "$ROOT/.project/workflow.tsv"
expect_fail 'detect dependency cycles introduced by manual register edits' validate
mv "$TMP/workflow.before-cycle" "$ROOT/.project/workflow.tsv"
"$P" validate >/dev/null; pass 'validate workflow graph and event log'
printf 'Workflow regression tests: %d passed\n' "$PASS"
