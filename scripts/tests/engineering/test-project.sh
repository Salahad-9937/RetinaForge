#!/usr/bin/env bash
# Regression tests for scripts/engineering/project.sh. Uses an isolated temporary repository.
set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
PROJECT_SCRIPT="$SCRIPT_DIR/../../engineering/project.sh"
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
ROOT="$TMP/repo"
mkdir -p "$ROOT/scripts/engineering" "$ROOT/docs"
cp -- "$PROJECT_SCRIPT" "$ROOT/scripts/engineering/project.sh"
cp -- "$SCRIPT_DIR/../../engineering/pems.sh" "$ROOT/scripts/engineering/pems.sh"
cp -- "$SCRIPT_DIR/../../engineering/evidence.sh" "$ROOT/scripts/engineering/evidence.sh"
cp -- "$SCRIPT_DIR/../../engineering/policy.sh" "$ROOT/scripts/engineering/policy.sh"
chmod +x "$ROOT/scripts/engineering/project.sh"
cd "$ROOT"
git init -q
git config user.name 'Project Tool Tests'
git config user.email 'project-tool-tests@example.invalid'
printf '# Test source\n\n## Source section {#source-section}\n\nVerbatim source content.\n' > docs/source.md
printf 'External content must not be included.\n' > "$TMP/outside.md"
ln -s "$TMP/outside.md" docs/outside-link.md
git add docs
git commit -qm 'Add test fixtures'

PROJECT="$ROOT/scripts/engineering/project.sh"
PASS=0

pass() { printf 'PASS: %s\n' "$1"; ((PASS+=1)); }
run() { "$PROJECT" "$@" >/dev/null; }
expect_fail() {
  local label=$1; shift
  if "$PROJECT" "$@" >"$TMP/stdout" 2>"$TMP/stderr"; then
    printf 'FAIL: %s (command unexpectedly succeeded)\n' "$label" >&2
    exit 1
  fi
  pass "$label"
}
assert_contains() {
  local file=$1 text=$2 label=$3
  grep -Fq -- "$text" "$file" || { printf 'FAIL: %s\n' "$label" >&2; exit 1; }
  pass "$label"
}
revise() { run plan revise --reason 'Regression test' --change "$1"; }

run init
pass 'initialize project state'
run task add TASK-01 --title 'First task' --objective 'First objective' --acceptance 'First criterion' --sources 'docs/source.md#source-section'
pass 'create task with anchored source'
revise 'add first task'
pass 'record initial plan revision'
"$PROJECT" task show TASK-01 > "$TMP/show"
assert_contains "$TMP/show" 'Dependencies:' 'task show renders dependencies without error'
assert_contains "$TMP/show" 'Readiness:       READY' 'task show reports readiness'
"$PROJECT" task context TASK-01 > "$TMP/context-path"
context_path=$(awk '/^Context bundle:/ {print $3}' "$TMP/context-path")
[[ -f "$ROOT/$context_path" ]] || { echo 'FAIL: context bundle created' >&2; exit 1; }
assert_contains "$ROOT/$context_path" 'Verbatim source content.' 'task context includes selected source verbatim'
run task add TASK-02 --title 'Second task' --objective 'Second objective' --acceptance 'Second criterion' --depends-on TASK-01
revise 'add dependent task'
"$PROJECT" task list > "$TMP/list"
assert_contains "$TMP/list" 'WAITING_FOR_DEPENDENCIES' 'dependent task waits for prerequisite'
expect_fail 'cannot start task with unverified dependency' task start TASK-02
run task start TASK-01
"$PROJECT" task history TASK-01 > "$TMP/history"
assert_contains "$TMP/history" 'START' 'task history displays recorded transitions'
run task deliver TASK-01 --result 'First result'
run task verify TASK-01 --evidence 'Reviewed first result'
"$PROJECT" task history TASK-01 > "$TMP/history"
assert_contains "$TMP/history" 'Reviewed first result' 'task history displays event details'
"$PROJECT" task list > "$TMP/list"
assert_contains "$TMP/list" 'READY' 'dependent task becomes ready after prerequisite verification'
run task start TASK-02
expect_fail 'planning fields cannot be edited after execution starts' task edit TASK-02 --title 'Changed after start'
expect_fail 'task edit requires at least one field' task edit TASK-01
expect_fail 'task edit rejects unknown dependency' task edit TASK-01 --depends-on TASK-404
expect_fail 'task edit rejects invalid source anchor' task edit TASK-01 --sources 'docs/source.md#missing-anchor'
expect_fail 'task add rejects source symlinks escaping the repository' task add TASK-OUT --title 'External source' --objective 'Reject external source' --acceptance 'Path remains inside repository' --sources 'docs/outside-link.md'
expect_fail 'task edit rejects dependency cycle' task edit TASK-01 --depends-on TASK-02

