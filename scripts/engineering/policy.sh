#!/usr/bin/env bash
# Versioned, project-owned PEMS policy configuration.
set -Eeuo pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(cd -- "$SCRIPT_DIR/../.." && pwd -P)
FILE="$ROOT/.project/policy.tsv"
fail(){ printf 'ERROR: %s\n' "$*" >&2; exit 2; }
valid_state(){ local type=$1 state=$2 states; case "$type" in requirement) states=" PROPOSED APPROVED IMPLEMENTED VERIFIED DEFERRED REJECTED ";; risk) states=" OPEN MITIGATING ACCEPTED AVOIDED TRANSFERRED CLOSED ";; finding) states=" OPEN TRIAGED PLANNED IN_PROGRESS FIXED RECHECK CLOSED WAIVED ";; control) states=" NOT_CONFIGURED NOT_DUE DUE IN_PROGRESS PASSED FAILED BLOCKED WAIVED STALE ";; decision) states=" PROPOSED ACCEPTED REJECTED SUPERSEDED ";; change) states=" PROPOSED ASSESSED APPROVED IMPLEMENTING COMPLETED REJECTED ROLLED_BACK ";; incident) states=" OPEN CONTAINED RESOLVED REVIEWED CLOSED ";; evidence) states=" RECORDED REVIEWED INVALIDATED ";; audit) states=" PLANNED IN_PROGRESS FINDINGS_RECORDED REMEDIATION RECHECK COMPLETED CANCELLED ";; schedule) states=" ACTIVE PAUSED COMPLETED CANCELLED ";; *) return 1;; esac; [[ "$states" == *" $state "* ]]; }
usage(){ cat <<'USAGE'
Usage:
  scripts/engineering/policy.sh init
  scripts/engineering/policy.sh validate
  scripts/engineering/policy.sh show
  scripts/engineering/policy.sh release-check

Policy rows use: version<TAB>kind<TAB>key<TAB>value
Kinds: severity, required, risk-role, transition, release-gate.
Transition key is TYPE:FROM and value is a comma-separated list of target states.
Required key is register type and value is comma-separated field names.
Release-gate value is TYPE:ID:STATUS.
USAGE
}
init(){
 mkdir -p "$(dirname "$FILE")"
 [[ ! -e "$FILE" ]] || fail 'Policy already exists; refusing to overwrite it'
 printf 'version\tkind\tkey\tvalue\n1\tseverity\tBLOCKER\tRelease-blocking defect or risk\n1\tseverity\tCRITICAL\tCritical correctness or security impact\n1\tseverity\tMAJOR\tMaterial functional or operational impact\n1\tseverity\tMINOR\tLimited impact with a viable workaround\n1\tseverity\tINFO\tObservation without immediate corrective action\n1\trisk-role\tOWNER\tPerson accountable for risk acceptance\n1\trequired\tfinding\ttitle,description\n1\trequired\trisk\ttitle,description\n1\ttransition\t*\t*\n' > "$FILE"
 printf 'Created policy configuration: %s\n' "${FILE#$ROOT/}"
}
validate(){
 [[ -f "$FILE" ]] || fail 'Policy is missing; run scripts/engineering/policy.sh init'
 awk -F '\t' '
 NR==1 {if($1!="version"||$2!="kind"||$3!="key"||$4!="value") bad=1; next}
 NF!=4 {printf "line %d: expected four tab-separated fields\n",NR;bad=1;next}
 $1 !~ /^[1-9][0-9]*$/ {printf "line %d: invalid policy version\n",NR;bad=1}
 $2 !~ /^(severity|required|risk-role|transition|release-gate)$/ {printf "line %d: unknown policy kind %s\n",NR,$2;bad=1}
 $3==""||$4=="" {printf "line %d: empty key/value\n",NR;bad=1}
 $2=="required" && $3 !~ /^(requirement|risk|finding|control|decision|change|incident|evidence|audit|schedule)$/ {printf "line %d: unknown required-field register %s\n",NR,$3;bad=1}
 $2=="required" && $4 !~ /^(title|description|source|owner|due_date|evidence|resolution|related)(,(title|description|source|owner|due_date|evidence|resolution|related))*$/ {printf "line %d: invalid required-field list\n",NR;bad=1}
 $2=="transition" && $3!="*" && $3 !~ /^(requirement|risk|finding|control|decision|change|incident|evidence|audit|schedule):[A-Z_]+$/ {printf "line %d: invalid transition key\n",NR;bad=1}
 $2=="release-gate" && $4 !~ /^(requirement|risk|finding|control|decision|change|incident|evidence|audit|schedule):[A-Z][A-Z0-9-]{1,39}:[A-Z_]+$/ {printf "line %d: invalid release gate\n",NR;bad=1}
 {k=$1 SUBSEP $2 SUBSEP $3; if(seen[k]++) {printf "line %d: duplicate policy key\n",NR;bad=1}}
 END {if(NR<2){print "policy has no entries";bad=1} exit bad}' "$FILE" || fail 'Policy validation failed'
 while IFS=$'\t' read -r _ kind key value; do
  case "$kind" in
   transition) if [[ "$key" != "*" ]]; then type=${key%%:*}; from=${key#*:}; valid_state "$type" "$from" || fail "Invalid transition source: $key"; IFS=, read -r -a targets <<< "$value"; for target in "${targets[@]}"; do [[ "$target" == "*" ]] || valid_state "$type" "$target" || fail "Invalid transition target: $type:$target"; done; fi;;
   release-gate) IFS=: read -r type id expected <<< "$value"; valid_state "$type" "$expected" || fail "Invalid release-gate state: $value";;
  esac
 done < <(tail -n +2 "$FILE")
 local versions; versions=$(awk -F '\t' 'NR>1{print $1}' "$FILE" | sort -u | wc -l)
 [[ "$versions" == 1 ]] || fail 'All rows must use the same policy version'
 printf 'Policy valid (version %s).\n' "$(awk -F '\t' 'NR==2{print $1}' "$FILE")"
}
show(){ validate >/dev/null; cat "$FILE"; }
release_check(){
 validate >/dev/null
 local bad=0 count=0 kind key value type id expected file status
 while IFS=$'\t' read -r _ kind key value; do
  [[ "$kind" == release-gate ]] || continue
  ((count+=1))
  IFS=: read -r type id expected <<< "$value"
  file="$ROOT/.project/registers/$type.tsv"
  status=$(awk -F '\t' -v id="$id" 'NR>1&&$1==id{print $2;exit}' "$file" 2>/dev/null || true)
  if [[ "$status" != "$expected" ]]; then printf 'BLOCKED %s: expected %s, actual %s\n' "$value" "$expected" "${status:-MISSING}"; bad=1
  else printf 'PASS %s\n' "$value"; fi
 done < "$FILE"
 ((count>0)) || { printf 'No release gates configured; nothing to evaluate.\n'; return 0; }
 ((bad==0)) || fail 'Release gates not satisfied'
 printf 'All configured release gates passed.\n'
}
cmd=${1:-}
if [[ -z "$cmd" ]]; then
 usage
 exit 0
fi
shift
case "$cmd" in
 init) (($#==0)) || fail 'init takes no arguments'; init;;
 validate) (($#==0)) || fail 'validate takes no arguments'; validate;;
 show) (($#==0)) || fail 'show takes no arguments'; show;;
 release-check) (($#==0)) || fail 'release-check takes no arguments'; release_check;;
 *) usage; fail "Unknown command: ${cmd:-<none>}";;
esac
