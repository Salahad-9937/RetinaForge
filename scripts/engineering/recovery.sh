#!/usr/bin/env bash
# Local PEMS state backup, restore, and explicit schema migration.
set -Eeuo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
STATE="$ROOT/.project"
VERSION_FILE="$STATE/schema-version"
CURRENT_SCHEMA=1
fail(){ printf 'ERROR: %s\n' "$*" >&2; exit 2; }
usage(){ cat <<'USAGE'
Usage:
  scripts/engineering/recovery.sh backup ARCHIVE.tar.gz
  scripts/engineering/recovery.sh restore ARCHIVE.tar.gz
  scripts/engineering/recovery.sh migrate [--dry-run]
  scripts/engineering/recovery.sh status
USAGE
}
lock(){
 mkdir -p "$STATE/.lock"
 exec {project_fd}>"$STATE/.lock/guard"; flock -w 5 "$project_fd" || fail 'Project state is locked'
 exec {pems_fd}>"$STATE/.pems.lock"; flock -w 5 "$pems_fd" || fail 'PEMS state is locked'
 exec {evidence_fd}>"$STATE/.evidence.lock"; flock -w 5 "$evidence_fd" || fail 'Evidence state is locked'
}
unlock(){ flock -u "$evidence_fd"; flock -u "$pems_fd"; flock -u "$project_fd"; }
verify_state(){
 [[ -f "$STATE/tasks.tsv" && -f "$STATE/pems-events.tsv" && -d "$STATE/registers" ]] || fail 'Project/PEMS state is incomplete'
 "$ROOT/scripts/engineering/project.sh" validate >/dev/null
 "$ROOT/scripts/engineering/pems.sh" validate >/dev/null
}
validate_staged_state(){
 local staged=$1 check_root
 [[ -f "$staged/tasks.tsv" && -f "$staged/pems-events.tsv" && -d "$staged/registers" ]] || fail 'Backup does not contain a complete .project state'
 check_root=$(mktemp -d "${TMPDIR:-/tmp}/pems-restore-check.XXXXXX")
 if ! cp -a "$ROOT/." "$check_root/"; then
   rm -rf -- "$check_root"; fail 'Could not prepare isolated restore validation'
 fi
 rm -rf -- "$check_root/.project"
 if ! cp -a "$staged" "$check_root/.project"; then
   rm -rf -- "$check_root"; fail 'Could not prepare isolated restore validation'
 fi
 if ! "$check_root/scripts/engineering/project.sh" validate >/dev/null || ! "$check_root/scripts/engineering/pems.sh" validate >/dev/null; then
   rm -rf -- "$check_root"; fail 'Backup state failed project/PEMS validation; active state was not changed'
 fi
 rm -rf -- "$check_root"
}
backup(){
 local archive=$1 tmp
 [[ "$archive" == /* ]] || archive="$ROOT/$archive"
 [[ ! -e "$archive" ]] || fail "Refusing to overwrite existing backup: $archive"
 mkdir -p "$(dirname -- "$archive")"
 verify_state; lock
 tmp=$(mktemp "${archive}.XXXXXX")
 if tar -czf "$tmp" -C "$ROOT" .project; then mv -- "$tmp" "$archive"; else rm -f -- "$tmp"; fail 'Backup creation failed'; fi
 unlock
 sha256sum "$archive"
}
restore(){
 local archive=$1 tmp old
 [[ "$archive" == /* ]] || archive="$ROOT/$archive"
 [[ -f "$archive" ]] || fail "Backup not found: $archive"
 # Validate archive member names and reject links/special files before extraction.
 if ! tar -tzf "$archive" | awk '
   BEGIN { bad=0 }
   /^\// { bad=1 }
   /(^|\/)\.\.($|\/)/ { bad=1 }
   !/^\.project(\/|$)/ { bad=1 }
   END { exit bad }
 '; then fail 'Backup contains unsafe or unexpected paths'; fi
 if ! tar -tvzf "$archive" | awk 'substr($0,1,1) ~ /[lhbcps]/ {bad=1} END {exit bad}'; then
   fail 'Backup contains links or special files'
 fi
 tmp=$(mktemp -d "$ROOT/.pems-restore.XXXXXX")
 tar -xzf "$archive" --no-same-owner --no-same-permissions -C "$tmp" || { rm -rf -- "$tmp"; fail 'Backup extraction failed'; }
 validate_staged_state "$tmp/.project" || { rm -rf -- "$tmp"; exit 2; }
 lock
 # Keep lock inodes stable across the directory swap so other processes cannot
 # bypass an active lock by opening a replacement file at the same pathname.
 mkdir -p "$tmp/.project/.lock"
 for lock_path in ".lock/guard" ".pems.lock" ".evidence.lock"; do
   mkdir -p "$tmp/.project/$(dirname -- "$lock_path")"
   rm -f -- "$tmp/.project/$lock_path"
   ln -- "$STATE/$lock_path" "$tmp/.project/$lock_path" || { unlock; rm -rf -- "$tmp"; fail 'Could not preserve state lock inode'; }
 done
 old="$ROOT/.project.restore-previous"
 [[ ! -e "$old" ]] || { unlock; rm -rf -- "$tmp"; fail "Previous restore staging exists: $old"; }
 if ! mv -- "$STATE" "$old"; then unlock; rm -rf -- "$tmp"; fail 'Could not stage current state'; fi
 if mv -- "$tmp/.project" "$STATE"; then
   rm -rf -- "$old" "$tmp"
 else
   mv -- "$old" "$STATE"; unlock; rm -rf -- "$tmp"; fail 'Restore failed; previous state was reinstated'
 fi
 unlock
 printf 'Restored and validated project state from %s\n' "$archive"
}
migrate(){
 local dry=${1:-} version
 verify_state; lock
 version=0; [[ -f "$VERSION_FILE" ]] && version=$(cat "$VERSION_FILE")
 [[ "$version" =~ ^[0-9]+$ ]] || fail 'Invalid schema-version marker'
 (( version <= CURRENT_SCHEMA )) || fail "State schema $version is newer than supported schema $CURRENT_SCHEMA"
 if (( version == CURRENT_SCHEMA )); then printf 'Schema already current: %s\n' "$CURRENT_SCHEMA"; unlock; return; fi
 if [[ "$dry" == --dry-run ]]; then printf 'Migration available: implicit schema 0 -> %s (adds schema-version marker only)\n' "$CURRENT_SCHEMA"; unlock; return; fi
 [[ -z "$dry" ]] || fail 'Unknown migrate option'
 local tmp="$STATE/.schema-version.tmp.$$"
 printf '%s\n' "$CURRENT_SCHEMA" > "$tmp"
 mv -- "$tmp" "$VERSION_FILE"
 unlock
 printf 'Migrated state schema 0 -> %s\n' "$CURRENT_SCHEMA"
}
main(){ (($#>=1)) || { usage; exit 2; }; local cmd=$1; shift; case "$cmd" in
 backup) (($#==1)) || fail 'backup requires one archive path'; backup "$1";;
 restore) (($#==1)) || fail 'restore requires one archive path'; restore "$1";;
 migrate) (($#<=1)) || fail 'migrate accepts only --dry-run'; migrate "${1:-}";;
 status) (($#==0)) || fail 'status takes no arguments'; v=0; [[ ! -f "$VERSION_FILE" ]] || v=$(cat "$VERSION_FILE"); printf 'schema=%s supported=%s\n' "$v" "$CURRENT_SCHEMA";;
 *) usage; fail "Unknown command: $cmd";; esac; }
main "$@"