# Verify dependency/source clearing and that the edit dirties the plan.
run task add TASK-03 --title 'Third task' --objective 'Third objective' --acceptance 'Third criterion' --depends-on TASK-02 --sources 'docs/source.md#source-section'
revise 'add third task'
run task edit TASK-03 --depends-on '' --sources '' --title 'Edited third task' --phase DOCS
"$PROJECT" plan status > "$TMP/plan"
assert_contains "$TMP/plan" 'PENDING REVISION' 'planning edits require a new plan revision'
"$PROJECT" task show TASK-03 > "$TMP/show"
assert_contains "$TMP/show" 'Title:           Edited third task' 'task edit updates title'
assert_contains "$TMP/show" 'Dependencies:    -' 'task edit clears dependencies'
assert_contains "$TMP/show" 'Sources:         -' 'task edit clears sources'
revise 'edit third task'
"$PROJECT" task list --phase DOCS > "$TMP/filtered"
assert_contains "$TMP/filtered" 'TASK-03' 'task list filters by phase'
if grep -Fq 'TASK-01' "$TMP/filtered"; then echo 'FAIL: phase filter excludes unrelated tasks' >&2; exit 1; fi
pass 'task list phase filter excludes unrelated tasks'
"$PROJECT" task list --execution DELIVERED --verification PASSED > "$TMP/filtered"
assert_contains "$TMP/filtered" 'TASK-01' 'task list combines execution and verification filters'
"$PROJECT" task list --freshness CURRENT > "$TMP/filtered"
assert_contains "$TMP/filtered" 'TASK-01' 'task list filters by result freshness'
"$PROJECT" task list --readiness READY --query 'Edited third task' > "$TMP/filtered"
assert_contains "$TMP/filtered" 'TASK-03' 'task list combines readiness and text filters'
"$PROJECT" task list --query 'no such task text' > "$TMP/filtered"
assert_contains "$TMP/filtered" 'No tasks match' 'task list reports an empty filter result'
expect_fail 'task list rejects an invalid execution filter' task list --execution RUNNING
expect_fail 'task list rejects unknown options' task list --unknown value

# A manually introduced cycle must also be rejected by the integrity checker.
cp -- .project/tasks.tsv "$TMP/tasks.tsv.backup"
awk -F '\t' -v OFS='\t' '{if (NR>1 && $1=="TASK-01") $6="TASK-02"; print}' \
  .project/tasks.tsv > "$TMP/tasks.tsv.cyclic"
mv -- "$TMP/tasks.tsv.cyclic" .project/tasks.tsv
expect_fail 'validate rejects cycles inserted directly into the task register' validate
mv -- "$TMP/tasks.tsv.backup" .project/tasks.tsv

# Event records must have valid timestamps and action identifiers.
cp -- .project/events.tsv "$TMP/events.tsv.backup"
awk -F '\t' -v OFS='\t' 'NR==2 {$1="not-a-timestamp"} {print}' .project/events.tsv > "$TMP/events.tsv.bad"
mv -- "$TMP/events.tsv.bad" .project/events.tsv
expect_fail 'validate rejects malformed event timestamps' validate
mv -- "$TMP/events.tsv.backup" .project/events.tsv
cp -- .project/events.tsv "$TMP/events.tsv.backup"
awk -F '\t' -v OFS='\t' 'NR==2 {$3="bad action"} {print}' .project/events.tsv > "$TMP/events.tsv.bad"
mv -- "$TMP/events.tsv.bad" .project/events.tsv
expect_fail 'validate rejects malformed event actions' validate
mv -- "$TMP/events.tsv.backup" .project/events.tsv

cp -- .project/tasks.tsv "$TMP/tasks.tsv.backup"
awk -F '\t' -v OFS='\t' 'NR==2 {$15="not-a-timestamp"} {print}' .project/tasks.tsv > "$TMP/tasks.tsv.bad"
mv -- "$TMP/tasks.tsv.bad" .project/tasks.tsv
expect_fail 'validate rejects malformed task creation timestamps' validate
mv -- "$TMP/tasks.tsv.backup" .project/tasks.tsv

cp -- .project/plan/revisions.tsv "$TMP/revisions.tsv.backup"
awk -F '\t' -v OFS='\t' 'NR==2 {$3="not-a-timestamp"} {print}' .project/plan/revisions.tsv > "$TMP/revisions.tsv.bad"
mv -- "$TMP/revisions.tsv.bad" .project/plan/revisions.tsv
expect_fail 'validate rejects malformed plan revision timestamps' validate
mv -- "$TMP/revisions.tsv.backup" .project/plan/revisions.tsv

