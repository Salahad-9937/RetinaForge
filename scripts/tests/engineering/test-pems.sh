#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
ROOT="$TMP/repo"; mkdir -p "$ROOT/scripts/engineering" "$ROOT/docs"
cp "$SCRIPT_DIR/../../engineering/pems.sh" "$ROOT/scripts/engineering/pems.sh"; cp "$SCRIPT_DIR/../../engineering/evidence.sh" "$ROOT/scripts/engineering/evidence.sh"; cp "$SCRIPT_DIR/../../engineering/policy.sh" "$ROOT/scripts/engineering/policy.sh"; chmod +x "$ROOT/scripts/engineering/pems.sh"
printf '# Test\n\n## Section {#section}\n' > "$ROOT/docs/source.md"
P="$ROOT/scripts/engineering/pems.sh"; PASS=0
pass(){ printf 'PASS: %s\n' "$1"; ((PASS+=1)); }
fail(){ printf 'FAIL: %s\n' "$1" >&2; exit 1; }
expect_fail(){ local label=$1; shift; if "$P" "$@" >"$TMP/out" 2>"$TMP/err"; then fail "$label"; fi; pass "$label"; }
"$P" init >/dev/null; pass 'initialize typed registers'
printf 'id\tphase\ttitle\tobjective\tacceptance\tdepends_on\tsources\texecution\tverification\tfreshness\tresult\tevidence\treason\tresume_state\tcreated_at\tupdated_at\nTASK-001\tTEST\tTest task\tTask objective\tTask acceptance\t-\t-\tPLANNED\tPENDING\tCURRENT\t-\t-\t-\t-\t2026-12-12T00:00:00Z\t2026-12-12T00:00:00Z\n' > "$TMP/repo/.project/tasks.tsv"
"$P" record add requirement REQ-001 --title 'Input contract' --description 'Define sensor input contract' --status PROPOSED --source docs/source.md#section
pass 'add requirement with source anchor'
"$P" record add evidence EVD-001 --title 'Test log' --description 'CI test output' --status RECORDED --source docs/source.md
"$P" record add control CTRL-001 --title 'Regression suite' --description 'Run the project regression suite' --status PASSED --evidence 'EVD-001: CI run 42' --related requirement:REQ-001,task:TASK-001
pass 'record passed control with evidence and relation'
expect_fail 'reject passed control without evidence' record add control CTRL-002 --title 'Missing evidence' --description 'Must not pass' --status PASSED
"$P" record add finding FIND-001 --title 'Missing boundary check' --description 'Input validation gap' --status OPEN --source docs/source.md#section
expect_fail 'reject closed finding without resolution and evidence' record update finding FIND-001 --status CLOSED
"$P" record update finding FIND-001 --status CLOSED --resolution 'Added validation and regression test' --evidence 'EVD-001: regression test'
pass 'close finding with resolution and evidence'
"$P" record add risk RSK-001 --title 'Unreviewed dependency' --description 'Dependency may be unsupported' --status ACCEPTED --owner 'OWNER:maintainer' --resolution 'Accepted temporarily pending monthly review'
pass 'accepted risk requires owner and rationale without a deadline'
# Traceability: requirements must link to a decision, an executable task,
# a source artifact, and reviewed evidence before they can be VERIFIED.
awk -F '\t' -v OFS='\t' 'NR==1{print;next}$1=="TASK-001"{$8="DELIVERED";$9="PASSED";$10="CURRENT"}{print}' "$ROOT/.project/tasks.tsv" > "$TMP/tasks.updated"
mv "$TMP/tasks.updated" "$ROOT/.project/tasks.tsv"
"$P" record add decision DEC-001 --title 'Input contract decision' --description 'Adopt explicit sensor input contract' --status ACCEPTED --resolution 'Chosen after interface review'
"$P" record add evidence EVD-TRACE --title 'Requirement verification report' --description 'Reviewed verification output' --status RECORDED --source docs/source.md
expect_fail 'reject direct REVIEWED status bypass' record update evidence EVD-TRACE --status REVIEWED
"$ROOT/scripts/engineering/evidence.sh" capture EVD-TRACE --file docs/source.md >/dev/null
chmod +x "$ROOT/scripts/engineering/evidence.sh"
printf 'evidence payload\n' > "$ROOT/docs/evidence.txt"
"$P" record add evidence EVD-TAMPER --title 'Tamper test' --description 'Detect altered evidence bytes' --status RECORDED
"$ROOT/scripts/engineering/evidence.sh" capture EVD-TAMPER --file docs/evidence.txt >/dev/null
"$ROOT/scripts/engineering/evidence.sh" verify EVD-TAMPER >/dev/null || fail 'captured file evidence verifies'
printf 'modified payload\n' > "$ROOT/docs/evidence.txt"
if "$ROOT/scripts/engineering/evidence.sh" verify EVD-TAMPER >"$TMP/out" 2>"$TMP/err"; then fail 'modified evidence payload was accepted'; fi; pass 'detect modified evidence payload'

