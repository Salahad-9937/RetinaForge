#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
ROOT="$TMP/repo"; mkdir -p "$ROOT/scripts/engineering"; cp "$SCRIPT_DIR/../../engineering/pems.sh" "$ROOT/scripts/engineering/pems.sh"; cp "$SCRIPT_DIR/../../engineering/evidence.sh" "$ROOT/scripts/engineering/evidence.sh"; cp "$SCRIPT_DIR/../../engineering/policy.sh" "$ROOT/scripts/engineering/policy.sh"; chmod +x "$ROOT/scripts/engineering/pems.sh"
pass(){ printf 'PASS: %s\n' "$1"; }
P="$ROOT/scripts/engineering/pems.sh"; "$P" init >/dev/null
printf '# User-maintained PEMS policy\n' > "$ROOT/.project/PEMS.md"
"$P" init >/dev/null
grep -Fq 'User-maintained PEMS policy' "$ROOT/.project/PEMS.md" || { printf 'FAIL: init preserves user-maintained PEMS documentation\n' >&2; exit 1; }
pass 'init preserves existing PEMS policy documentation'
expect_fail(){ local label=$1; shift; if "$P" "$@" >"$TMP/out" 2>"$TMP/err"; then printf 'FAIL: %s\n' "$label" >&2; exit 1; fi; pass "$label"; }
"$P" record add control CTRL-001 --title 'Input validation' --description 'Validate parser input' --status NOT_CONFIGURED
expect_fail 'new audit cannot bypass PLANNED state' record add audit AUD-BAD --title 'Bypass' --description 'Invalid lifecycle' --status COMPLETED --evidence 'report:1'
"$P" record add audit AUD-001 --title 'Input boundary audit' --description 'Review parser boundary handling' --status PLANNED
expect_fail 'generic record update cannot bypass audit lifecycle' record update audit AUD-001 --status COMPLETED --evidence 'report:1'
expect_fail 'cannot complete audit without coverage' audit complete AUD-001 --evidence 'report:empty'
"$P" audit scope-add AUD-001 CTRL-001 --criterion 'Malformed lengths are rejected' --method human
expect_fail 'human review requires reviewer' audit assess AUD-001 CTRL-001 --result FAIL --evidence 'test-log:1'
"$P" audit assess AUD-001 CTRL-001 --result FAIL --evidence 'test-log:1' --reviewer 'reviewer-a'
"$P" record add finding FIND-001 --title 'Parser accepts malformed length' --description 'Boundary validation is missing' --status OPEN --related audit:AUD-001
"$P" audit remediation AUD-001
expect_fail 'audit-linked finding cannot close before recheck' record update finding FIND-001 --status CLOSED --resolution 'Fixed parser' --evidence 'regression-test:1'
"$P" audit recheck AUD-001
expect_fail 'cannot complete while finding remains open' audit complete AUD-001 --evidence 'audit-report:1'
"$P" audit assess AUD-001 CTRL-001 --result PASS --evidence 'regression-test:1' --reviewer 'reviewer-b'
"$P" record update finding FIND-001 --status CLOSED --resolution 'Added bounds validation' --evidence 'regression-test:1'
"$P" audit complete AUD-001 --evidence 'audit-report:final'
"$P" validate >/dev/null
"$P" audit report AUD-001 > "$TMP/report"
grep -Fq $'CTRL-001\tMalformed lengths are rejected\thuman\tFAIL' "$TMP/report" || { printf 'FAIL: audit report preserves initial result\n' >&2; exit 1; }
grep -Fq $'\tPASS\tregression-test:1\treviewer-b' "$TMP/report" || { printf 'FAIL: audit report preserves recheck\n' >&2; exit 1; }
grep -Fq $'\taudit\tAUD-001\tCOMPLETE' "$ROOT/.project/pems-events.tsv" || { printf 'FAIL: audit completion is journaled\n' >&2; exit 1; }
"$P" record add control CTRL-002 --title 'Build validation' --description 'Build validation check' --status NOT_CONFIGURED
"$P" record add audit AUD-002 --title 'Automated build audit' --description 'Verify build control' --status PLANNED
"$P" audit scope-add AUD-002 CTRL-002 --criterion 'Build job passes' --method automated
"$P" audit assess AUD-002 CTRL-002 --result PASS --evidence 'ci-run:456'
"$P" audit complete AUD-002 --evidence 'audit-report:automated'
"$P" validate >/dev/null
pass 'automated direct-completion path without human reviewer'
"$P" record add control CTRL-003 --title 'External scanner' --description 'Run external scanner' --status NOT_CONFIGURED
"$P" record add audit AUD-003 --title 'Scanner audit' --description 'Check scanner control' --status PLANNED
"$P" audit scope-add AUD-003 CTRL-003 --criterion 'Scanner completes successfully' --method automated
"$P" audit assess AUD-003 CTRL-003 --result BLOCKED --evidence 'scanner-run:blocked'
"$P" audit assess AUD-003 CTRL-003 --result PASS --evidence 'scanner-run:resolved'
"$P" audit complete AUD-003 --evidence 'audit-report:unblocked'
pass 'blocked assessment can be reassessed after blocker resolution'
# Verify crash recovery for the dedicated audit-scope register.
cp "$ROOT/.project/audit-scope.tsv" "$TMP/scope.before"
cp "$ROOT/.project/pems-events.tsv" "$TMP/events.before"
mkdir "$ROOT/.project/.pems-transaction"
cp "$TMP/scope.before" "$ROOT/.project/.pems-transaction/register.tsv"
cp "$TMP/events.before" "$ROOT/.project/.pems-transaction/events.tsv"
printf 'audit-scope.tsv\n' > "$ROOT/.project/.pems-transaction/register-name"
printf '2099-01-01T00:00:00Z\taudit\tAUD-002\tASSESS\tinterrupted mutation\n' > "$ROOT/.project/.pems-transaction/event.tsv"
awk -F '\t' -v OFS='\t' 'NR==1{print;next}$1=="AUD-002"{$3="interrupted mutation"}{print}' "$ROOT/.project/audit-scope.tsv" > "$TMP/scope.mutated"
mv "$TMP/scope.mutated" "$ROOT/.project/audit-scope.tsv"
"$P" validate >/dev/null
cmp -s "$TMP/scope.before" "$ROOT/.project/audit-scope.tsv" || { printf 'FAIL: audit-scope rollback recovery\n' >&2; exit 1; }
pass 'audit-scope transaction rollback recovery'
cp "$ROOT/.project/audit-scope.tsv" "$TMP/scope.before-commit"
cp "$ROOT/.project/pems-events.tsv" "$TMP/events.before-commit"
mkdir "$ROOT/.project/.pems-transaction"
cp "$TMP/scope.before-commit" "$ROOT/.project/.pems-transaction/register.tsv"
cp "$TMP/events.before-commit" "$ROOT/.project/.pems-transaction/events.tsv"
printf 'audit-scope.tsv\n' > "$ROOT/.project/.pems-transaction/register-name"
printf '2099-01-01T00:00:01Z\taudit\tAUD-002\tASSESS\tcommitted mutation\n' > "$ROOT/.project/.pems-transaction/event.tsv"
awk -F '\t' -v OFS='\t' 'NR==1{print;next}$1=="AUD-002"{$3="committed mutation"}{print}' "$ROOT/.project/audit-scope.tsv" > "$TMP/scope.committed"
mv "$TMP/scope.committed" "$ROOT/.project/audit-scope.tsv"
cat "$ROOT/.project/.pems-transaction/event.tsv" >> "$ROOT/.project/pems-events.tsv"
"$P" validate >/dev/null
grep -Fq 'committed mutation' "$ROOT/.project/audit-scope.tsv" || { printf 'FAIL: audit-scope committed recovery\n' >&2; exit 1; }
grep -Fq 'committed mutation' "$ROOT/.project/pems-events.tsv" || { printf 'FAIL: audit-scope committed event recovery\n' >&2; exit 1; }
pass 'audit-scope committed transaction recovery'
pass 'audit lifecycle, evidence, human review, findings, recheck, completion, and validation'
printf 'Audit regression tests: 12 passed\n'