# A source reference inserted directly into the register must not bypass the
# repository-boundary check performed by task add/edit.
cp -- .project/tasks.tsv "$TMP/tasks.tsv.backup"
awk -F '\t' -v OFS='\t' '{if (NR>1 && $1=="TASK-03") $7="docs/outside-link.md"; print}' \
  .project/tasks.tsv > "$TMP/tasks.tsv.outside"
mv -- "$TMP/tasks.tsv.outside" .project/tasks.tsv
expect_fail 'validate rejects source symlinks escaping the repository' validate
mv -- "$TMP/tasks.tsv.backup" .project/tasks.tsv

# Simulate interruption after the task register was replaced but before its
# event was appended. The next command must roll the register back.
cp -- .project/tasks.tsv "$TMP/tasks.before-rollback"
mkdir .project/.transaction
cp -- .project/tasks.tsv .project/.transaction/tasks.tsv
cp -- .project/events.tsv .project/.transaction/events.tsv
printf '%s\tTASK-03\tEDITED\tinterrupted edit\n' '2099-01-01T00:00:00Z' > .project/.transaction/event.tsv
sed 's/Edited third task/Interrupted title/' .project/tasks.tsv > .project/tasks.tsv.tmp
mv -- .project/tasks.tsv.tmp .project/tasks.tsv
run status
cmp -s .project/tasks.tsv "$TMP/tasks.before-rollback" || { echo 'FAIL: interrupted transaction rolls back task register' >&2; exit 1; }
[[ ! -e .project/.transaction ]] || { echo 'FAIL: rollback clears transaction journal' >&2; exit 1; }
pass 'interrupted transaction rolls back incomplete task update'

# Simulate interruption after the event append. Recovery must preserve both
# the updated task register and its matching event.
mkdir .project/.transaction
cp -- .project/tasks.tsv .project/.transaction/tasks.tsv
cp -- .project/events.tsv .project/.transaction/events.tsv
printf '%s\tTASK-03\tEDITED\tcommitted before interruption\n' '2099-01-01T00:00:01Z' > .project/.transaction/event.tsv
sed 's/Edited third task/Committed title/' .project/tasks.tsv > .project/tasks.tsv.tmp
mv -- .project/tasks.tsv.tmp .project/tasks.tsv
cat .project/.transaction/event.tsv >> .project/events.tsv
run status
grep -Fq 'Committed title' .project/tasks.tsv || { echo 'FAIL: committed transaction preserves task update' >&2; exit 1; }
grep -Fq 'committed before interruption' .project/events.tsv || { echo 'FAIL: committed transaction preserves event' >&2; exit 1; }
[[ ! -e .project/.transaction ]] || { echo 'FAIL: commit recovery clears transaction journal' >&2; exit 1; }
pass 'completed transaction preserves task update and event'

# Simulate interruption during plan revision after the plan files were changed
# but before the revision event was appended. Recovery must restore the full
# plan directory, not only the task and event registers.
cp -a .project/plan "$TMP/plan.before-rollback"
mkdir .project/.transaction
cp -- .project/tasks.tsv .project/.transaction/tasks.tsv
cp -- .project/events.tsv .project/.transaction/events.tsv
cp -a .project/plan .project/.transaction/plan
: > .project/.transaction/plan-backup-ready
printf '%s\t%s\t%s\t%s\n' '2099-01-01T00:00:02Z' '-' PLAN_REVISION 'PLAN-9999: interrupted revision' > .project/.transaction/event.tsv
cp -- .project/plan/revisions/PLAN-0001.tsv .project/plan/revisions/PLAN-9999.tsv
printf 'PLAN-9999\tPLAN-0003\t%s\tInterrupted\tInterrupted plan revision\t%s\n' \
  '2099-01-01T00:00:02Z' "$(sha256sum .project/plan/revisions/PLAN-9999.tsv | awk '{print $1}')" >> .project/plan/revisions.tsv
printf 'PLAN-9999\n' > .project/plan/current
run status
diff -qr "$TMP/plan.before-rollback" .project/plan >/dev/null || { echo 'FAIL: interrupted plan revision restores all plan files' >&2; exit 1; }
[[ ! -e .project/.transaction ]] || { echo 'FAIL: plan rollback clears transaction journal' >&2; exit 1; }
pass 'interrupted plan revision restores the complete plan state'