"$ROOT/scripts/engineering/evidence.sh" review EVD-TRACE --reviewer "test reviewer" >/dev/null
"$P" record add requirement REQ-TRACE --title 'Traceable input contract' --description 'The input contract must be explicit' --status VERIFIED --source docs/source.md#section --evidence 'EVD-TRACE: verification report' --related task:TASK-001,decision:DEC-001,evidence:EVD-TRACE
"$P" trace check > "$TMP/trace-ok" || fail 'complete requirement trace passes'
grep -Fq 'REQ-TRACE' "$TMP/trace-ok" || fail 'trace report includes requirement'
pass 'verified requirement has task, decision, source, and reviewed evidence'
"$P" record add requirement REQ-GAP --title 'Unlinked requirement' --description 'Intentionally incomplete trace' --status APPROVED
expect_fail 'trace check detects missing implementation links' trace check
"$P" trace report > "$TMP/trace-report"; grep -Fq 'missing-task,missing-decision' "$TMP/trace-report" || fail 'trace report explains gaps'; pass 'trace report identifies missing links'
# A changed source invalidates reviewed evidence and therefore breaks VERIFIED trace.
"$P" impact --apply docs/source.md > "$TMP/impact-evidence"
grep -Fq 'EVD-TRACE' "$TMP/impact-evidence" || fail 'impact output reports source evidence invalidation'
expect_fail 'trace check rejects invalidated verification evidence' trace check
"$P" record show evidence EVD-TRACE | grep -Fq $'EVD-TRACE\tINVALIDATED' || fail 'source change invalidates evidence record'
pass 'source changes invalidate evidence used by verified requirements'
printf 'external source\n' > "$TMP/outside.md"; ln -s "$TMP/outside.md" "$ROOT/docs/outside.md"
expect_fail 'reject source symlink escaping repository' record add finding FIND-EXT --title 'External source' --description 'Must remain inside root' --status OPEN --source docs/outside.md
expect_fail 'reject malformed due date' record add schedule SCH-001 --title 'Review' --description 'Monthly review' --status ACTIVE --due tomorrow
expect_fail 'reject unresolved cross-register relation' record add decision DEC-001 --title 'Decision' --description 'Test relation validation' --status PROPOSED --related risk:RSK-404
expect_fail 'reject unresolved project-task relation' record add decision DEC-002 --title 'Task link' --description 'Missing task' --status PROPOSED --related task:TASK-404
expect_fail 'show rejects unknown record IDs' record show finding FIND-404
"$P" validate >/dev/null; pass 'validate all registers and cross-references'
"$P" report > "$TMP/report"; grep -Fq 'finding' "$TMP/report" || fail 'report lists registers'; pass 'generate engineering status report'
# Simulate interruption after the register update but before event append.
cp "$ROOT/.project/registers/control.tsv" "$TMP/control.before"
cp "$ROOT/.project/pems-events.tsv" "$TMP/events.before"
mkdir "$ROOT/.project/.pems-transaction"
cp "$TMP/control.before" "$ROOT/.project/.pems-transaction/register.tsv"
cp "$TMP/events.before" "$ROOT/.project/.pems-transaction/events.tsv"
printf 'control.tsv\n' > "$ROOT/.project/.pems-transaction/register-name"
printf '2099-01-01T00:00:00Z\tcontrol\tCTRL-001\tUPDATE\tinterrupted update\n' > "$ROOT/.project/.pems-transaction/event.tsv"
awk -F '\t' -v OFS='\t' 'NR==1{print;next}$1=="CTRL-001"{$4="interrupted mutation"}{print}' "$ROOT/.project/registers/control.tsv" > "$TMP/control.mutated"
mv "$TMP/control.mutated" "$ROOT/.project/registers/control.tsv"
"$P" validate >/dev/null
cmp -s "$TMP/control.before" "$ROOT/.project/registers/control.tsv" || fail 'interrupted PEMS transaction restores register'
[[ ! -e "$ROOT/.project/.pems-transaction" ]] || fail 'interrupted PEMS transaction clears journal'
pass 'rollback interrupted register update'
# Simulate interruption after event append: recovery must preserve the commit.
cp "$ROOT/.project/registers/control.tsv" "$TMP/control.before-commit"
cp "$ROOT/.project/pems-events.tsv" "$TMP/events.before-commit"
mkdir "$ROOT/.project/.pems-transaction"
cp "$TMP/control.before-commit" "$ROOT/.project/.pems-transaction/register.tsv"
cp "$TMP/events.before-commit" "$ROOT/.project/.pems-transaction/events.tsv"
printf 'control.tsv\n' > "$ROOT/.project/.pems-transaction/register-name"
printf '2099-01-01T00:00:01Z\tcontrol\tCTRL-001\tUPDATE\tcommitted update\n' > "$ROOT/.project/.pems-transaction/event.tsv"
awk -F '\t' -v OFS='\t' 'NR==1{print;next}$1=="CTRL-001"{$4="committed mutation"}{print}' "$ROOT/.project/registers/control.tsv" > "$TMP/control.committed"
mv "$TMP/control.committed" "$ROOT/.project/registers/control.tsv"
cat "$ROOT/.project/.pems-transaction/event.tsv" >> "$ROOT/.project/pems-events.tsv"
"$P" report >/dev/null
grep -Fq 'committed mutation' "$ROOT/.project/registers/control.tsv" || fail 'committed PEMS transaction preserves register'
grep -Fq 'committed update' "$ROOT/.project/pems-events.tsv" || fail 'committed PEMS transaction preserves event'
[[ ! -e "$ROOT/.project/.pems-transaction" ]] || fail 'committed PEMS transaction clears journal'
pass 'preserve completed register update and event'
# Corrupt a register to ensure direct edits cannot bypass validation.
printf 'BROKEN\tINVALID\tbad\tbad\t-\t-\t-\t-\t-\t-\tbad\tbad\n' >> "$ROOT/.project/registers/risk.tsv"
expect_fail 'detect malformed register timestamp/status' validate
printf 'PEMS regression tests: %d passed\n' "$PASS"
