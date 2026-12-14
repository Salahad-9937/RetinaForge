#!/usr/bin/env bash
# Project Engineering Management System: generic engineering registers.
set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(cd -- "$SCRIPT_DIR/../.." && pwd -P)
STATE="$ROOT/.project"
TASKS="$STATE/tasks.tsv"
REG="$STATE/registers"
LOCK="$STATE/.pems.lock"
TSV_HEADER=$'id\tstatus\ttitle\tdescription\tsource\towner\tdue_date\tevidence\tresolution\trelated\tcreated_at\tupdated_at'

fail(){ printf 'ERROR: %s\n' "$*" >&2; exit 2; }
need(){ command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"; }
for c in awk cmp date flock realpath sha256sum; do need "$c"; done
now(){ date -u '+%Y-%m-%dT%H:%M:%SZ'; }
POLICY_FILE="$STATE/policy.tsv"
policy_value(){ awk -F '\t' -v kind="$1" -v key="$2" 'NR>1&&$2==kind&&$3==key{print $4;exit}' "$POLICY_FILE" 2>/dev/null; }
policy_required(){ local type=$1 field list; list=$(policy_value required "$type"); [[ -n "$list" ]] || return 0; IFS=, read -r -a fields <<< "$list"; for field in "${fields[@]}"; do case "$field" in title) [[ "$OPT_TITLE" != - ]] || fail "Policy requires $type.$field";; description) [[ "$OPT_DESCRIPTION" != - ]] || fail "Policy requires $type.$field";; source) [[ "$OPT_SOURCE" != - ]] || fail "Policy requires $type.$field";; owner) [[ "$OPT_OWNER" != - ]] || fail "Policy requires $type.$field";; due_date) [[ "$OPT_DUE" != - ]] || fail "Policy requires $type.$field";; evidence) [[ "$OPT_EVIDENCE" != - ]] || fail "Policy requires $type.$field";; resolution) [[ "$OPT_RESOLUTION" != - ]] || fail "Policy requires $type.$field";; related) [[ "$OPT_RELATED" != - ]] || fail "Policy requires $type.$field";; esac; done; }
policy_transition(){ local type=$1 from=$2 to=$3 allowed; allowed=$(policy_value transition "$type:$from"); [[ -n "$allowed" ]] || allowed=$(policy_value transition '*'); [[ -n "$allowed" ]] || return 0; [[ "$allowed" == '*' || ",${allowed// /}," == *",$to,"* ]] || fail "Policy rejects $type transition $from -> $to"; }
policy_risk_role(){ [[ "$1" != risk || "$2" != ACCEPTED ]] && return 0; local owner_role allowed_role found=0; owner_role=${OPT_OWNER%%:*}; while IFS= read -r allowed_role; do [[ "$owner_role" == "$allowed_role" ]] && found=1; done < <(awk -F '\t' 'NR>1&&$2=="risk-role"{print $3}' "$POLICY_FILE"); ((found==1)) || fail "Risk acceptance owner must use an allowed role prefix (ROLE:identity)"; [[ "$OPT_OWNER" == *:* && -n "${OPT_OWNER#*:}" ]] || fail "Risk acceptance owner must be ROLE:identity"; }
valid(){ local label=$1 v=$2; [[ -n "$v" ]] || fail "$label must not be empty"; [[ "$v" != *$'\t'* && "$v" != *$'\n'* && "$v" != *$'\r'* ]] || fail "$label must not contain tabs or newlines"; }
usage(){ cat <<'USAGE'
Project Engineering Management System

Usage:
  scripts/engineering/pems.sh init
  scripts/engineering/pems.sh policy validate|show|release-check
  scripts/engineering/pems.sh validate
  scripts/engineering/pems.sh report
  scripts/engineering/pems.sh impact [--apply] REPOSITORY_PATH [PATH ...]
  scripts/engineering/pems.sh trace report|check
  scripts/engineering/evidence.sh capture ID --file PATH|--reference URI
  scripts/engineering/evidence.sh verify ID
  scripts/engineering/evidence.sh review ID --reviewer NAME
  scripts/engineering/evidence.sh validate
  scripts/engineering/pems.sh flow add ID --title TEXT [--depends-on ID,ID] [--trigger TEXT]
  scripts/engineering/pems.sh flow ready
  scripts/engineering/pems.sh flow show ID
  scripts/engineering/pems.sh flow start ID
  scripts/engineering/pems.sh flow submit ID
  scripts/engineering/pems.sh flow verify ID --evidence REF
  scripts/engineering/pems.sh flow invalidate ID --reason TEXT|waive ID --reason TEXT
  scripts/engineering/pems.sh audit start AUDIT_ID
  scripts/engineering/pems.sh audit scope-add AUDIT_ID CONTROL_ID --criterion TEXT --method automated|human|hybrid
  scripts/engineering/pems.sh audit assess AUDIT_ID CONTROL_ID --result PASS|FAIL|BLOCKED --evidence REF [--reviewer NAME]
  scripts/engineering/pems.sh audit remediation AUDIT_ID
  scripts/engineering/pems.sh audit recheck AUDIT_ID
  scripts/engineering/pems.sh audit complete AUDIT_ID --evidence REF
  scripts/engineering/pems.sh audit report AUDIT_ID
  scripts/engineering/pems.sh record list TYPE
  scripts/engineering/pems.sh record show TYPE ID
  scripts/engineering/pems.sh record add TYPE ID --title TEXT --description TEXT --status STATE
      [--source PATH[#ANCHOR]] [--owner TEXT] [--due YYYY-MM-DD]
      [--evidence TEXT] [--resolution TEXT] [--related TYPE:ID,TYPE:ID]
  scripts/engineering/pems.sh record update TYPE ID [the same fields, all optional]

Types and states:
  requirement: PROPOSED APPROVED IMPLEMENTED VERIFIED DEFERRED REJECTED
  risk: OPEN MITIGATING ACCEPTED AVOIDED TRANSFERRED CLOSED
  finding: OPEN TRIAGED PLANNED IN_PROGRESS FIXED RECHECK CLOSED WAIVED
  control: NOT_CONFIGURED NOT_DUE DUE IN_PROGRESS PASSED FAILED BLOCKED WAIVED STALE
  decision: PROPOSED ACCEPTED REJECTED SUPERSEDED
  change: PROPOSED ASSESSED APPROVED IMPLEMENTING COMPLETED REJECTED ROLLED_BACK
  incident: OPEN CONTAINED RESOLVED REVIEWED CLOSED
  evidence: RECORDED REVIEWED INVALIDATED
  audit: PLANNED IN_PROGRESS FINDINGS_RECORDED REMEDIATION RECHECK COMPLETED CANCELLED
  schedule: ACTIVE PAUSED COMPLETED CANCELLED

All records share a common schema. References use TYPE:ID, including task:ID links.
Sources are repository-relative paths; optional anchors use #anchor.
USAGE
}

schema(){ case "$1" in
 requirement) printf '%s' 'PROPOSED APPROVED IMPLEMENTED VERIFIED DEFERRED REJECTED';;
 risk) printf '%s' 'OPEN MITIGATING ACCEPTED AVOIDED TRANSFERRED CLOSED';;
 finding) printf '%s' 'OPEN TRIAGED PLANNED IN_PROGRESS FIXED RECHECK CLOSED WAIVED';;
 control) printf '%s' 'NOT_CONFIGURED NOT_DUE DUE IN_PROGRESS PASSED FAILED BLOCKED WAIVED STALE';;
 decision) printf '%s' 'PROPOSED ACCEPTED REJECTED SUPERSEDED';;
 change) printf '%s' 'PROPOSED ASSESSED APPROVED IMPLEMENTING COMPLETED REJECTED ROLLED_BACK';;
 incident) printf '%s' 'OPEN CONTAINED RESOLVED REVIEWED CLOSED';;
 evidence) printf '%s' 'RECORDED REVIEWED INVALIDATED';;
 audit) printf '%s' 'PLANNED IN_PROGRESS FINDINGS_RECORDED REMEDIATION RECHECK COMPLETED CANCELLED';;
 schedule) printf '%s' 'ACTIVE PAUSED COMPLETED CANCELLED';;
 *) fail "Unknown register type: $1";; esac; }