# Simulate interruption after the revision event was appended. The new plan
# revision must remain active and its transaction journal must be cleared.
cp -a .project/plan .project/.transaction-plan-backup
mkdir .project/.transaction
cp -- .project/tasks.tsv .project/.transaction/tasks.tsv
cp -- .project/events.tsv .project/.transaction/events.tsv
cp -a .project/plan .project/.transaction/plan
: > .project/.transaction/plan-backup-ready
printf '%s\t%s\t%s\t%s\n' '2099-01-01T00:00:03Z' '-' PLAN_REVISION 'PLAN-0006: committed revision' > .project/.transaction/event.tsv
cp -- .project/plan/revisions/PLAN-0005.tsv .project/plan/revisions/PLAN-0006.tsv
printf 'PLAN-0006\tPLAN-0005\t%s\tCommitted\tCommitted plan revision\t%s\n' \
  '2099-01-01T00:00:03Z' "$(sha256sum .project/plan/revisions/PLAN-0006.tsv | awk '{print $1}')" >> .project/plan/revisions.tsv
printf 'PLAN-0006\n' > .project/plan/current
cat .project/.transaction/event.tsv >> .project/events.tsv
run status
[[ "$(cat .project/plan/current)" == PLAN-0006 ]] || { echo 'FAIL: committed plan revision remains active' >&2; exit 1; }
grep -Fq 'PLAN-0006: committed revision' .project/events.tsv || { echo 'FAIL: committed plan event is preserved' >&2; exit 1; }
[[ ! -e .project/.transaction ]] || { echo 'FAIL: plan commit recovery clears transaction journal' >&2; exit 1; }
pass 'completed plan revision preserves plan state and event'
rm -rf .project/.transaction-plan-backup

# An interrupted journal preparation leaves only a staging directory. Since
# no project mutation begins before publication, it is safe to discard it.
mkdir .project/.transaction.abandoned
printf 'incomplete backup\n' > .project/.transaction.abandoned/partial
run status
[[ ! -e .project/.transaction.abandoned ]] || { echo 'FAIL: abandoned transaction staging area is removed' >&2; exit 1; }
pass 'abandoned transaction staging area is cleaned up'

# Read-only commands must wait for the same lock as mutations. The lock file
# is persistent; only the kernel-managed advisory lock is released.
mkdir -p .project/.lock
exec {HELD_LOCK_FD}> .project/.lock/guard
flock -x "$HELD_LOCK_FD"
"$PROJECT" status > "$TMP/locked-status" {HELD_LOCK_FD}>&- &
waiter=$!
sleep 0.3
if ! kill -0 "$waiter" 2>/dev/null; then
  echo 'FAIL: read-only command did not wait for the project lock' >&2
  exit 1
fi
flock -u "$HELD_LOCK_FD"
exec {HELD_LOCK_FD}>&-
wait "$waiter"
grep -Fq 'Current revision:' "$TMP/locked-status" || { echo 'FAIL: waiting read-only command completes after lock release' >&2; exit 1; }
[[ -f .project/.lock/guard ]] || { echo 'FAIL: persistent lock file remains in place' >&2; exit 1; }
pass 'read-only commands share the project lock and wait for active writers'

# The advisory lock must be released by the kernel after its owner is killed.
flock -F -x .project/.lock/guard sleep 10 &
holder=$!
sleep 0.2
kill -KILL "$holder"
wait "$holder" 2>/dev/null || true
run status
pass 'kernel releases the project lock after its owner is killed'

mkdir -p .project/archive
printf 'id\tphase\ttitle\tobjective\tacceptance\tdepends_on\tsources\texecution\tverification\tfreshness\tresult\tevidence\treason\tresume_state\tcreated_at\tupdated_at\nARCH-001\tARCHIVE\tRetired task\tHistorical task\tHistorical criterion\t-\t-\tCANCELLED\tPENDING\tCURRENT\t-\t-\tSuperseded\t-\t2026-01-01T00:00:00Z\t2026-01-01T00:00:00Z\n' > .project/archive/retired-tasks.tsv
printf '2026-01-01T00:00:00Z\tARCH-001\tCREATED\tHistorical event\n' >> .project/events.tsv
run validate
pass 'validate accepts historical events for archived tasks'
printf '2026-01-01T00:00:01Z\tUNKNOWN-001\tCREATED\tInvalid event\n' >> .project/events.tsv
expect_fail 'validate rejects events for unknown active or archived tasks' validate
sed -i '$d' .project/events.tsv
run validate
pass 'validate complete project state'

printf '\nAll %d regression checks passed.\n' "$PASS"
