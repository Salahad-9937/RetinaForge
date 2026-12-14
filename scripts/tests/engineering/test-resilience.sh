#!/usr/bin/env bash
set -Eeuo pipefail
SRC=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd -P)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
ROOT="$TMP/repo"; cp -a "$SRC" "$ROOT"
git -C "$ROOT" init -q
git -C "$ROOT" config user.name "RetinaForge Resilience Test"
git -C "$ROOT" config user.email "resilience-test@localhost"
P="$ROOT/scripts/engineering/pems.sh"; J="$ROOT/scripts/engineering/project.sh"; R="$ROOT/scripts/engineering/recovery.sh"; PASS=0
pass(){ printf 'PASS: %s\n' "$1"; ((PASS+=1)); }
fail(){ printf 'FAIL: %s\n' "$1" >&2; exit 1; }
expect_fail(){ local label=$1; shift; if "$@" >"$TMP/out" 2>"$TMP/err"; then fail "$label"; fi; pass "$label"; }
"$J" validate >/dev/null; "$P" validate >/dev/null; pass 'baseline state validates before recovery tests'
# PEMS crash after data replacement but before event append must roll back.
cp "$ROOT/.project/registers/decision.tsv" "$TMP/decision.before"
cp "$ROOT/.project/pems-events.tsv" "$TMP/events.before"
mkdir "$ROOT/.project/.pems-transaction"
cp "$TMP/decision.before" "$ROOT/.project/.pems-transaction/register.tsv"
cp "$TMP/events.before" "$ROOT/.project/.pems-transaction/events.tsv"
printf 'decision.tsv\n' > "$ROOT/.project/.pems-transaction/register-name"
printf '2099-01-01T00:00:00Z\tdecision\tCRASH-01\tADD\tinterrupted\n' > "$ROOT/.project/.pems-transaction/event.tsv"
printf 'corrupt\n' >> "$ROOT/.project/registers/decision.tsv"
"$P" validate >/dev/null 2>&1 || fail 'PEMS interrupted transaction recovery'
cmp -s "$TMP/decision.before" "$ROOT/.project/registers/decision.tsv" || fail 'PEMS register was not rolled back'
cmp -s "$TMP/events.before" "$ROOT/.project/pems-events.tsv" || fail 'PEMS event log was not rolled back'
pass 'recover interrupted PEMS transaction atomically'
# Project transaction recovery restores task and event snapshots.
cp "$ROOT/.project/tasks.tsv" "$TMP/tasks.before"; cp "$ROOT/.project/events.tsv" "$TMP/project-events.before"
mkdir "$ROOT/.project/.transaction"
cp "$TMP/tasks.before" "$ROOT/.project/.transaction/tasks.tsv"; cp "$TMP/project-events.before" "$ROOT/.project/.transaction/events.tsv"
printf '2099-01-01T00:00:00Z\tCRASH-01\tEDIT\tinterrupted\n' > "$ROOT/.project/.transaction/event.tsv"
printf 'corrupt\n' >> "$ROOT/.project/tasks.tsv"
"$J" validate >/dev/null 2>&1 || fail 'project interrupted transaction recovery'
cmp -s "$TMP/tasks.before" "$ROOT/.project/tasks.tsv" || fail 'project tasks were not rolled back'
cmp -s "$TMP/project-events.before" "$ROOT/.project/events.tsv" || fail 'project event log was not rolled back'
pass 'recover interrupted project transaction atomically'
# Explicit migration from implicit legacy schema 0 to schema 1.
rm -f "$ROOT/.project/schema-version"
"$R" migrate --dry-run | grep -q 'schema 0 -> 1' || fail 'migration dry-run'
[[ ! -e "$ROOT/.project/schema-version" ]] || fail 'dry-run modified state'
"$R" migrate >/dev/null || fail 'schema migration'
[[ "$(cat "$ROOT/.project/schema-version")" == 1 ]] || fail 'schema marker not written'
pass 'migrate legacy implicit schema 0 to schema 1'
expect_fail 'reject unsupported future schema' bash -c 'printf 99 > "$1"; "$2" migrate' _ "$ROOT/.project/schema-version" "$R"
printf '1\n' > "$ROOT/.project/schema-version"
# Backup is non-overwriting and restore returns the validated prior state.
ARCHIVE="$TMP/state.tar.gz"
"$R" backup "$ARCHIVE" >/dev/null || fail 'backup creation'
PROJECT_LOCK_INODE=$(stat -c %i "$ROOT/.project/.lock/guard")
PEMS_LOCK_INODE=$(stat -c %i "$ROOT/.project/.pems.lock")
EVIDENCE_LOCK_INODE=$(stat -c %i "$ROOT/.project/.evidence.lock")
cp "$ROOT/.project/tasks.tsv" "$TMP/tasks.backup"
printf 'tampered\n' >> "$ROOT/.project/tasks.tsv"
"$R" restore "$ARCHIVE" >/dev/null || fail 'restore operation'
cmp -s "$TMP/tasks.backup" "$ROOT/.project/tasks.tsv" || fail 'restored state differs from backup'
pass 'backup and restore validated state'
[[ "$(stat -c %i "$ROOT/.project/.lock/guard")" == "$PROJECT_LOCK_INODE" ]] || fail 'project lock inode changed during restore'
[[ "$(stat -c %i "$ROOT/.project/.pems.lock")" == "$PEMS_LOCK_INODE" ]] || fail 'PEMS lock inode changed during restore'
[[ "$(stat -c %i "$ROOT/.project/.evidence.lock")" == "$EVIDENCE_LOCK_INODE" ]] || fail 'evidence lock inode changed during restore'
pass 'restore preserves all active lock inodes'
expect_fail 'refuse to overwrite an existing backup' "$R" backup "$ARCHIVE"
# Reject malformed archives and semantically invalid state without touching active state.
printf 'not a tar archive\n' > "$TMP/bad.tar.gz"
cp "$ROOT/.project/tasks.tsv" "$TMP/tasks.prebad"
expect_fail 'reject invalid backup archive' "$R" restore "$TMP/bad.tar.gz"
cmp -s "$TMP/tasks.prebad" "$ROOT/.project/tasks.tsv" || fail 'invalid restore modified state'
mkdir -p "$TMP/malformed/.project"
cp -a "$ROOT/.project/." "$TMP/malformed/.project/"
printf 'malformed\n' >> "$TMP/malformed/.project/tasks.tsv"
tar -czf "$TMP/malformed-state.tar.gz" -C "$TMP/malformed" .project
expect_fail 'reject structurally complete but invalid state before replacement' "$R" restore "$TMP/malformed-state.tar.gz"
cmp -s "$TMP/tasks.prebad" "$ROOT/.project/tasks.tsv" || fail 'invalid state archive replaced active state'
pass 'failed restore leaves active state unchanged'
mkdir -p "$TMP/linked/.project"
cp -a "$ROOT/.project/." "$TMP/linked/.project/"
ln -s /etc/passwd "$TMP/linked/.project/escape-link"
tar -czf "$TMP/linked-state.tar.gz" -C "$TMP/linked" .project
expect_fail 'reject archive containing symbolic links' "$R" restore "$TMP/linked-state.tar.gz"
# Lock contention must fail closed rather than perform a concurrent write.
exec {fd}>"$ROOT/.project/.pems.lock"; flock -n "$fd"
expect_fail 'reject concurrent PEMS writer while lock is held' "$P" record add decision LOCK-01 --title Lock --description Lock --status PROPOSED
flock -u "$fd"; exec {fd}>&-
pass 'enforce exclusive PEMS writer lock'
"$J" validate >/dev/null; "$P" validate >/dev/null
printf 'Resilience regression tests: %d passed\n' "$PASS"