file_for(){ if [[ "$1" == workflow ]]; then printf "%s/workflow.tsv" "$STATE"; else printf "%s/%s.tsv" "$REG" "$1"; fi; }
init(){
 mkdir -p "$REG" "$STATE"
 for t in requirement risk finding control decision change incident evidence audit schedule; do
  f=$(file_for "$t"); [[ -e "$f" ]] || printf '%s\n' "$TSV_HEADER" > "$f"
 done
 [[ -e "$STATE/pems-events.tsv" ]] || printf 'timestamp\ttype\tid\taction\tdetail\n' > "$STATE/pems-events.tsv"
 [[ -e "$STATE/control-rules.tsv" ]] || printf 'path_pattern\tcontrol_id\trationale\n' > "$STATE/control-rules.tsv"
 [[ -e "$STATE/audit-scope.tsv" ]] || printf 'audit_id\tcontrol_id\tcriterion\tmethod\tinitial_result\tinitial_evidence\tinitial_reviewer\trecheck_result\trecheck_evidence\trecheck_reviewer\tcreated_at\tupdated_at\n' > "$STATE/audit-scope.tsv"
 [[ -e "$STATE/workflow.tsv" ]] || printf "%s\n" "$FLOW_HEADER" > "$STATE/workflow.tsv"
 [[ -e "$STATE/evidence-manifest.tsv" ]] || printf 'id\tkind\tlocator\tsha256\tcaptured_at\n' > "$STATE/evidence-manifest.tsv"
 [[ -e "$POLICY_FILE" ]] || "$SCRIPT_DIR/policy.sh" init >/dev/null
 if [[ ! -e "$STATE/PEMS.md" ]]; then
 cat > "$STATE/PEMS.md" <<'DOC'
# Project Engineering Management System (PEMS)

PEMS is the generic engineering-control layer. `project.sh` remains the task and
plan authority; `pems.sh` manages typed engineering registers. It does not
replace Git, CI, test runners, specialist audits, or human acceptance.

## Registers

- requirements: lifecycle and verification evidence for requirements.
- risks: treatment, ownership, and review date for project risks.
- findings: audit defects and observations, separate from remediation tasks.
- controls: scheduled or event-triggered engineering controls and their results.
- decisions: rationale and disposition of technical/product decisions.
- changes: impact assessment and implementation lifecycle.
- incidents: operational failure and post-incident lifecycle.
- evidence: traceable evidence records and invalidation state.
- audit: audit execution lifecycle.
- schedule: recurring control schedule state.

All registers use a common TSV schema. `related` contains comma-separated
`TYPE:ID` references, including `task:ID` links into the task register. `source` is a repository-relative file, optionally with
`#anchor`. Do not mark a control PASSED without evidence. Do not close a finding
without both a resolution and evidence. WAIVED controls/findings require a
written resolution/rationale and a review date.

The register model intentionally does not infer that a record is true merely
because it exists. Evidence quality, audit scope, technical conclusions, and
risk acceptance remain subject to review by an authorized person.
DOC
 fi
 printf 'Initialized PEMS registers in %s\n' "${REG#$ROOT/}"
}

parse(){
 OPT_TITLE= OPT_DESCRIPTION= OPT_STATUS= OPT_SOURCE=- OPT_OWNER=- OPT_DUE=- OPT_EVIDENCE=- OPT_RESOLUTION=- OPT_RELATED=-
 local seen=' ' opt
 while (($#)); do
  opt=$1; shift; (($#)) || fail "Missing value for $opt"; value=$1; shift
  case "$opt" in
   --title) [[ "$seen" != *' title '* ]] || fail 'Duplicate --title'; OPT_TITLE=$value; seen+="title ";;
   --description) [[ "$seen" != *' description '* ]] || fail 'Duplicate --description'; OPT_DESCRIPTION=$value; seen+="description ";;
   --status) [[ "$seen" != *' status '* ]] || fail 'Duplicate --status'; OPT_STATUS=$value; seen+="status ";;
   --source) OPT_SOURCE=${value:--};; --owner) OPT_OWNER=${value:--};; --due) OPT_DUE=${value:--};;
   --evidence) OPT_EVIDENCE=${value:--};; --resolution) OPT_RESOLUTION=${value:--};; --related) OPT_RELATED=${value:--};;
   *) fail "Unknown option: $opt";;
  esac
 done
}

