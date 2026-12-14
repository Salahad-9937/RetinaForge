#!/usr/bin/env bash
# Lightweight project task manager. Bash + standard POSIX/GNU utilities only.
set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(cd -- "$SCRIPT_DIR/../.." && pwd -P)
STATE="$ROOT/.project"
TASKS="$STATE/tasks.tsv"
EVENTS="$STATE/events.tsv"
LOCK_DIR="$STATE/.lock"
LOCK="$LOCK_DIR/guard"
LOCK_FD=
TXN="$STATE/.transaction"
PLAN="$STATE/plan"
PLAN_REVISIONS="$PLAN/revisions.tsv"
PLAN_CURRENT="$PLAN/current"

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 2; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"; }
for cmd in awk grep date head sleep sha256sum git realpath flock; do need_cmd "$cmd"; done

usage() {
  cat <<'USAGE'
Project task manager

Usage:
  scripts/engineering/project.sh help
  scripts/engineering/project.sh init
  scripts/engineering/project.sh status
  scripts/engineering/project.sh plan status
  scripts/engineering/project.sh plan diff
  scripts/engineering/project.sh plan history
  scripts/engineering/project.sh plan revise --reason TEXT --change TEXT
  scripts/engineering/project.sh task list [--phase ID] [--execution STATE]
      [--verification STATE] [--freshness STATE] [--readiness STATE] [--query TEXT]
  scripts/engineering/project.sh task show ID
  scripts/engineering/project.sh task history ID
  scripts/engineering/project.sh task context ID
  scripts/engineering/project.sh task add ID --title TEXT --objective TEXT --acceptance TEXT
      [--phase ID] [--depends-on ID,ID] [--sources PATH#ANCHOR,PATH]
  scripts/engineering/project.sh task edit ID [--title TEXT] [--objective TEXT]
      [--acceptance TEXT] [--phase ID] [--depends-on ID,ID] [--sources PATH#ANCHOR,PATH]
  scripts/engineering/project.sh task start ID
  scripts/engineering/project.sh task deliver ID --result TEXT
  scripts/engineering/project.sh task verify ID --evidence TEXT
  scripts/engineering/project.sh task reject ID --reason TEXT
  scripts/engineering/project.sh task rework ID
  scripts/engineering/project.sh task block ID --reason TEXT
  scripts/engineering/project.sh task unblock ID
  scripts/engineering/project.sh task defer ID --reason TEXT
  scripts/engineering/project.sh task resume ID
  scripts/engineering/project.sh task cancel ID --reason TEXT
  scripts/engineering/project.sh task freshness ID current|review-required|invalidated --reason TEXT
  scripts/engineering/project.sh validate
  scripts/tests/engineering/test-project.sh

Task execution states: PLANNED, IN_PROGRESS, DELIVERED, BLOCKED, DEFERRED, CANCELLED.
Acceptance states: PENDING, PASSED, FAILED.
Freshness states: CURRENT, REVIEW_REQUIRED, INVALIDATED.
A PLANNED task is READY when every dependency is DELIVERED, PASSED, and CURRENT.
Readiness also requires the working plan to match its recorded revision.
task list reports READY, WAITING_FOR_DEPENDENCIES, WAITING_FOR_PLAN_REVISION,
or NOT_APPLICABLE for tasks that are not PLANNED.
USAGE
}

now() { date -u '+%Y-%m-%dT%H:%M:%SZ'; }
valid_value() {
  local label=$1 value=$2
  [[ -n "$value" ]] || fail "$label must not be empty"
  [[ "$value" != *$'\t'* && "$value" != *$'\n'* && "$value" != *$'\r'* ]] || fail "$label must not contain tabs or newlines"
}
validate_phase() {
  local phase=${1:--}
  [[ "$phase" == '-' || "$phase" =~ ^[A-Z0-9][A-Z0-9._-]{0,31}$ ]] || fail "Invalid phase ID: $phase"
}
resolve_source_file() {
  local owner=$1 ref=$2 path=${2%%#*} resolved
  [[ "$path" != /* && "/$path/" != *"/../"* && "$path" != .. ]] || fail "$owner: source path must stay inside the repository: $ref"
  [[ -f "$ROOT/$path" ]] || fail "$owner: source file does not exist: $ref"
  resolved=$(realpath -e -- "$ROOT/$path") || fail "$owner: cannot resolve source file: $ref"
  case "$resolved" in
    "$ROOT"/*) ;;
    *) fail "$owner: source path resolves outside the repository: $ref" ;;
  esac
  printf '%s\n' "$resolved"
}
check_state() {
  [[ -f "$TASKS" && -f "$EVENTS" ]] || fail "Project state is not initialized; run: scripts/engineering/project.sh init"
  [[ "$(head -n 1 "$TASKS")" == $'id\tphase\ttitle\tobjective\tacceptance\tdepends_on\tsources\texecution\tverification\tfreshness\tresult\tevidence\treason\tresume_state\tcreated_at\tupdated_at' ]] || fail "Invalid tasks.tsv header"
}
log_event() {
  local id=$1 action=$2 detail=${3:--} ts
  ts=$(now)
  printf '%s\t%s\t%s\t%s\n' "$ts" "$id" "$action" "${detail//$'\t'/ }" >> "$EVENTS"
}
begin_transaction() {
  local id=$1 action=$2 detail=$3 ts tmp
  [[ ! -e "$TXN" ]] || fail "An unfinished transaction already exists: $TXN"
  tmp=$(mktemp -d "$STATE/.transaction.XXXXXX")
  cp -- "$TASKS" "$tmp/tasks.tsv"
  cp -- "$EVENTS" "$tmp/events.tsv"
  ts=$(now)
  printf '%s\t%s\t%s\t%s\n' "$ts" "$id" "$action" "${detail//$'\t'/ }" > "$tmp/event.tsv"
  mv -- "$tmp" "$TXN"
}
begin_plan_transaction() {
  local detail=$1
  begin_transaction '-' PLAN_REVISION "$detail"
  cp -a -- "$PLAN" "$TXN/plan"
  : > "$TXN/plan-backup-ready"
}
commit_transaction() {
  [[ -f "$TXN/event.tsv" ]] || fail "Transaction record is missing"
  cat -- "$TXN/event.tsv" >> "$EVENTS"
  rm -rf -- "$TXN"
}
recover_transaction() {
  local schema_version=0
  if [[ -f "$STATE/schema-version" ]]; then schema_version=$(cat "$STATE/schema-version"); fi
  [[ "$schema_version" =~ ^[0-9]+$ ]] || fail "Invalid project schema version: $schema_version"
  (( schema_version <= 1 )) || fail "Project schema $schema_version is newer than this tool supports (1)"
  [[ -d "$TXN" ]] || return 0
  [[ -f "$TXN/tasks.tsv" && -f "$TXN/events.tsv" && -f "$TXN/event.tsv" ]] || fail "Incomplete transaction backup; manual recovery required: $TXN"
  cat -- "$TXN/events.tsv" "$TXN/event.tsv" > "$TXN/events.expected"
  if ! cmp -s -- "$TXN/events.expected" "$EVENTS"; then
    cp -- "$TXN/tasks.tsv" "$TASKS"
    cp -- "$TXN/events.tsv" "$EVENTS"
    if [[ -f "$TXN/plan-backup-ready" ]]; then
      [[ -d "$TXN/plan" ]] || fail "Plan transaction backup is incomplete; manual recovery required: $TXN"
      rm -rf -- "$PLAN"
      cp -a -- "$TXN/plan" "$PLAN"
    fi
    printf 'Recovered interrupted project transaction by restoring the previous state.\n' >&2
  else
    printf 'Recovered completed project transaction by clearing its journal.\n' >&2
  fi
  rm -rf -- "$TXN"
}
acquire_lock() {
  mkdir -p "$LOCK_DIR"
  exec {LOCK_FD}> "$LOCK"
  flock -w 5 "$LOCK_FD" || fail "Could not acquire project lock within 5 seconds: $LOCK"
  # The kernel releases this advisory lock when the process exits or is killed.
  # Keep the lock file in place: unlinking a locked inode can let another
  # process lock a newly-created inode at the same path concurrently.
  trap 'flock -u "$LOCK_FD" 2>/dev/null || true; exec {LOCK_FD}>&-' EXIT
  # A process killed while preparing a transaction can leave its staging
  # directory behind. Staging is completed before the journal is published,
  # so these directories never represent an applied transaction.
  for stale in "$STATE"/.transaction.*; do
    [[ -d "$stale" ]] && rm -rf -- "$stale"
  done
  recover_transaction
}
find_task() {
  local id=$1
  awk -F '\t' -v id="$id" 'NR>1 && $1==id {found=1} END{exit !found}' "$TASKS" || fail "Unknown task: $id"
}
archived_task_exists() {
  local id=$1 archive="$STATE/archive/retired-tasks.tsv"
  [[ -f "$archive" ]] || return 1
  awk -F '\t' -v id="$id" 'NR>1 && $1==id {found=1} END {exit !found}' "$archive"
}

field() {
  local id=$1 col=$2
  awk -F '\t' -v id="$id" -v col="$col" 'NR>1 && $1==id {print $col; exit}' "$TASKS"
}
dependency_satisfied() {
  local id=$1
  [[ "$(field "$id" 8)" == DELIVERED && "$(field "$id" 9)" == PASSED && "$(field "$id" 10)" == CURRENT ]]
}
task_readiness() {
  local id=$1 execution deps dep
  execution=$(field "$id" 8)
  [[ "$execution" == PLANNED ]] || { printf 'NOT_APPLICABLE\n'; return; }
  plan_is_dirty "$(plan_current_id)" && { printf 'WAITING_FOR_PLAN_REVISION\n'; return; }
  deps=$(field "$id" 6)
  if [[ -n "$deps" && "$deps" != '-' ]]; then
    IFS=',' read -r -a dep_list <<< "$deps"
    for dep in "${dep_list[@]}"; do
      dependency_satisfied "$dep" || { printf 'WAITING_FOR_DEPENDENCIES\n'; return; }
    done
  fi
  printf 'READY\n'
}
update_task() {
  local id=$1 action=$2 detail=$3; shift 3
  local tmp="$TASKS.tmp.$$" ts
  ts=$(now)
  # Remaining arguments are column=value pairs; values are tab/newline-free.
  local -A values=()
  local pair key value
  for pair in "$@"; do
    [[ "$pair" == *=* ]] || fail "Internal update error: $pair"
    key=${pair%%=*}; value=${pair#*=}
    values[$key]=$value
  done
  begin_transaction "$id" "$action" "$detail"
  awk -F '\t' -v OFS='\t' -v id="$id" -v ts="$ts" \
    -v execution="${values[execution]-}" \
    -v verification="${values[verification]-}" \
    -v freshness="${values[freshness]-}" \
    -v result="${values[result]-}" \
    -v evidence="${values[evidence]-}" \
    -v reason="${values[reason]-}" \
    -v resume_state="${values[resume_state]-}" '
    NR==1 {print; next}
    $1==id {
      if (execution!="") $8=execution
      if (verification!="") $9=verification
      if (freshness!="") $10=freshness
      if (result!="") $11=result
      if (evidence!="") $12=evidence
      if (reason!="") $13=reason
      if (resume_state!="") $14=resume_state
      $16=ts; found=1
    }
    {print}
    END {if(!found) exit 3}
  ' "$TASKS" > "$tmp" || { rm -f "$tmp"; fail "Failed to update task $id"; }
  mv -- "$tmp" "$TASKS"
  commit_transaction
}
require_reason() { valid_value "Reason" "$1"; }

plan_snapshot() {
  awk -F '\t' -v OFS='\t' '{print $1,$2,$3,$4,$5,$6,$7}' "$TASKS"
}

plan_current_id() {
  [[ -f "$PLAN_CURRENT" ]] || fail "Plan history is not initialized; run: scripts/engineering/project.sh init"
  cat "$PLAN_CURRENT"
}

plan_snapshot_path() {
  printf '%s/revisions/%s.tsv' "$PLAN" "$1"
}

plan_is_dirty() {
  local current=$1 snapshot
  snapshot=$(plan_snapshot_path "$current")
  [[ -f "$snapshot" ]] || fail "Missing plan snapshot: $snapshot"
  local actual expected
  actual=$(plan_snapshot | sha256sum | awk '{print $1}')
  expected=$(sha256sum -- "$snapshot" | awk '{print $1}')
  [[ "$actual" != "$expected" ]]
}

ensure_plan_initialized() {
  mkdir -p "$PLAN/revisions"
  if [[ ! -f "$PLAN_REVISIONS" ]]; then
    printf 'revision\tparent\ttimestamp\treason\tchange\tsnapshot_sha256\n' > "$PLAN_REVISIONS"
  fi
  if [[ ! -f "$PLAN_CURRENT" ]]; then
    local id=PLAN-0001 snapshot hash ts
    snapshot=$(plan_snapshot_path "$id")
    plan_snapshot > "$snapshot"
    hash=$(sha256sum -- "$snapshot" | awk '{print $1}')
    ts=$(now)
    printf '%s\t-\t%s\t%s\t%s\t%s\n' "$id" "$ts" 'Initial baseline' 'Initial task register' "$hash" >> "$PLAN_REVISIONS"
    printf '%s\n' "$id" > "$PLAN_CURRENT"
  fi
}

cmd_plan_status() {
  local current snapshot hash
  current=$(plan_current_id)
  snapshot=$(plan_snapshot_path "$current")
  [[ -f "$snapshot" ]] || fail "Missing current plan snapshot: $snapshot"
  hash=$(plan_snapshot | sha256sum | awk '{print $1}')
  printf 'Current revision: %s\n' "$current"
  printf 'Snapshot: %s\n' "${snapshot#$ROOT/}"
  if plan_is_dirty "$current"; then
    printf 'Plan changes: PENDING REVISION\n'
    printf 'Run: scripts/engineering/project.sh plan diff\n'
  else
    printf 'Plan changes: none\n'
  fi
  printf 'Current plan hash: %s\n' "$hash"
}

cmd_plan_diff() {
  local current snapshot
  current=$(plan_current_id)
  snapshot=$(plan_snapshot_path "$current")
  [[ -f "$snapshot" ]] || fail "Missing current plan snapshot: $snapshot"
  if ! plan_is_dirty "$current"; then printf 'No unrecorded plan changes.\n'; return; fi
  plan_snapshot | diff -u --label "$current (recorded)" --label 'working plan' "$snapshot" - || [[ $? == 1 ]]
}

cmd_plan_history() {
  [[ -f "$PLAN_REVISIONS" ]] || fail "Plan history is not initialized; run: scripts/engineering/project.sh init"
  printf '%-14s %-14s %-22s %-24s %s\n' REVISION PARENT TIMESTAMP REASON CHANGE
  while IFS=$'\t' read -r revision parent timestamp reason change hash; do
    [[ "$revision" == revision ]] && continue
    printf '%-14s %-14s %-22s %-24s %s\n' "$revision" "$parent" "$timestamp" "$reason" "$change"
  done < "$PLAN_REVISIONS"
}

cmd_plan_revise() {
  parse_options "$@"
  require_reason "$OPT_TEXT"
  valid_value 'Plan change description' "$OPT_CHANGE"
  local parent number id snapshot hash ts
  parent=$(plan_current_id)
  number=${parent#PLAN-}
  [[ "$number" =~ ^[0-9]+$ ]] || fail "Invalid current plan revision: $parent"
  printf -v id 'PLAN-%04d' "$((10#$number + 1))"
  snapshot=$(plan_snapshot_path "$id")
  [[ ! -e "$snapshot" ]] || fail "Plan revision already exists: $id"
  begin_plan_transaction "$id: $OPT_CHANGE"
  plan_snapshot > "$snapshot"
  hash=$(sha256sum -- "$snapshot" | awk '{print $1}')
  ts=$(now)
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$parent" "$ts" "$OPT_TEXT" "$OPT_CHANGE" "$hash" >> "$PLAN_REVISIONS"
  printf '%s\n' "$id" > "$PLAN_CURRENT.tmp.$$"
  mv -- "$PLAN_CURRENT.tmp.$$" "$PLAN_CURRENT"
  commit_transaction
  printf 'Created plan revision %s (parent %s)\n' "$id" "$parent"
}

cmd_init() {
  mkdir -p "$STATE"
  acquire_lock
  if [[ ! -e "$TASKS" ]]; then
    printf 'id\tphase\ttitle\tobjective\tacceptance\tdepends_on\tsources\texecution\tverification\tfreshness\tresult\tevidence\treason\tresume_state\tcreated_at\tupdated_at\n' > "$TASKS"
    printf 'timestamp\ttask_id\taction\tdetail\n' > "$EVENTS"
  fi
  check_state
  ensure_plan_initialized
  cat > "$STATE/README.md" <<'DOC'
# Project state

This directory is the working state for `scripts/engineering/project.sh`.

- `goals.md` records project goals when present.
- `tasks.tsv` is the authoritative task register.
- `events.tsv` is the append-only task transition log.
- `plan/current` identifies the active plan revision.
- `plan/revisions.tsv` records immutable plan revision metadata.
- `plan/revisions/` stores snapshots of planning fields for each revision.
- `registers/*.tsv` stores PEMS engineering registers.
- `pems-events.tsv` is the append-only PEMS record-change log.
- `PEMS.md` describes the engineering register model.

Task execution, result verification, and result freshness are stored separately.
Execution-state changes do not create plan revisions; changes to task identity,
scope, acceptance criteria, dependencies, or source references do.
The project manager does not replace Git, project-specific validation, or the project documents.
DOC
  printf 'Project state initialized in %s\n' "${STATE#$ROOT/}"
  "$SCRIPT_DIR/pems.sh" init
}

cmd_status() {
  check_state
  cmd_plan_status
  printf '\n'
  awk -F '\t' '
    NR==1 {next}
    {total++; exec[$8]++; verify[$9]++; fresh[$10]++}
    END {
      printf "Tasks: %d\n", total
      printf "Execution:\n"
      for (s in exec) printf "  %-14s %d\n", s, exec[s]
      printf "Verification:\n"
      for (s in verify) printf "  %-14s %d\n", s, verify[s]
      printf "Freshness:\n"
      for (s in fresh) printf "  %-14s %d\n", s, fresh[s]
    }
  ' "$TASKS"
  if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    printf '\nGit:\n'
    printf '  branch: %s\n' "$(git -C "$ROOT" branch --show-current)"
    printf '  commit: %s\n' "$(git -C "$ROOT" rev-parse --short HEAD)"
    if [[ -n "$(git -C "$ROOT" status --porcelain)" ]]; then printf '  working tree: modified\n'; else printf '  working tree: clean\n'; fi
  fi
}

cmd_validate() {
  check_state
  [[ "$(head -n 1 "$EVENTS")" == $'timestamp\ttask_id\taction\tdetail' ]] || fail "Invalid events.tsv header"
  awk -F '\t' '
    NR>1 {
      if (NF!=4) {printf "events.tsv:%d: expected 4 fields, got %d\n",NR,NF;bad=1}
      if ($1 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/) {printf "events.tsv:%d: invalid UTC timestamp: %s\n",NR,$1;bad=1}
      if ($2=="") {printf "events.tsv:%d: empty task ID\n",NR;bad=1}
      if ($3 !~ /^[A-Z][A-Z0-9_]*$/) {printf "events.tsv:%d: invalid action: %s\n",NR,$3;bad=1}
    }
    END{exit bad}
  ' "$EVENTS" || fail "Event log validation failed"
  awk -F '\t' '
    NR==1 {next}
    NF!=16 {printf "tasks.tsv:%d: expected 16 fields, got %d\n", NR,NF; bad=1}
    $1=="" || seen[$1]++ {printf "tasks.tsv:%d: empty or duplicate task ID: %s\n",NR,$1;bad=1}
    $1 !~ /^[A-Z][A-Z0-9-]{1,31}$/ {printf "tasks.tsv:%d: invalid task ID: %s\n",NR,$1;bad=1}
    $2!="-" && $2 !~ /^[A-Z0-9][A-Z0-9._-]{0,31}$/ {printf "tasks.tsv:%d: invalid phase ID: %s\n",NR,$2;bad=1}
    $8 !~ /^(PLANNED|IN_PROGRESS|DELIVERED|BLOCKED|DEFERRED|CANCELLED)$/ {printf "tasks.tsv:%d: invalid execution state: %s\n",NR,$8;bad=1}
    $9 !~ /^(PENDING|PASSED|FAILED)$/ {printf "tasks.tsv:%d: invalid verification state: %s\n",NR,$9;bad=1}
    $10 !~ /^(CURRENT|REVIEW_REQUIRED|INVALIDATED)$/ {printf "tasks.tsv:%d: invalid freshness state: %s\n",NR,$10;bad=1}
    $15 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/ {printf "tasks.tsv:%d: invalid created_at timestamp: %s\n",NR,$15;bad=1}
    $16 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/ {printf "tasks.tsv:%d: invalid updated_at timestamp: %s\n",NR,$16;bad=1}
    $3=="" || $4=="" || $5=="" {printf "tasks.tsv:%d: missing title/objective/acceptance\n",NR;bad=1}
    $8=="BLOCKED" && ($13=="" || $13=="-") {printf "tasks.tsv:%d: BLOCKED without reason\n",NR;bad=1}
    $8=="BLOCKED" && $14!~/^(PLANNED|IN_PROGRESS)$/ {printf "tasks.tsv:%d: BLOCKED without a valid resume state\n",NR;bad=1}
    $8=="DELIVERED" && $11=="-" {printf "tasks.tsv:%d: DELIVERED without result\n",NR;bad=1}
    $9=="PASSED" && $12=="-" {printf "tasks.tsv:%d: PASSED without evidence\n",NR;bad=1}
    END {if(bad) exit 1}
  ' "$TASKS" || fail "Task register validation failed"
  while IFS=$'\t' read -r id phase title objective acceptance deps sources execution verification freshness result evidence reason resume_state created updated; do
    [[ "$id" == id ]] && continue
    validate_task_dependencies "$id" "$deps"
    if [[ "$sources" != '-' && -n "$sources" ]]; then
      local src resolved
      IFS=',' read -r -a source_list <<< "$sources"
      for src in "${source_list[@]}"; do
        resolved=$(resolve_source_file "$id" "$src")
        if [[ "$src" == *#* ]]; then grep -Fq "{#${src#*#}}" "$resolved" || fail "$id: missing source anchor $src"; fi
      done
    fi
  done < "$TASKS"
  while IFS=$'\t' read -r timestamp event_task action detail; do
    [[ "$timestamp" == timestamp ]] && continue
    if [[ "$event_task" != '-' ]]; then
      if ! awk -F '\t' -v id="$event_task" 'NR>1 && $1==id {found=1} END {exit !found}' "$TASKS"; then
        archived_task_exists "$event_task" || fail "Event references unknown task: $event_task"
      fi
    fi
    [[ -n "$action" ]] || fail "Event for $event_task has no action"
  done < "$EVENTS"
  [[ -f "$PLAN_REVISIONS" && -f "$PLAN_CURRENT" ]] || fail "Plan history is not initialized"
  [[ "$(head -n 1 "$PLAN_REVISIONS")" == $'revision\tparent\ttimestamp\treason\tchange\tsnapshot_sha256' ]] || fail "Invalid plan revision register header"
  awk -F '\t' '
    NR>1 && NF!=6 {printf "revisions.tsv:%d: expected 6 fields, got %d\n",NR,NF;bad=1}
    NR>1 && ($1 !~ /^PLAN-[0-9]{4,}$/ || seen[$1]++) {printf "revisions.tsv:%d: invalid or duplicate revision ID: %s\n",NR,$1;bad=1}
    NR>1 && $3 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/ {printf "revisions.tsv:%d: invalid timestamp: %s\n",NR,$3;bad=1}
    NR>1 && $6 !~ /^[0-9a-f]{64}$/ {printf "revisions.tsv:%d: invalid snapshot checksum\n",NR;bad=1}
    END{exit bad}
  ' "$PLAN_REVISIONS" || fail "Plan revision register is malformed"
  local current snapshot expected actual revision parent timestamp reason change hash previous='-' last=''
  while IFS=$'\t' read -r revision parent timestamp reason change hash; do
    [[ "$revision" == revision ]] && continue
    [[ "$parent" == "$previous" ]] || fail "Broken plan revision chain at $revision: expected parent $previous, got $parent"
    snapshot=$(plan_snapshot_path "$revision")
    [[ -f "$snapshot" ]] || fail "Missing plan snapshot: $snapshot"
    actual=$(sha256sum -- "$snapshot" | awk '{print $1}')
    [[ "$hash" == "$actual" ]] || fail "Plan snapshot checksum mismatch: $revision"
    previous=$revision
    last=$revision
  done < "$PLAN_REVISIONS"
  current=$(plan_current_id)
  [[ -n "$last" && "$current" == "$last" ]] || fail "Current plan pointer does not reference the latest revision"
  printf 'Project state is valid.\n'
}

cmd_task_list() {
  local phase= execution= verification= freshness= readiness= query= shown=0 option value id row_phase title objective acceptance deps sources row_execution row_verification row_freshness rest row_readiness
  while (($#)); do
    option=$1
    (($# >= 2)) || fail "task list option requires a value: $option"
    value=$2
    case "$option" in
      --phase) validate_phase "$value"; phase=$value ;;
      --execution)
        case "$value" in PLANNED|IN_PROGRESS|DELIVERED|BLOCKED|DEFERRED|CANCELLED) ;; *) fail "Invalid execution state: $value" ;; esac
        execution=$value ;;
      --verification)
        case "$value" in PENDING|PASSED|FAILED) ;; *) fail "Invalid verification state: $value" ;; esac
        verification=$value ;;
      --freshness)
        case "$value" in CURRENT|REVIEW_REQUIRED|INVALIDATED) ;; *) fail "Invalid freshness state: $value" ;; esac
        freshness=$value ;;
      --readiness)
        case "$value" in READY|WAITING_FOR_DEPENDENCIES|WAITING_FOR_PLAN_REVISION|NOT_APPLICABLE) ;; *) fail "Invalid readiness state: $value" ;; esac
        readiness=$value ;;
      --query) valid_value 'Search query' "$value"; query=$value ;;
      *) fail "Unknown task list option: $option" ;;
    esac
    shift 2
  done
  check_state
  printf '%-16s %-30s %-14s %-16s %s\n' ID READINESS VERIFY FRESHNESS TITLE
  while IFS=$'\t' read -r id row_phase title objective acceptance deps sources row_execution row_verification row_freshness rest; do
    [[ "$id" == id ]] && continue
    row_readiness=$(task_readiness "$id")
    [[ -z "$phase" || "$row_phase" == "$phase" ]] || continue
    [[ -z "$execution" || "$row_execution" == "$execution" ]] || continue
    [[ -z "$verification" || "$row_verification" == "$verification" ]] || continue
    [[ -z "$freshness" || "$row_freshness" == "$freshness" ]] || continue
    [[ -z "$readiness" || "$row_readiness" == "$readiness" ]] || continue
    [[ -z "$query" || "$id $title $objective $acceptance" == *"$query"* ]] || continue
    printf '%-16s %-30s %-14s %-16s %s\n' "$id" "$row_readiness" "$row_verification" "$row_freshness" "$title"
    ((shown+=1))
  done < "$TASKS"
  (( shown > 0 )) || printf 'No tasks match the supplied filters.\n'
}

cmd_task_show() {
  local id=$1 deps
  check_state; find_task "$id"
  deps=$(field "$id" 6)
  awk -F '\t' -v id="$id" 'NR>1 && $1==id {
    printf "ID:              %s\nPhase:           %s\nTitle:           %s\nObjective:       %s\nAcceptance:      %s\nDependencies:    %s\nSources:         %s\nExecution:       %s\nVerification:    %s\nFreshness:       %s\nResult:           %s\nEvidence:         %s\nReason:           %s\nResume state:    %s\nCreated:          %s\nUpdated:          %s\n", $1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16
  }' "$TASKS"
  printf 'Readiness:       %s\n' "$(task_readiness "$id")"
  printf '\nDependencies:\n'
  if [[ -z "$deps" || "$deps" == '-' ]]; then printf '  none\n'; else
    IFS=',' read -r -a dep_list <<< "$deps"
    for dep in "${dep_list[@]}"; do printf '  %-16s execution=%-12s verification=%s\n' "$dep" "$(field "$dep" 8)" "$(field "$dep" 9)"; done
  fi
}

cmd_task_history() {
  local id=$1
  check_state
  find_task "$id"
  printf 'History: %s\n' "$id"
  printf '%-22s %-20s %s\n' TIMESTAMP ACTION DETAIL
  awk -F '\t' -v id="$id" 'NR>1 && $2==id {
    detail=$4; gsub(/\\t/," ",detail)
    printf "%-22s %-20s %s\n",$1,$3,detail
    found=1
  } END {if (!found) print "No events recorded."}' "$EVENTS"
}

render_source() {
  local ref=$1 path=${1%%#*} anchor= hash git_state resolved
  [[ "$ref" == *#* ]] && anchor=${ref#*#}
  resolved=$(resolve_source_file 'Task context' "$ref")
  hash=$(sha256sum -- "$resolved" | awk '{print $1}')
  git_state=UNTRACKED
  if git -C "$ROOT" ls-files --error-unmatch -- "$path" >/dev/null 2>&1; then
    if [[ -n "$(git -C "$ROOT" status --porcelain -- "$path")" ]]; then git_state=MODIFIED; else git_state=TRACKED_CLEAN; fi
  fi
  printf '\n--- SOURCE: %s ---\n' "$ref"
  printf 'SHA-256: %s\nGit state: %s\n\n' "$hash" "$git_state"
  if [[ -z "$anchor" ]]; then
    cat -- "$resolved"
  else
    grep -Fq "{#$anchor}" "$resolved" || fail "Markdown anchor not found: $ref"
    awk -v anchor="$anchor" '
      function heading_depth(line, m) { if (match(line,/^#+/)) return RLENGTH; return 0 }
      {
        depth=heading_depth($0)
        if (!started && depth>0 && index($0,"{#" anchor "}")) {started=1; target=depth}
        else if (started && depth>0 && depth<=target) exit
        if (started) print
      }
      END {if (!started) exit 4}
    ' "$resolved"
  fi
}

cmd_task_context() {
  local id=$1 deps sources src out stamp
  find_task "$id"
  mkdir -p "$STATE/contexts"
  stamp=$(date -u '+%Y%m%dT%H%M%S%N')
  out="$STATE/contexts/${id}-${stamp}.md"
  {
    printf '# Task context: %s\n\n' "$id"
    printf 'Generated: %s\n' "$(now)"
    printf 'Repository commit: %s\n' "$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || printf 'unknown')"
    printf 'Working tree: %s\n\n' "$(if [[ -n "$(git -C "$ROOT" status --porcelain 2>/dev/null || true)" ]]; then printf 'modified'; else printf 'clean or not a Git repository'; fi)"
    printf 'Plan revision: %s\n' "$(plan_current_id)"
    printf 'Plan changes pending: %s\n\n' "$(if plan_is_dirty "$(plan_current_id)"; then printf yes; else printf no; fi)"
    printf '## Task\n\n'
    printf 'ID: %s\n' "$id"
    printf 'Title: %s\n' "$(field "$id" 3)"
    printf 'Objective: %s\n' "$(field "$id" 4)"
    printf 'Acceptance criteria: %s\n' "$(field "$id" 5)"
    printf 'Dependencies: %s\n' "$(field "$id" 6)"
    printf 'Execution: %s\n' "$(field "$id" 8)"
    printf 'Verification: %s\n' "$(field "$id" 9)"
    printf 'Freshness: %s\n' "$(field "$id" 10)"
    printf 'Readiness: %s\n' "$(task_readiness "$id")"
    printf 'Existing result: %s\n' "$(field "$id" 11)"
    printf 'Existing evidence: %s\n\n' "$(field "$id" 12)"
    printf '## Selected source material\n'
    sources=$(field "$id" 7)
    if [[ -z "$sources" || "$sources" == '-' ]]; then
      printf '\nNo source references were registered for this task.\n'
    else
      IFS=',' read -r -a source_list <<< "$sources"
      for src in "${source_list[@]}"; do render_source "$src"; done
    fi
  } > "$out"
  log_event "$id" CONTEXT_GENERATED "${out#"$ROOT"/}"
  printf 'Context bundle: %s\n' "${out#"$ROOT"/}"
  printf 'Included source text is copied verbatim; no summarization or truncation is performed.\n'
}

parse_options() {
  # Populates OPT_* variables; parser is intentionally shared by task add and transitions.
  OPT_TITLE= OPT_OBJECTIVE= OPT_ACCEPTANCE= OPT_PHASE= OPT_DEPS= OPT_SOURCES= OPT_TEXT= OPT_CHANGE=
  OPT_HAS_TITLE=0 OPT_HAS_OBJECTIVE=0 OPT_HAS_ACCEPTANCE=0 OPT_HAS_PHASE=0
  OPT_HAS_DEPS=0 OPT_HAS_SOURCES=0 OPT_HAS_TEXT=0 OPT_HAS_CHANGE=0
  while (($#)); do
    case "$1" in
      --title) (($# >= 2)) || fail "--title requires a value"; OPT_TITLE=$2; OPT_HAS_TITLE=1; shift 2 ;;
      --objective) (($# >= 2)) || fail "--objective requires a value"; OPT_OBJECTIVE=$2; OPT_HAS_OBJECTIVE=1; shift 2 ;;
      --acceptance) (($# >= 2)) || fail "--acceptance requires a value"; OPT_ACCEPTANCE=$2; OPT_HAS_ACCEPTANCE=1; shift 2 ;;
      --phase) (($# >= 2)) || fail "--phase requires a value"; OPT_PHASE=$2; OPT_HAS_PHASE=1; shift 2 ;;
      --depends-on) (($# >= 2)) || fail "--depends-on requires a value"; OPT_DEPS=$2; OPT_HAS_DEPS=1; shift 2 ;;
      --sources) (($# >= 2)) || fail "--sources requires a value"; OPT_SOURCES=$2; OPT_HAS_SOURCES=1; shift 2 ;;
      --result|--evidence|--reason) (($# >= 2)) || fail "$1 requires a value"; OPT_TEXT=$2; OPT_HAS_TEXT=1; shift 2 ;;
      --change) (($# >= 2)) || fail "--change requires a value"; OPT_CHANGE=$2; OPT_HAS_CHANGE=1; shift 2 ;;
      *) fail "Unknown option: $1" ;;
    esac
  done
}

validate_source_list() {
  local owner=$1 list=$2 src resolved
  [[ -z "$list" || "$list" == '-' ]] && return 0
  IFS=',' read -r -a srcs <<< "$list"
  for src in "${srcs[@]}"; do
    [[ -n "$src" ]] || fail "$owner: empty source reference"
    resolved=$(resolve_source_file "$owner" "$src")
    if [[ "$src" == *#* ]]; then grep -Fq "{#${src#*#}}" "$resolved" || fail "$owner: Markdown anchor not found: $src"; fi
  done
}

dependency_reaches() {
  local node=$1 target=$2 deps dep
  [[ "$node" == "$target" ]] && return 0
  [[ ${VISITED_DEPS[$node]+yes} ]] && return 1
  VISITED_DEPS[$node]=1
  deps=$(field "$node" 6)
  [[ -n "$deps" && "$deps" != '-' ]] || return 1
  IFS=',' read -r -a dep_list <<< "$deps"
  for dep in "${dep_list[@]}"; do
    dependency_reaches "$dep" "$target" && return 0
  done
  return 1
}

validate_task_dependencies() {
  local id=$1 list=$2 dep
  [[ -z "$list" || "$list" == '-' ]] && return 0
  IFS=',' read -r -a deps <<< "$list"
  local -A seen=()
  for dep in "${deps[@]}"; do
    [[ -n "$dep" ]] || fail "$id: empty dependency ID"
    [[ "$dep" != "$id" ]] || fail "$id: task cannot depend on itself"
    [[ ! ${seen[$dep]+yes} ]] || fail "$id: duplicate dependency $dep"
    seen[$dep]=1
    find_task "$dep"
    local -A VISITED_DEPS=()
    if dependency_reaches "$dep" "$id"; then fail "$id: dependency $dep would create a cycle"; fi
  done
}

cmd_task_add() {
  local id=$1; shift
  parse_options "$@"
  [[ "$id" =~ ^[A-Z][A-Z0-9-]{1,31}$ ]] || fail "Task ID must match [A-Z][A-Z0-9-]{1,31}"
  valid_value title "$OPT_TITLE"; valid_value objective "$OPT_OBJECTIVE"; valid_value acceptance "$OPT_ACCEPTANCE"
  validate_phase "${OPT_PHASE:--}"
  local pair value
  for pair in "phase:$OPT_PHASE" "dependencies:$OPT_DEPS" "sources:$OPT_SOURCES"; do
    value=${pair#*:}
    [[ "$value" != *$'\n'* && "$value" != *$'\r'* && "$value" != *$'\t'* ]] || fail "${pair%%:*} must not contain tabs or newlines"
  done
  if awk -F '\t' -v id="$id" 'NR>1 && $1==id {found=1} END{exit !found}' "$TASKS"; then fail "Task already exists: $id"; fi
  validate_task_dependencies "$id" "$OPT_DEPS"
  validate_source_list "$id" "$OPT_SOURCES"
  local ts
  ts=$(now)
  begin_transaction "$id" CREATED "$OPT_TITLE"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\tPLANNED\tPENDING\tCURRENT\t-\t-\t-\t-\t%s\t%s\n' \
    "$id" "${OPT_PHASE:--}" "$OPT_TITLE" "$OPT_OBJECTIVE" "$OPT_ACCEPTANCE" "${OPT_DEPS:--}" "${OPT_SOURCES:--}" "$ts" "$ts" >> "$TASKS"
  commit_transaction
  printf 'Created task %s\n' "$id"
}

cmd_task_edit() {
  local id=$1; shift
  parse_options "$@"
  (( OPT_HAS_TITLE || OPT_HAS_OBJECTIVE || OPT_HAS_ACCEPTANCE || OPT_HAS_PHASE || OPT_HAS_DEPS || OPT_HAS_SOURCES )) || fail "task edit requires at least one planning-field option"
  find_task "$id"
  local execution resume phase title objective acceptance deps sources value
  execution=$(field "$id" 8); resume=$(field "$id" 14)
  case "$execution" in
    PLANNED|DEFERRED) ;;
    BLOCKED) [[ "$resume" == PLANNED ]] || fail "$id: planning fields can only be edited while BLOCKED from PLANNED" ;;
    *) fail "$id: planning fields cannot be edited after execution has started (state: $execution)" ;;
  esac
  phase=$(field "$id" 2); title=$(field "$id" 3); objective=$(field "$id" 4)
  acceptance=$(field "$id" 5); deps=$(field "$id" 6); sources=$(field "$id" 7)
  (( OPT_HAS_PHASE )) && phase=${OPT_PHASE:--}
  if (( OPT_HAS_TITLE )); then valid_value title "$OPT_TITLE"; title=$OPT_TITLE; fi
  if (( OPT_HAS_OBJECTIVE )); then valid_value objective "$OPT_OBJECTIVE"; objective=$OPT_OBJECTIVE; fi
  if (( OPT_HAS_ACCEPTANCE )); then valid_value acceptance "$OPT_ACCEPTANCE"; acceptance=$OPT_ACCEPTANCE; fi
  validate_phase "$phase"
  if (( OPT_HAS_DEPS )); then deps=${OPT_DEPS:--}; fi
  if (( OPT_HAS_SOURCES )); then sources=${OPT_SOURCES:--}; fi
  for value in "$phase" "$title" "$objective" "$acceptance" "$deps" "$sources"; do
    [[ "$value" != *$'\t'* && "$value" != *$'\n'* && "$value" != *$'\r'* ]] || fail "Planning fields must not contain tabs or newlines"
  done
  validate_task_dependencies "$id" "$deps"
  validate_source_list "$id" "$sources"
  local tmp="$TASKS.tmp.$$" ts
  ts=$(now)
  awk -F '\t' -v OFS='\t' -v id="$id" -v phase="$phase" -v title="$title" \
    -v objective="$objective" -v acceptance="$acceptance" -v deps="$deps" -v sources="$sources" -v ts="$ts" '
    NR==1 {print; next}
    $1==id {$2=phase; $3=title; $4=objective; $5=acceptance; $6=deps; $7=sources; $16=ts; found=1}
    {print}
    END {if (!found) exit 3}
  ' "$TASKS" > "$tmp" || { rm -f "$tmp"; fail "Failed to edit task $id"; }
  begin_transaction "$id" EDITED "Planning fields updated"
  mv -- "$tmp" "$TASKS"
  commit_transaction
  printf 'Updated task %s\n' "$id"
}

cmd_task_transition() {
  local action=$1 id=$2; shift 2
  if [[ "$action" == freshness ]]; then
    (($# >= 1)) || fail "freshness requires a state: current, review-required, or invalidated"
    local requested_freshness=$1; shift
    parse_options "$@"
    OPT_PHASE=$requested_freshness
  else
    parse_options "$@"
  fi
  find_task "$id"
  local execution verification freshness reason result evidence
  execution=$(field "$id" 8); verification=$(field "$id" 9); freshness=$(field "$id" 10)
  reason=${OPT_TEXT:--}; result=-; evidence=-
  case "$action" in
    start)
      [[ "$execution" == PLANNED ]] || fail "$id: start requires PLANNED, got $execution"
      plan_is_dirty "$(plan_current_id)" && fail "$id: plan has unrecorded changes; create a plan revision before starting work"
      local deps dep
      deps=$(field "$id" 6)
      if [[ -n "$deps" && "$deps" != '-' ]]; then
        IFS=',' read -r -a dep_list <<< "$deps"
        for dep in "${dep_list[@]}"; do dependency_satisfied "$dep" || fail "$id: dependency $dep is not verified and current (execution=$(field "$dep" 8), verification=$(field "$dep" 9), freshness=$(field "$dep" 10))"; done
      fi
      update_task "$id" START "${OPT_TEXT:--}" execution=IN_PROGRESS reason=-
      ;;
    deliver)
      [[ "$execution" == IN_PROGRESS ]] || fail "$id: deliver requires IN_PROGRESS, got $execution"
      valid_value result "$OPT_TEXT"; result=$OPT_TEXT
      update_task "$id" DELIVER "${OPT_TEXT:--}" execution=DELIVERED verification=PENDING result="$result" evidence=- reason=-
      ;;
    verify)
      [[ "$execution" == DELIVERED ]] || fail "$id: verify requires DELIVERED, got $execution"
      [[ "$verification" == PENDING || "$verification" == FAILED ]] || fail "$id: verification must be PENDING or FAILED"
      valid_value evidence "$OPT_TEXT"; evidence=$OPT_TEXT
      update_task "$id" VERIFY "$evidence" verification=PASSED freshness=CURRENT evidence="$evidence" reason=-
      ;;
    reject)
      [[ "$execution" == DELIVERED ]] || fail "$id: reject requires DELIVERED, got $execution"
      require_reason "$OPT_TEXT"
      update_task "$id" REJECT "$OPT_TEXT" verification=FAILED evidence=- reason="$OPT_TEXT"
      ;;
    rework)
      [[ "$execution" == DELIVERED && ( "$verification" == FAILED || "$freshness" == INVALIDATED ) ]] || fail "$id: rework requires DELIVERED with FAILED verification or INVALIDATED freshness"
      update_task "$id" REWORK "${OPT_TEXT:--}" execution=IN_PROGRESS verification=PENDING result=- evidence=- reason=-
      ;;
    block)
      [[ "$execution" == PLANNED || "$execution" == IN_PROGRESS ]] || fail "$id: block requires PLANNED or IN_PROGRESS"
      require_reason "$OPT_TEXT"
      update_task "$id" BLOCK "${OPT_TEXT:--}" execution=BLOCKED reason="$OPT_TEXT" resume_state="$execution"
      ;;
    unblock)
      [[ "$execution" == BLOCKED ]] || fail "$id: unblock requires BLOCKED"
      local resume
      resume=$(field "$id" 14)
      [[ "$resume" == PLANNED || "$resume" == IN_PROGRESS ]] || fail "$id: missing valid resume state"
      update_task "$id" UNBLOCK "${OPT_TEXT:--}" execution="$resume" reason=- resume_state=-
      ;;
    defer)
      [[ "$execution" == PLANNED ]] || fail "$id: defer requires PLANNED"
      require_reason "$OPT_TEXT"
      update_task "$id" DEFER "${OPT_TEXT:--}" execution=DEFERRED reason="$OPT_TEXT"
      ;;
    resume)
      [[ "$execution" == DEFERRED ]] || fail "$id: resume requires DEFERRED"
      update_task "$id" RESUME "${OPT_TEXT:--}" execution=PLANNED reason=-
      ;;
    cancel)
      [[ "$execution" != DELIVERED && "$execution" != CANCELLED ]] || fail "$id: cannot cancel a delivered or cancelled task"
      require_reason "$OPT_TEXT"
      update_task "$id" CANCEL "$OPT_TEXT" execution=CANCELLED reason="$OPT_TEXT"
      ;;
    freshness)
      case "$OPT_PHASE" in current) freshness=CURRENT ;; review-required) freshness=REVIEW_REQUIRED ;; invalidated) freshness=INVALIDATED ;; *) fail "freshness requires current, review-required, or invalidated" ;; esac
      require_reason "$OPT_TEXT"
      update_task "$id" FRESHNESS "$OPT_TEXT" freshness="$freshness" reason="$OPT_TEXT"
      ;;
  esac
  printf '%s: %s\n' "$id" "$action"
}

main() {
  (($#)) || { usage; exit 2; }
  local command=${1:-}; shift || true
  if [[ "$command" == help || "$command" == -h || "$command" == --help ]]; then usage; return; fi
  if [[ "$command" == init ]]; then (($# == 0)) || fail "init takes no arguments"; cmd_init; return; fi
  acquire_lock
  check_state
  ensure_plan_initialized
  case "$command" in
    status) (($# == 0)) || fail "status takes no arguments"; cmd_status ;;
    validate) (($# == 0)) || fail "validate takes no arguments"; cmd_validate ;;
    plan)
      (($# >= 1)) || fail "plan requires a subcommand"
      local sub=$1; shift
      case "$sub" in
        status) (($# == 0)) || fail "plan status takes no arguments"; cmd_plan_status ;;
        diff) (($# == 0)) || fail "plan diff takes no arguments"; cmd_plan_diff ;;
        history) (($# == 0)) || fail "plan history takes no arguments"; cmd_plan_history ;;
        revise) cmd_plan_revise "$@" ;;
        *) fail "Unknown plan subcommand: $sub" ;;
      esac
      ;;
    task)
      (($# >= 1)) || fail "task requires a subcommand"
      local sub=$1; shift
      case "$sub" in
        list) cmd_task_list "$@" ;;
        show) (($# == 1)) || fail "task show requires one ID"; cmd_task_show "$1" ;;
        history) (($# == 1)) || fail "task history requires one ID"; cmd_task_history "$1" ;;
        context) (($# == 1)) || fail "task context requires one ID"; cmd_task_context "$1" ;;
        add) (($# >= 1)) || fail "task add requires an ID"; local id=$1; shift; cmd_task_add "$id" "$@" ;;
        edit) (($# >= 1)) || fail "task edit requires an ID"; local id=$1; shift; cmd_task_edit "$id" "$@" ;;
        start|deliver|verify|reject|rework|block|unblock|defer|resume|cancel|freshness)
          (($# >= 1)) || fail "task $sub requires an ID"
          local id=$1; shift; cmd_task_transition "$sub" "$id" "$@" ;;
        *) fail "Unknown task subcommand: $sub" ;;
      esac
      ;;
    *) usage; fail "Unknown command: $command" ;;
  esac
}

main "$@"