date_check(){
 local d=$1
 [[ "$d" == '-' ]] && return 0
 [[ "$d" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail "Invalid due date: $d"
 date -u -d "$d" '+%Y-%m-%d' 2>/dev/null | grep -Fxq "$d" || fail "Invalid calendar date: $d"
}
relation_check(){
 local owner=$1 rel=$2 ref rt rid target
 [[ "$rel" == '-' || -z "$rel" ]] && return 0
 IFS=',' read -r -a refs <<< "$rel"
 for ref in "${refs[@]}"; do
  [[ "$ref" == *:* ]] || fail "$owner: malformed relation $ref"
  rt=${ref%%:*}; rid=${ref#*:}; if [[ "$rt" == task ]]; then target="$STATE/tasks.tsv"; else schema "$rt" >/dev/null; target=$(file_for "$rt"); fi
  [[ "$rid" =~ ^[A-Z][A-Z0-9-]{1,39}$ ]] || fail "$owner: malformed related ID $rid"
  [[ -f "$target" ]] || fail "$owner: unknown relation $ref"
  awk -F '\t' -v id="$rid" 'NR>1&&$1==id{found=1}END{exit !found}' "$target" || fail "$owner: unresolved relation $ref"
 done
}

source_check(){
 local ref=$1 path resolved
 [[ "$ref" == '-' ]] && return 0
 path=${ref%%#*}
 [[ "$path" != /* && "$path" != .. && "/$path/" != *"/../"* ]] || fail "Source must remain inside repository: $ref"
 [[ -f "$ROOT/$path" ]] || fail "Source file does not exist: $ref"
 resolved=$(realpath -e -- "$ROOT/$path") || fail "Cannot resolve source: $ref"
 case "$resolved" in "$ROOT"/*) ;; *) fail "Source resolves outside repository: $ref";; esac
 if [[ "$ref" == *#* ]]; then grep -Fq "{#${ref#*#}}" "$resolved" || fail "Source anchor not found: $ref"; fi
}

finding_recheck_guard(){
 local status=$1 related=$2 ref audit_id audit_state failed
 [[ "$status" == CLOSED && "$related" != '-' ]] || return 0
 IFS=',' read -r -a refs <<< "$related"
 for ref in "${refs[@]}"; do
  [[ "$ref" == audit:* ]] || continue
  audit_id=${ref#audit:}; audit_state=$(audit_status "$audit_id")
  [[ "$audit_state" == RECHECK || "$audit_state" == COMPLETED ]] || fail "Finding linked to $audit_id cannot close before audit recheck"
  failed=$(awk -F '\t' -v a="$audit_id" 'NR>1&&$1==a&&$5=="FAIL"&&$8!="PASS"{n++}END{print n+0}' "$STATE/audit-scope.tsv")
  (( failed==0 )) || fail "Finding linked to $audit_id cannot close while $failed failed scope item(s) lack passing recheck"
 done
}

begin_transaction(){
 local type=$1 id=$2 action=$3 detail=$4 f tmp ts
 f=$(file_for "$type"); [[ ! -e "$STATE/.pems-transaction" ]] || fail 'An unfinished PEMS transaction exists; recovery is required'
 tmp=$(mktemp -d "$STATE/.pems-transaction.XXXXXX")
 cp -- "$f" "$tmp/register.tsv"
 cp -- "$STATE/pems-events.tsv" "$tmp/events.tsv"
 printf '%s\n' "$(basename -- "$f")" > "$tmp/register-name"
 ts=$(now); printf '%s\t%s\t%s\t%s\t%s\n' "$ts" "$type" "$id" "$action" "$detail" > "$tmp/event.tsv"
 mv -- "$tmp" "$STATE/.pems-transaction"
}
begin_scope_transaction(){
 local id=$1 action=$2 detail=$3 tmp ts
 [[ ! -e "$STATE/.pems-transaction" ]] || fail 'An unfinished PEMS transaction exists; recovery is required'
 tmp=$(mktemp -d "$STATE/.pems-transaction.XXXXXX")
 cp -- "$STATE/audit-scope.tsv" "$tmp/register.tsv"
 cp -- "$STATE/pems-events.tsv" "$tmp/events.tsv"
 printf 'audit-scope.tsv\n' > "$tmp/register-name"
 ts=$(now); printf '%s\taudit\t%s\t%s\t%s\n' "$ts" "$id" "$action" "$detail" > "$tmp/event.tsv"
 mv -- "$tmp" "$STATE/.pems-transaction"
}
commit_transaction(){
 [[ -f "$STATE/.pems-transaction/event.tsv" ]] || fail 'PEMS transaction journal is missing its event'
 cat -- "$STATE/.pems-transaction/event.tsv" >> "$STATE/pems-events.tsv"
 rm -rf -- "$STATE/.pems-transaction"
}
recover_transaction(){
 local schema_version=0
 [[ ! -f "$STATE/schema-version" ]] || schema_version=$(cat "$STATE/schema-version")
 [[ "$schema_version" =~ ^[0-9]+$ ]] || fail "Invalid project schema version: $schema_version"
 (( schema_version <= 1 )) || fail "Project schema $schema_version is newer than this tool supports (1)"
 local name target
 for stale in "$STATE"/.pems-transaction.*; do [[ -d "$stale" ]] && rm -rf -- "$stale"; done
 [[ -d "$STATE/.pems-transaction" ]] || return 0
 [[ -f "$STATE/.pems-transaction/register-name" && -f "$STATE/.pems-transaction/register.tsv" && -f "$STATE/.pems-transaction/events.tsv" && -f "$STATE/.pems-transaction/event.tsv" ]] || fail 'Incomplete PEMS transaction backup; manual recovery required'
 name=$(cat "$STATE/.pems-transaction/register-name")
 [[ "$name" =~ ^(requirement|risk|finding|control|decision|change|incident|evidence|audit|schedule|audit-scope)\.tsv$ ]] || fail 'Invalid PEMS transaction register name'
 if [[ "$name" == audit-scope.tsv ]]; then target="$STATE/audit-scope.tsv"; else target="$REG/$name"; fi
 [[ -f "$target" ]] || fail "PEMS transaction target is missing: $target"
 cat -- "$STATE/.pems-transaction/events.tsv" "$STATE/.pems-transaction/event.tsv" > "$STATE/.pems-transaction/events.expected"
 if cmp -s -- "$STATE/.pems-transaction/events.expected" "$STATE/pems-events.tsv"; then
  printf 'Recovered committed PEMS transaction.\n' >&2
 else
  cp -- "$STATE/.pems-transaction/register.tsv" "$target"
  cp -- "$STATE/.pems-transaction/events.tsv" "$STATE/pems-events.tsv"
  printf 'Rolled back interrupted PEMS transaction.\n' >&2
 fi
 rm -rf -- "$STATE/.pems-transaction"
}

record_add(){
 local type=$1 id=$2; shift 2; local f ts states
 [[ "$id" =~ ^[A-Z][A-Z0-9-]{1,39}$ ]] || fail "Invalid record ID: $id"
 parse "$@"; valid title "$OPT_TITLE"; valid description "$OPT_DESCRIPTION"; valid status "$OPT_STATUS"; policy_required "$type"
 states=" $(schema "$type") "; [[ "$states" == *" $OPT_STATUS "* ]] || fail "Invalid $type status: $OPT_STATUS"
 policy_required "$type"
 if [[ "$type" == evidence && "$OPT_STATUS" != RECORDED ]]; then fail "Evidence records must start RECORDED; use evidence.sh capture and review"; fi
 if [[ "$type" == audit && "$OPT_STATUS" != PLANNED ]]; then fail 'New audits must start in PLANNED; use audit lifecycle commands for transitions'; fi
 valid title "$OPT_TITLE"; valid description "$OPT_DESCRIPTION"
 policy_required "$type"
 date_check "$OPT_DUE"
 source_check "$OPT_SOURCE"; relation_check "$type/$id" "$OPT_RELATED"
 [[ "$type" != finding ]] || finding_recheck_guard "$OPT_STATUS" "$OPT_RELATED"
 f=$(file_for "$type"); [[ -f "$f" ]] || fail 'PEMS is not initialized; run pems.sh init'
 ! awk -F '\t' -v id="$id" 'NR>1&&$1==id{found=1}END{exit !found}' "$f" || fail "$type record already exists: $id"
 if [[ "$type" == control && "$OPT_STATUS" == PASSED && "$OPT_EVIDENCE" == '-' ]]; then fail 'A PASSED control requires --evidence'; fi
 if [[ "$type" == requirement && "$OPT_STATUS" == VERIFIED && "$OPT_EVIDENCE" == "-" ]]; then fail 'A VERIFIED requirement requires --evidence'; fi
 if [[ "$type" == decision && "$OPT_STATUS" == ACCEPTED && "$OPT_RESOLUTION" == "-" ]]; then fail 'An ACCEPTED decision requires --resolution rationale'; fi
 if [[ "$type" == audit && "$OPT_STATUS" == COMPLETED && "$OPT_EVIDENCE" == "-" ]]; then fail 'A COMPLETED audit requires --evidence'; fi
 if [[ "$type" == incident && "$OPT_STATUS" == CLOSED && ( "$OPT_RESOLUTION" == "-" || "$OPT_EVIDENCE" == "-" ) ]]; then fail 'A CLOSED incident requires --resolution and --evidence'; fi
 if [[ "$type" == finding && "$OPT_STATUS" == CLOSED && ( "$OPT_RESOLUTION" == '-' || "$OPT_EVIDENCE" == '-' ) ]]; then fail 'A CLOSED finding requires --resolution and --evidence'; fi
 if [[ ( "$type" == finding || "$type" == control ) && "$OPT_STATUS" == WAIVED && ( "$OPT_RESOLUTION" == '-' ) ]]; then fail 'WAIVED requires --resolution rationale'; fi
 if [[ "$type" == risk && "$OPT_STATUS" == ACCEPTED && ( "$OPT_OWNER" == '-' || "$OPT_RESOLUTION" == '-' ) ]]; then fail 'ACCEPTED risk requires --owner and --resolution rationale'; fi
 if [[ "$type" == risk && "$OPT_STATUS" == ACCEPTED ]]; then local roles role found=0; roles=$(awk -F '\t' 'NR>1&&$2=="risk-role"{print $3}' "$POLICY_FILE"); role=${OPT_OWNER%%:*}; while IFS= read -r allowed_role; do [[ "$role" == "$allowed_role" ]] && found=1; done <<< "$roles"; ((found==1)) || fail "Risk acceptance owner must use an allowed role prefix (ROLE:identity)"; fi
 policy_risk_role "$type" "$OPT_STATUS"
 begin_transaction "$type" "$id" ADD "$OPT_STATUS"
 ts=$(now); printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$OPT_STATUS" "$OPT_TITLE" "$OPT_DESCRIPTION" "$OPT_SOURCE" "$OPT_OWNER" "$OPT_DUE" "$OPT_EVIDENCE" "$OPT_RESOLUTION" "$OPT_RELATED" "$ts" "$ts" >> "$f"
 commit_transaction
 printf 'Created %s record %s\n' "$type" "$id"
}

record_update(){
 local type=$1 id=$2; shift 2; local f tmp row
 f=$(file_for "$type"); [[ -f "$f" ]] || fail "Missing register: $type"
 awk -F '\t' -v id="$id" 'NR>1&&$1==id{found=1}END{exit !found}' "$f" || fail "Unknown $type record: $id"
 parse "$@"
 # Preserve omitted values by reading the existing row.
 row=$(awk -F '\t' -v id="$id" 'NR>1&&$1==id{for(i=1;i<=12;i++){printf "%s%s",$i,(i==12?ORS:OFS)};exit}' OFS='\t' "$f")
 IFS=$'\t' read -r old_id old_status old_title old_desc old_source old_owner old_due old_ev old_res old_rel old_created old_updated <<< "$row"
 [[ -n "$OPT_TITLE" ]] || OPT_TITLE=$old_title; [[ -n "$OPT_DESCRIPTION" ]] || OPT_DESCRIPTION=$old_desc; [[ -n "$OPT_STATUS" ]] || OPT_STATUS=$old_status
 if [[ "$type" == audit && "$OPT_STATUS" != "$old_status" && "${AUDIT_INTERNAL_TRANSITION:-0}" != 1 ]]; then fail 'Audit status transitions must use the audit subcommands'; fi
 [[ "$OPT_SOURCE" != '-' ]] || OPT_SOURCE=$old_source; [[ "$OPT_OWNER" != '-' ]] || OPT_OWNER=$old_owner; [[ "$OPT_DUE" != '-' ]] || OPT_DUE=$old_due
 [[ "$OPT_EVIDENCE" != '-' ]] || OPT_EVIDENCE=$old_ev; [[ "$OPT_RESOLUTION" != '-' ]] || OPT_RESOLUTION=$old_res; [[ "$OPT_RELATED" != '-' ]] || OPT_RELATED=$old_rel
 states=" $(schema "$type") "; [[ "$states" == *" $OPT_STATUS "* ]] || fail "Invalid $type status: $OPT_STATUS"
 policy_transition "$type" "$old_status" "$OPT_STATUS"
 policy_required "$type"
 if [[ "$type" == evidence && "$OPT_STATUS" == REVIEWED && "${PEMS_EVIDENCE_INTERNAL:-0}" != 1 ]]; then fail "Evidence review must use evidence.sh review after digest verification"; fi
 valid title "$OPT_TITLE"; valid description "$OPT_DESCRIPTION"
 for v in "$OPT_SOURCE" "$OPT_OWNER" "$OPT_DUE" "$OPT_EVIDENCE" "$OPT_RESOLUTION" "$OPT_RELATED"; do [[ "$v" != *$'\t'* && "$v" != *$'\n'* && "$v" != *$'\r'* ]] || fail 'Record fields must not contain tabs or newlines'; done
 date_check "$OPT_DUE"; source_check "$OPT_SOURCE"; relation_check "$type/$id" "$OPT_RELATED"
 [[ "$type" != finding ]] || finding_recheck_guard "$OPT_STATUS" "$OPT_RELATED"
 if [[ "$type" == control && "$OPT_STATUS" == PASSED && "$OPT_EVIDENCE" == '-' ]]; then fail 'A PASSED control requires --evidence'; fi
 if [[ "$type" == requirement && "$OPT_STATUS" == VERIFIED && "$OPT_EVIDENCE" == "-" ]]; then fail 'A VERIFIED requirement requires --evidence'; fi
 if [[ "$type" == decision && "$OPT_STATUS" == ACCEPTED && "$OPT_RESOLUTION" == "-" ]]; then fail 'An ACCEPTED decision requires --resolution rationale'; fi
 if [[ "$type" == audit && "$OPT_STATUS" == COMPLETED && "$OPT_EVIDENCE" == "-" ]]; then fail 'A COMPLETED audit requires --evidence'; fi
 if [[ "$type" == incident && "$OPT_STATUS" == CLOSED && ( "$OPT_RESOLUTION" == "-" || "$OPT_EVIDENCE" == "-" ) ]]; then fail 'A CLOSED incident requires --resolution and --evidence'; fi
 if [[ "$type" == finding && "$OPT_STATUS" == CLOSED && ( "$OPT_RESOLUTION" == '-' || "$OPT_EVIDENCE" == '-' ) ]]; then fail 'A CLOSED finding requires --resolution and --evidence'; fi
 if [[ ( "$type" == finding || "$type" == control ) && "$OPT_STATUS" == WAIVED && ( "$OPT_RESOLUTION" == '-' ) ]]; then fail 'WAIVED requires --resolution rationale'; fi
 policy_risk_role "$type" "$OPT_STATUS"
 begin_transaction "$type" "$id" UPDATE "$OPT_STATUS"
 tmp="$f.tmp.$$"; local ts; ts=$(now)
 awk -F '\t' -v OFS='\t' -v id="$id" -v st="$OPT_STATUS" -v ti="$OPT_TITLE" -v de="$OPT_DESCRIPTION" -v so="$OPT_SOURCE" -v ow="$OPT_OWNER" -v du="$OPT_DUE" -v ev="$OPT_EVIDENCE" -v re="$OPT_RESOLUTION" -v rl="$OPT_RELATED" -v ts="$ts" 'NR==1{print;next}$1==id{$2=st;$3=ti;$4=de;$5=so;$6=ow;$7=du;$8=ev;$9=re;$10=rl;$12=ts}{print}' "$f" > "$tmp"
 mv -- "$tmp" "$f"; commit_transaction
 printf 'Updated %s record %s\n' "$type" "$id"
}

validate(){
 "$SCRIPT_DIR/policy.sh" validate >/dev/null
 local t f bad=0 id st title desc src owner due ev res rel created updated ref rt rid target
 for t in requirement risk finding control decision change incident evidence audit schedule; do
  f=$(file_for "$t"); [[ -f "$f" ]] || fail "Missing register: $t"
  [[ "$(head -n1 "$f")" == "$TSV_HEADER" ]] || fail "Invalid header: $f"
  awk -F '\t' -v type="$t" -v states=" $(schema "$t") " '
   NR>1 {if(NF!=12){printf "%s:%d: expected 12 fields, got %d\n",type,NR,NF;bad=1}
   if($1==""||seen[$1]++){printf "%s:%d: empty/duplicate ID %s\n",type,NR,$1;bad=1}
   if($1!~/^[A-Z][A-Z0-9-]{1,39}$/){printf "%s:%d: invalid ID %s\n",type,NR,$1;bad=1}
   if(states !~ (" " $2 " ")){printf "%s:%d: invalid status %s\n",type,NR,$2;bad=1}
   if($3==""||$4==""){printf "%s:%d: title/description required\n",type,NR;bad=1}
   if($7!="-"&&$7!~/^[0-9]{4}-[0-9]{2}-[0-9]{2}$/){printf "%s:%d: invalid due date\n",type,NR;bad=1}
   if($11!~/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/||$12!~/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/){printf "%s:%d: invalid timestamp\n",type,NR;bad=1}
   if(type=="control"&&$2=="PASSED"&&$8=="-"){printf "%s:%d: PASSED without evidence\n",type,NR;bad=1}
   if(type=="requirement"&&$2=="VERIFIED"&&$8=="-"){printf "%s:%d: VERIFIED without evidence\n",type,NR;bad=1}
   if(type=="decision"&&$2=="ACCEPTED"&&$9=="-"){printf "%s:%d: ACCEPTED without rationale\n",type,NR;bad=1}
   if(type=="audit"&&$2=="COMPLETED"&&$8=="-"){printf "%s:%d: COMPLETED without evidence\n",type,NR;bad=1}
   if(type=="incident"&&$2=="CLOSED"&&($8=="-"||$9=="-")){printf "%s:%d: CLOSED without resolution/evidence\n",type,NR;bad=1}
   if(type=="finding"&&$2=="CLOSED"&&($8=="-"||$9=="-")){printf "%s:%d: CLOSED without resolution/evidence\n",type,NR;bad=1}
   if((type=="finding"||type=="control")&&$2=="WAIVED"&&($9=="-")){printf "%s:%d: WAIVED without rationale\n",type,NR;bad=1}
   if(type=="risk"&&$2=="ACCEPTED"&&($6=="-"||$9=="-")){printf "%s:%d: ACCEPTED risk lacks owner/rationale\n",type,NR;bad=1}
   } END{exit bad}' "$f" || bad=1
 done
 (( bad == 0 )) || fail 'PEMS register validation failed'
 # Validate repository-bound source paths and typed cross-register references.
 for t in requirement risk finding control decision change incident evidence audit schedule; do
  f=$(file_for "$t")
  while IFS=$'\t' read -r id st title desc src owner due ev res rel created updated; do
   [[ "$id" == id ]] && continue
   date_check "$due"
   source_check "$src"
   if [[ "$rel" != '-' && -n "$rel" ]]; then
    IFS=',' read -r -a refs <<< "$rel"
    for ref in "${refs[@]}"; do
     [[ "$ref" == *:* ]] || fail "$t/$id: malformed relation $ref"
     rt=${ref%%:*}; rid=${ref#*:}; if [[ "$rt" == task ]]; then target="$TASKS"; else schema "$rt" >/dev/null; target=$(file_for "$rt"); fi; [[ -f "$target" ]] || fail "$t/$id: unknown relation type $rt"
     awk -F '\t' -v id="$rid" 'NR>1&&$1==id{found=1}END{exit !found}' "$target" || fail "$t/$id: unresolved relation $ref"
    done
   fi
  done < "$f"
 done
 flow_validate
 local rules="$STATE/control-rules.tsv" rule_pattern rule_id rule_reason
 [[ -f "$rules" ]] || fail 'Missing control-rules.tsv'
 [[ "$(head -n1 "$rules")" == $'path_pattern\tcontrol_id\trationale' ]] || fail 'Invalid control-rules.tsv header'
 while IFS=$'\t' read -r rule_pattern rule_id rule_reason; do
  [[ "$rule_pattern" == path_pattern ]] && continue
  [[ -n "$rule_pattern" && "$rule_id" =~ ^[A-Z][A-Z0-9-]{1,39}$ && -n "$rule_reason" ]] || fail 'Malformed control impact rule'
  awk -F '\t' -v id="$rule_id" 'NR>1&&$1==id{found=1}END{exit !found}' "$(file_for control)" || fail "Impact rule references unknown control: $rule_id"
 done < "$rules"
 [[ -f "$STATE/pems-events.tsv" ]] || fail 'Missing PEMS event log'
 [[ -f "$STATE/audit-scope.tsv" ]] || fail 'Missing audit-scope.tsv'
 [[ "$(head -n1 "$STATE/audit-scope.tsv")" == $'audit_id\tcontrol_id\tcriterion\tmethod\tinitial_result\tinitial_evidence\tinitial_reviewer\trecheck_result\trecheck_evidence\trecheck_reviewer\tcreated_at\tupdated_at' ]] || fail 'Invalid audit-scope.tsv header'
 awk -F '\t' 'NR>1{if(NF!=12||$1!~/^[A-Z][A-Z0-9-]{1,39}$/||$2!~/^[A-Z][A-Z0-9-]{1,39}$/||$3==""||$4!~/^(automated|human|hybrid)$/||$5!~/^(\-|PASS|FAIL|BLOCKED)$/||$8!~/^(\-|PASS)$/||$11!~/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/||$12!~/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/){printf "audit-scope.tsv:%d: malformed row\n",NR;bad=1} key=$1 SUBSEP $2;if(seen[key]++){printf "audit-scope.tsv:%d: duplicate scope item\n",NR;bad=1}}END{exit bad}' "$STATE/audit-scope.tsv" || fail 'Audit scope validation failed'
 while IFS=$'\t' read -r aid cid criterion method ir ie iv rr re rv created updated; do
  [[ "$aid" == audit_id ]] && continue
  awk -F '\t' -v id="$aid" 'NR>1&&$1==id{found=1}END{exit !found}' "$(file_for audit)" || fail "Audit scope references unknown audit: $aid"
  awk -F '\t' -v id="$cid" 'NR>1&&$1==id{found=1}END{exit !found}' "$(file_for control)" || fail "Audit scope references unknown control: $cid"
  if [[ "$ir" != '-' && ( "$ie" == '-' || ( ( "$method" == human || "$method" == hybrid ) && "$iv" == '-' ) ) ]]; then fail "Audit $aid/$cid has incomplete initial assessment evidence"; fi
  if [[ "$rr" != '-' && ( "$re" == '-' || ( ( "$method" == human || "$method" == hybrid ) && "$rv" == '-' ) ) ]]; then fail "Audit $aid/$cid has incomplete recheck evidence"; fi
 done < "$STATE/audit-scope.tsv"
 "$SCRIPT_DIR/evidence.sh" validate >/dev/null
 printf 'PEMS validation: PASSED\n'
}

report(){
 printf 'Project Engineering Management System\n'
 for t in requirement risk finding control decision change incident evidence audit schedule; do
  f=$(file_for "$t"); [[ -f "$f" ]] || continue
  printf '\n%s\n' "$t"
  awk -F '\t' 'NR>1{count[$2]++;total++} END{printf "  total: %d\n",total;for(s in count)printf "  %-20s %d\n",s,count[s]}' "$f" | sort
 done
 printf "\nworkflow\n"
 awk -F '\t' 'NR>1{count[$5]++;total++} END{printf "  total: %d\n",total;for(s in count)printf "  %-24s %d\n",s,count[s]}' "$(flow_file)" | sort
}


impact(){
 local apply=0 path pattern id rationale control_file row status title desc src owner due ev res rel created updated matched=0 changed=0
 if [[ "${1:-}" == --apply ]]; then apply=1; shift; fi
 (($#>0)) || fail 'impact requires one or more repository-relative changed paths'
 local -a paths=("$@")
 for path in "${paths[@]}"; do
  [[ "$path" != /* && "$path" != *$'\t'* && "$path" != *$'\n'* ]] || fail "Invalid changed path: $path"
  [[ "$path" != .. && "/$path/" != *"/../"* ]] || fail "Path escapes repository: $path"
 done
 flow_validate
 local rules="$STATE/control-rules.tsv"
 [[ -f "$rules" ]] || fail "Missing impact rules: $rules"
 [[ "$(head -n1 "$rules")" == $'path_pattern\tcontrol_id\trationale' ]] || fail 'Invalid control-rules.tsv header'
 control_file=$(file_for control)
 printf 'Change impact assessment%s\n' "$([[ $apply == 1 ]] && printf ' (apply)' || printf ' (dry run)')"
 while IFS=$'\t' read -r pattern id rationale; do
  [[ "$pattern" == path_pattern || -z "$pattern" ]] && continue
  [[ -n "$id" && -n "$rationale" ]] || fail "Malformed impact rule: $pattern"
  local hit=0
  for path in "${paths[@]}"; do case "$path" in $pattern) hit=1;; esac; done
  (( hit )) || continue
  row=$(awk -F '\t' -v id="$id" 'NR>1&&$1==id{for(i=1;i<=12;i++)printf "%s%s",$i,(i==12?ORS:OFS);exit}' OFS=$'\t' "$control_file")
  [[ -n "$row" ]] || fail "Impact rule references unknown control: $id"
  IFS=$'\t' read -r _ status title desc src owner due ev res rel created updated <<< "$row"
  ((matched+=1))
  case "$status" in
   PASSED|NOT_DUE|DUE|IN_PROGRESS)
    printf '  %-16s %s -> %s (%s)\n' "$id" "$status" STALE "$rationale"
    if (( apply )); then
     [[ ! -e "$STATE/.pems-transaction" ]] || fail 'An unfinished PEMS transaction exists; recovery is required'
     begin_transaction control "$id" UPDATE "IMPACT:$rationale"
     local tmp="$control_file.tmp.$$" ts; ts=$(now)
     awk -F '\t' -v OFS=$'\t' -v id="$id" -v ts="$ts" 'NR==1{print;next}$1==id{$2="STALE";$12=ts}{print}' "$control_file" > "$tmp"
     mv -- "$tmp" "$control_file"
     commit_transaction
     ((changed+=1))
    fi;;
   NOT_CONFIGURED|FAILED|BLOCKED|WAIVED|STALE)
    printf '  %-16s %s (no automatic transition)\n' "$id" "$status";;
   *) fail "Unsupported control state for $id: $status";;
  esac
 done < "$rules"
 # Evidence tied to a changed repository file is no longer current. This is
 # deliberately conservative: only explicit source paths are invalidated.
 local evidence_file evidence_row evidence_id evidence_status evidence_source evidence_title evidence_desc evidence_owner evidence_due evidence_value evidence_resolution evidence_related evidence_created evidence_updated evidence_tmp evidence_ts evidence_hit
 evidence_file=$(file_for evidence)
 while IFS=$'\t' read -r evidence_id evidence_status evidence_title evidence_desc evidence_source evidence_owner evidence_due evidence_value evidence_resolution evidence_related evidence_created evidence_updated; do
  [[ "$evidence_id" == id || "$evidence_source" == '-' ]] && continue
  evidence_source=${evidence_source%%#*}; evidence_hit=0
  for path in "${paths[@]}"; do [[ "$evidence_source" == "$path" ]] && evidence_hit=1; done
  (( evidence_hit )) || continue
  ((matched+=1))
  case "$evidence_status" in
   RECORDED|REVIEWED)
    printf '  evidence %-12s %s -> %s (source changed: %s)\n' "$evidence_id" "$evidence_status" INVALIDATED "$evidence_source"
    if (( apply )); then
     begin_transaction evidence "$evidence_id" UPDATE "SOURCE_CHANGED:$evidence_source"
     evidence_tmp="$evidence_file.tmp.$$"; evidence_ts=$(now)
     awk -F '\t' -v OFS='\t' -v id="$evidence_id" -v ts="$evidence_ts" 'NR==1{print;next}$1==id{$2="INVALIDATED";$12=ts}{print}' "$evidence_file" > "$evidence_tmp"
     mv -- "$evidence_tmp" "$evidence_file"; commit_transaction; ((changed+=1))
    fi;;
   INVALIDATED) printf '  evidence %-12s already INVALIDATED\n' "$evidence_id";;
   *) fail "Unsupported evidence state for $evidence_id: $evidence_status";;
  esac
 done < "$evidence_file"
 (( matched > 0 )) || { printf '  No configured controls or evidence sources match the supplied paths.\n'; return 0; }
 if (( apply )); then printf 'Applied: %d control/evidence record(s) invalidated or marked STALE.\n' "$changed"; else printf 'Dry run: %d matching control/evidence rule(s); use --apply to apply invalidation.\n' "$matched"; fi
}

trace_command(){
 local mode=$1 id status title description source owner due evidence resolution related created updated
 local task_count decision_count evidence_count ready_tasks reviewed_evidence gaps=0 total=0 ref kind rid row task_exec task_verify task_fresh ev_status
 [[ "$mode" == report || "$mode" == check ]] || fail 'trace accepts report or check'
 printf 'Requirement traceability matrix\n'
 printf '%-14s %-12s %-7s %-10s %-10s %-10s %s\n' 'REQUIREMENT' 'STATUS' 'TASKS' 'DECISIONS' 'EVIDENCE' 'IMPLEMENT' 'GAPS'
 while IFS=$'\t' read -r id status title description source owner due evidence resolution related created updated; do
  [[ "$id" == id ]] && continue
  ((total+=1)); task_count=0; decision_count=0; evidence_count=0; ready_tasks=0; reviewed_evidence=0; local_gaps=()
  if [[ "$related" != '-' && -n "$related" ]]; then
   IFS=',' read -r -a refs <<< "$related"
   for ref in "${refs[@]}"; do
    kind=${ref%%:*}; rid=${ref#*:}
    case "$kind" in
     task)
      ((task_count+=1))
      row=$(awk -F '\t' -v id="$rid" 'NR>1&&$1==id{print $8 "\t" $9 "\t" $10;exit}' "$TASKS")
      IFS=$'\t' read -r task_exec task_verify task_fresh <<< "$row"
      if [[ "$task_exec" == DELIVERED && "$task_verify" == PASSED && "$task_fresh" == CURRENT ]]; then ((ready_tasks+=1)); fi;;
     decision) ((decision_count+=1));;
     evidence)
      ((evidence_count+=1))
      ev_status=$(awk -F '\t' -v id="$rid" 'NR>1&&$1==id{print $2;exit}' "$(file_for evidence)")
      if [[ "$ev_status" == REVIEWED ]]; then "$SCRIPT_DIR/evidence.sh" verify "$rid" >/dev/null || local_gaps+=(invalid-evidence); ((reviewed_evidence+=1)); fi;;
    esac
   done
  fi
  case "$status" in
   APPROVED|IMPLEMENTED|VERIFIED)
    (( task_count > 0 )) || local_gaps+=(missing-task)
    (( decision_count > 0 )) || local_gaps+=(missing-decision);;
  esac
  case "$status" in
   IMPLEMENTED|VERIFIED)
    [[ "$source" != '-' ]] || local_gaps+=(missing-source)
    (( ready_tasks > 0 )) || local_gaps+=(no-verified-task);;
  esac
  if [[ "$status" == VERIFIED ]]; then
   (( reviewed_evidence > 0 )) || local_gaps+=(no-reviewed-evidence)
  fi
  local gap_text=OK
  if ((${#local_gaps[@]})); then gap_text=$(IFS=,; printf '%s' "${local_gaps[*]}"); ((gaps+=${#local_gaps[@]})); fi
  printf '%-14s %-12s %-7d %-10d %-10d %-10s %s\n' "$id" "$status" "$task_count" "$decision_count" "$evidence_count" "$([[ $ready_tasks -gt 0 ]] && printf READY || printf GAP)" "$gap_text"
 done < "$(file_for requirement)"
 printf '\nRequirements: %d; traceability gaps: %d\n' "$total" "$gaps"
 if [[ "$mode" == check && $gaps -gt 0 ]]; then return 1; fi
}

audit_status(){
 local row
 row=$(awk -F '\t' -v id="$1" 'NR>1&&$1==id{print $2;found=1}END{if(!found)exit 1}' "$(file_for audit)") || fail "Unknown audit: $1"
 printf '%s' "$row"
}

audit_set_status(){
 local id=$1 status=$2
 AUDIT_INTERNAL_TRANSITION=1 record_update audit "$id" --status "$status"
 printf '%s\t%s\t%s\t%s\t%s\n' "$(now)" audit "$id" TRANSITION "$status" >> "$STATE/pems-events.tsv"
}

audit_scope_add(){
 local audit_id=$1 control_id=$2 criterion= method= status
 shift 2
 while (($#)); do
  case "$1" in
   --criterion|--method) (($#>=2)) || fail "Missing value for $1"; key=$1; value=$2; shift 2; [[ "$key" == --criterion ]] && criterion=$value || method=$value;;
   *) fail "Unknown audit scope option: $1";;
  esac
 done
 valid criterion "$criterion"; [[ "$method" == automated || "$method" == human || "$method" == hybrid ]] || fail 'Audit method must be automated, human, or hybrid'
 status=$(audit_status "$audit_id"); [[ "$status" == PLANNED || "$status" == IN_PROGRESS ]] || fail "Cannot change scope while audit is $status"
 awk -F '\t' -v id="$control_id" 'NR>1&&$1==id{found=1}END{exit !found}' "$(file_for control)" || fail "Unknown control: $control_id"
 ! awk -F '\t' -v a="$audit_id" -v c="$control_id" 'NR>1&&$1==a&&$2==c{found=1}END{exit !found}' "$STATE/audit-scope.tsv" || fail "Control already belongs to audit scope: $control_id"
 local ts tmp; ts=$(now); tmp="$STATE/audit-scope.tsv.tmp.$$"
 begin_scope_transaction "$audit_id" SCOPE_ADD "$control_id"
 cat "$STATE/audit-scope.tsv" > "$tmp"
 printf '%s\t%s\t%s\t%s\t-\t-\t-\t-\t-\t-\t%s\t%s\n' "$audit_id" "$control_id" "$criterion" "$method" "$ts" "$ts" >> "$tmp"
 mv -- "$tmp" "$STATE/audit-scope.tsv"
 commit_transaction
 [[ "$status" == IN_PROGRESS ]] || audit_set_status "$audit_id" IN_PROGRESS
 printf 'Added %s to audit %s scope (%s review).\n' "$control_id" "$audit_id" "$method"
}

audit_assess(){
 local audit_id=$1 control_id=$2 result= evidence= reviewer= status row method ts tmp
 shift 2
 while (($#)); do
  (($#>=2)) || fail "Missing value for $1"; key=$1; value=$2; shift 2
  case "$key" in --result) result=$value;; --evidence) evidence=$value;; --reviewer) reviewer=$value;; *) fail "Unknown audit assess option: $key";; esac
 done
 [[ "$result" == PASS || "$result" == FAIL || "$result" == BLOCKED ]] || fail 'Result must be PASS, FAIL, or BLOCKED'
 valid evidence "$evidence"; [[ "$evidence" != '-' ]] || fail 'Assessment requires evidence'
 status=$(audit_status "$audit_id")
 [[ "$status" == IN_PROGRESS || "$status" == FINDINGS_RECORDED || "$status" == RECHECK ]] || fail "Cannot assess controls while audit is $status"
 row=$(awk -F '\t' -v a="$audit_id" -v c="$control_id" 'NR>1&&$1==a&&$2==c{for(i=1;i<=12;i++)printf "%s%s",$i,(i==12?ORS:OFS);found=1;exit}END{if(!found)exit 1}' OFS=$'\t' "$STATE/audit-scope.tsv") || fail "Control is not in audit scope: $control_id"
 IFS=$'\t' read -r _ _ _ method initial_result initial_evidence initial_reviewer recheck_result recheck_evidence recheck_reviewer _ _ <<< "$row"
 if [[ "$method" == human || "$method" == hybrid ]]; then valid reviewer "$reviewer"; [[ "$reviewer" != '-' ]] || fail "$method assessment requires --reviewer"; fi
 if [[ "$status" == RECHECK ]]; then
  [[ "$initial_result" == FAIL ]] || fail 'Only failed initial checks require recheck'
  [[ "$result" == PASS ]] || fail 'A recheck can close a finding only with PASS; record remaining failure separately'
  [[ "$recheck_result" == '-' ]] || fail "Recheck already recorded for $control_id"
  tmp="$STATE/audit-scope.tsv.tmp.$$"; ts=$(now)
  begin_scope_transaction "$audit_id" ASSESS "$control_id:$result:$evidence"
  awk -F '\t' -v OFS=$'\t' -v a="$audit_id" -v c="$control_id" -v ev="$evidence" -v rv="${reviewer:--}" -v ts="$ts" 'NR==1{print;next}$1==a&&$2==c{$8="PASS";$9=ev;$10=rv;$12=ts}{print}' "$STATE/audit-scope.tsv" > "$tmp"
 else
  [[ "$initial_result" == '-' || "$initial_result" == BLOCKED ]] || fail "Initial assessment already exists for $control_id"
  tmp="$STATE/audit-scope.tsv.tmp.$$"; ts=$(now)
  begin_scope_transaction "$audit_id" ASSESS "$control_id:$result:$evidence"
  awk -F '\t' -v OFS=$'\t' -v a="$audit_id" -v c="$control_id" -v rs="$result" -v ev="$evidence" -v rv="${reviewer:--}" -v ts="$ts" 'NR==1{print;next}$1==a&&$2==c{$5=rs;$6=ev;$7=rv;$12=ts}{print}' "$STATE/audit-scope.tsv" > "$tmp"
 fi
 mv -- "$tmp" "$STATE/audit-scope.tsv"
 commit_transaction
 if [[ "$status" != RECHECK && "$result" == FAIL && "$status" != FINDINGS_RECORDED ]]; then audit_set_status "$audit_id" FINDINGS_RECORDED; fi
 printf 'Recorded %s assessment for %s in audit %s.\n' "$result" "$control_id" "$audit_id"
}

audit_command(){
 local sub=$1 id=${2:-} status total pending failed findings
 shift 2
 case "$sub" in
  start)
   (($#==0)) || fail 'audit start AUDIT_ID takes no options'
   status=$(audit_status "$id"); [[ "$status" == PLANNED ]] || fail "Audit must be PLANNED, not $status"
   audit_set_status "$id" IN_PROGRESS; printf 'Started audit %s.\n' "$id";;
  scope-add) (($#>=1)) || fail 'audit scope-add requires CONTROL_ID'; local control=$1; shift; audit_scope_add "$id" "$control" "$@";;
  assess) (($#>=1)) || fail 'audit assess requires CONTROL_ID'; local control=$1; shift; audit_assess "$id" "$control" "$@";;
  remediation)
   (($#==0)) || fail 'audit remediation takes no options'; status=$(audit_status "$id"); [[ "$status" == FINDINGS_RECORDED ]] || fail "Audit must be FINDINGS_RECORDED, not $status"
   findings=$(awk -F '\t' -v a="audit:$id" 'NR>1&&$10~("(^|,)" a "(,|$)"){n++}END{print n+0}' "$(file_for finding)"); (( findings>0 )) || fail 'Failed audit checks require at least one linked finding before remediation'
   audit_set_status "$id" REMEDIATION;;
  recheck)
   (($#==0)) || fail 'audit recheck takes no options'; status=$(audit_status "$id"); [[ "$status" == REMEDIATION ]] || fail "Audit must be in REMEDIATION, not $status"
   audit_set_status "$id" RECHECK;;
  complete)
   local evidence=; while (($#)); do [[ "$1" == --evidence && $# -ge 2 ]] || fail 'audit complete accepts --evidence REF'; evidence=$2; shift 2; done
   valid evidence "$evidence"; [[ "$evidence" != '-' ]] || fail 'Audit completion requires evidence'
   status=$(audit_status "$id"); [[ "$status" == IN_PROGRESS || "$status" == RECHECK ]] || fail "Audit cannot complete from $status"
   total=$(awk -F '\t' -v a="$id" 'NR>1&&$1==a{n++}END{print n+0}' "$STATE/audit-scope.tsv"); (( total>0 )) || fail 'Audit cannot complete without defined coverage'
   pending=$(awk -F '\t' -v a="$id" 'NR>1&&$1==a&&$5=="-"{n++}END{print n+0}' "$STATE/audit-scope.tsv"); (( pending==0 )) || fail "Audit has $pending unassessed scope item(s)"
   failed=$(awk -F '\t' -v a="$id" 'NR>1&&$1==a&&($5=="BLOCKED"||($5=="FAIL"&&$8!="PASS")){n++}END{print n+0}' "$STATE/audit-scope.tsv"); (( failed==0 )) || fail "Audit has $failed failed/blocked item(s) without successful recheck"
   findings=$(awk -F '\t' -v a="audit:$id" 'NR>1&&$10~("(^|,)" a "(,|$)")&&$2!="CLOSED"&&$2!="WAIVED"{n++}END{print n+0}' "$(file_for finding)"); (( findings==0 )) || fail "Audit has $findings unresolved finding(s)"
   AUDIT_INTERNAL_TRANSITION=1 record_update audit "$id" --status COMPLETED --evidence "$evidence"
   printf '%s\t%s\t%s\t%s\t%s\n' "$(now)" audit "$id" COMPLETE "$evidence" >> "$STATE/pems-events.tsv"
   printf 'Completed audit %s.\n' "$id";;
  report)
   (($#==0)) || fail 'audit report AUDIT_ID takes no options'; awk -F '\t' -v a="$id" 'NR==1{print;next}$1==a{print}' "$STATE/audit-scope.tsv";;
  *) fail "Unknown audit subcommand: $sub";;
 esac
}


FLOW_HEADER=$'id\ttitle\tdepends_on\ttriggers\tstatus\tevidence\tcreated_at\tupdated_at'
flow_file(){ printf '%s/workflow.tsv' "$STATE"; }
flow_get(){ awk -F '\t' -v id="$1" 'NR>1&&$1==id{print;found=1}END{if(!found)exit 1}' "$(flow_file)"; }
flow_dependencies_ready(){
 local deps=$1 dep row status
 [[ "$deps" == '-' || -z "$deps" ]] && return 0
 IFS=',' read -r -a dep_list <<< "$deps"
 for dep in "${dep_list[@]}"; do
  row=$(flow_get "$dep") || return 1
  IFS=$'\t' read -r _ _ _ _ status _ _ _ <<< "$row"
  [[ "$status" == PASSED || "$status" == WAIVED ]] || return 1
 done
}
flow_add(){
 local id=$1 title= triggers=- deps=- ts tmp
 shift
 while (($#)); do
  (($#>=2)) || fail "Missing value for $1"; key=$1; value=$2; shift 2
  case "$key" in --title) title=$value;; --depends-on) deps=$value;; --trigger) triggers=$value;; *) fail "Unknown flow add option: $key";; esac
 done
 [[ "$id" =~ ^[A-Z][A-Z0-9-]{1,39}$ ]] || fail "Invalid workflow ID: $id"
 valid title "$title"; valid trigger "$triggers"
 [[ "$deps" == '-' || "$deps" =~ ^[A-Z][A-Z0-9-]*(,[A-Z][A-Z0-9-]*)*$ ]] || fail 'Malformed --depends-on list'
 ! awk -F '\t' -v id="$id" 'NR>1&&$1==id{found=1}END{exit !found}' "$(flow_file)" || fail "Workflow item already exists: $id"
 if [[ "$deps" != '-' ]]; then
  IFS=',' read -r -a dep_list <<< "$deps"
  for dep in "${dep_list[@]}"; do [[ "$dep" != "$id" ]] || fail 'Workflow item cannot depend on itself'; flow_get "$dep" >/dev/null || fail "Unknown workflow dependency: $dep"; done
 fi
 ts=$(now); begin_transaction workflow "$id" ADD "deps=$deps"; printf '%s\t%s\t%s\t%s\tPLANNED\t-\t%s\t%s\n' "$id" "$title" "$deps" "${triggers:--}" "$ts" "$ts" >> "$(flow_file)"
 commit_transaction
 printf 'Added workflow item %s.\n' "$id"
}
flow_list(){
 local mode=${1:-all} id title deps triggers status evidence created updated ready
 printf 'id\tderived_state\ttitle\tdepends_on\tstatus\ttriggers\n'
 while IFS=$'\t' read -r id title deps triggers status evidence created updated; do
  [[ "$id" == id ]] && continue
  ready=READY; flow_dependencies_ready "$deps" || ready=BLOCKED
  [[ "$status" == IN_PROGRESS || "$status" == AWAITING_VERIFICATION || "$status" == PASSED || "$status" == STALE || "$status" == WAIVED ]] && ready=$status
  [[ "$mode" == all || "$ready" == READY ]] || continue
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$ready" "$title" "$deps" "$status" "$triggers"
 done < "$(flow_file)"
}
flow_transition(){
 local id=$1 expected=$2 next=$3 evidence=${4:--} row ts tmp title deps triggers status oldev created updated
 row=$(flow_get "$id") || fail "Unknown workflow item: $id"
 IFS=$'\t' read -r _ title deps triggers status oldev created updated <<< "$row"
 [[ "$status" == "$expected" ]] || fail "$id must be $expected, not $status"
 ts=$(now); tmp="$(flow_file).tmp.$$"; begin_transaction workflow "$id" TRANSITION "$expected->$next; evidence=$evidence"
 awk -F '\t' -v OFS='\t' -v id="$id" -v st="$next" -v ev="$evidence" -v ts="$ts" 'NR==1{print;next}$1==id{$5=st;$6=ev;$8=ts}{print}' "$(flow_file)" > "$tmp"
 mv -- "$tmp" "$(flow_file)"; commit_transaction
 printf '%s: %s -> %s\n' "$id" "$expected" "$next"
}
flow_invalidate_dependents(){
 local parent=$1 reason=$2 id title deps triggers status evidence created updated
 while IFS=$'\t' read -r id title deps triggers status evidence created updated; do
  [[ "$id" == id || ( "$status" != PASSED && "$status" != IN_PROGRESS && "$status" != AWAITING_VERIFICATION ) ]] && continue
  case ",$deps," in *",$parent,"*) flow_transition "$id" "$status" STALE "upstream $parent invalidated: $reason"; flow_invalidate_dependents "$id" "upstream $parent invalidated";; esac
 done < "$(flow_file)"
}
flow_command(){
 local sub=$1; shift
 case "$sub" in
  add) (($#>=1)) || fail 'flow add ID --title TEXT [--depends-on ID,ID] [--trigger TEXT]'; local id=$1; shift; flow_add "$id" "$@";;
  list) (($#<=1)) || fail 'flow list [all|ready]'; local mode=${1:-all}; [[ "$mode" == all || "$mode" == ready ]] || fail 'flow list mode must be all or ready'; flow_list "$mode";;
  ready) (($#==0)) || fail 'flow ready takes no arguments'; flow_list ready;;
  start) (($#==1)) || fail 'flow start ID'; local row id title deps triggers status evidence created updated; row=$(flow_get "$1") || fail "Unknown workflow item: $1"; IFS=$'\t' read -r id title deps triggers status evidence created updated <<< "$row"; [[ "$status" == PLANNED || "$status" == STALE ]] || fail "$id must be PLANNED or STALE"; flow_dependencies_ready "$deps" || fail "$id is blocked by unfinished dependencies"; flow_transition "$id" "$status" IN_PROGRESS;;
  submit) (($#==1)) || fail 'flow submit ID'; flow_transition "$1" IN_PROGRESS AWAITING_VERIFICATION;;
  verify) (($#==3)) || fail 'flow verify ID --evidence REF'; [[ "$2" == --evidence ]] || fail 'flow verify requires --evidence REF'; valid evidence "$3"; [[ "$3" != '-' ]] || fail 'Verification requires evidence'; flow_transition "$1" AWAITING_VERIFICATION PASSED "$3";;
  waive) (($#==3)) || fail 'flow waive ID --reason TEXT'; [[ "$2" == --reason ]] || fail 'flow waive requires --reason TEXT'; valid reason "$3"; row=$(flow_get "$1") || fail "Unknown workflow item: $1"; IFS=$'\t' read -r _ _ deps _ _ _ _ _ <<< "$row"; flow_dependencies_ready "$deps" || fail "$1 is blocked by unfinished dependencies"; flow_transition "$1" PLANNED WAIVED "$3";;
  invalidate) (($#==3)) || fail 'flow invalidate ID --reason TEXT'; [[ "$2" == --reason ]] || fail 'flow invalidate requires --reason TEXT'; valid reason "$3"; flow_transition "$1" PASSED STALE "$3"; flow_invalidate_dependents "$1" "$3";;
  show) (($#==1)) || fail 'flow show ID'; flow_get "$1";;
  *) fail "Unknown flow subcommand: $sub";;
 esac
}
flow_validate(){
 local id title deps triggers status evidence created updated dep row
 [[ -f "$(flow_file)" ]] || fail 'Missing workflow.tsv'
 [[ "$(head -n1 "$(flow_file)")" == "$FLOW_HEADER" ]] || fail 'Invalid workflow.tsv header'
 awk -F '\t' 'function visit(n, i, d, parts, k) { if (color[n] == 1) { cycle=1; return } if (color[n] == 2) return; color[n]=1; split(depmap[n], parts, ","); for (k in parts) if (parts[k] != "-" && parts[k] != "") visit(parts[k]); color[n]=2 } NR>1{depmap[$1]=$3; if(NF!=8||$1!~/^[A-Z][A-Z0-9-]{1,39}$/||$2==""||$3==""||$4==""||$5!~/^(PLANNED|IN_PROGRESS|AWAITING_VERIFICATION|PASSED|STALE|WAIVED)$/||$6==""||$7!~/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/||$8!~/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/||seen[$1]++){printf "workflow.tsv:%d: malformed/duplicate row\n",NR;bad=1}}END{for (n in depmap) visit(n); if(cycle){print "workflow dependency cycle detected"; bad=1} exit bad}' "$(flow_file)" || fail 'Workflow register validation failed'
 while IFS=$'\t' read -r id title deps triggers status evidence created updated; do
  [[ "$id" == id || "$deps" == '-' ]] && continue
  IFS=',' read -r -a dep_list <<< "$deps"
  for dep in "${dep_list[@]}"; do [[ "$dep" != "$id" ]] || fail "$id depends on itself"; flow_get "$dep" >/dev/null || fail "$id references unknown dependency $dep"; done
 done < "$(flow_file)"
}
main(){ (($#)) || { usage; exit 2; }; local cmd=$1; shift
 case "$cmd" in
  policy) (($#>=1)) || fail 'policy requires validate, show, or release-check'; sub=$1; shift; exec "$SCRIPT_DIR/policy.sh" "$sub" "$@";;
  help|-h|--help) usage;;
  init) (($#==0)) || fail 'init takes no arguments'; init;;
  impact)
   [[ -d "$REG" ]] || fail 'PEMS not initialized; run pems.sh init'
   exec {fd}> "$LOCK"; flock -w 5 "$fd" || fail 'Could not acquire PEMS lock'
   recover_transaction; impact "$@";;
  trace)
   (($#==1)) || fail 'trace requires exactly one subcommand: report or check'
   [[ -d "$REG" ]] || fail 'PEMS not initialized; run pems.sh init'
   exec {fd}> "$LOCK"; flock -w 5 "$fd" || fail 'Could not acquire PEMS lock'
   recover_transaction; validate >/dev/null; trace_command "$1";;
  flow)
   (($#>=1)) || fail 'flow requires a subcommand'; [[ -d "$REG" ]] || fail 'PEMS not initialized; run pems.sh init'
   exec {fd}> "$LOCK"; flock -w 5 "$fd" || fail 'Could not acquire PEMS lock'
   recover_transaction; flow_command "$@";;
  audit)
   (($#>=2)) || fail 'audit requires a subcommand and audit ID'; [[ -d "$REG" ]] || fail 'PEMS not initialized; run pems.sh init'
   exec {fd}> "$LOCK"; flock -w 5 "$fd" || fail 'Could not acquire PEMS lock'
   recover_transaction; local sub=$1 id=$2; shift 2; audit_command "$sub" "$id" "$@";;
  validate|report)
   (($#==0)) || fail "$cmd takes no arguments"; [[ -d "$REG" ]] || fail 'PEMS not initialized; run pems.sh init'
   exec {fd}> "$LOCK"; flock -w 5 "$fd" || fail 'Could not acquire PEMS lock'
   recover_transaction
   [[ "$cmd" == validate ]] && validate || report;;
  record)
   (($#>=2)) || fail 'record requires a subcommand and type'; local sub=$1 type=$2; shift 2; schema "$type" >/dev/null
   [[ -d "$REG" ]] || fail 'PEMS not initialized; run pems.sh init'
   exec {fd}> "$LOCK"; flock -w 5 "$fd" || fail 'Could not acquire PEMS lock'
   recover_transaction
   case "$sub" in
    list) (($#==0)) || fail 'record list TYPE takes no extra arguments'; cat "$(file_for "$type")";;
    show) (($#==1)) || fail 'record show TYPE ID requires one ID'; awk -F '\t' -v id="$1" 'NR==1||$1==id{if(NR>1)found=1;print} END{if(!found)exit 3}' "$(file_for "$type")" || fail "Unknown $type record: $1";;
    add) (($#>=1)) || fail 'record add TYPE ID requires ID'; local id=$1; shift; record_add "$type" "$id" "$@";;
    update) (($#>=1)) || fail 'record update TYPE ID requires ID'; local id=$1; shift; record_update "$type" "$id" "$@";;
    *) fail "Unknown record command: $sub";;
   esac;;
  *) usage; fail "Unknown command: $cmd";;
 esac
}
main "$@"
