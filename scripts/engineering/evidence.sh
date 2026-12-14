#!/usr/bin/env bash
# Evidence provenance and integrity helper for PEMS.
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(cd -- "$HERE/../.." && pwd -P)
STATE="$ROOT/.project"
REG="$STATE/registers/evidence.tsv"
MANIFEST="$STATE/evidence-manifest.tsv"
LOCK="$STATE/.evidence.lock"
fail(){ printf 'ERROR: %s\n' "$*" >&2; exit 2; }
for c in awk sha256sum realpath flock; do command -v "$c" >/dev/null 2>&1 || fail "Required command not found: $c"; done
usage(){ cat <<'USAGE'
Evidence provenance
  scripts/engineering/evidence.sh capture ID --file REPOSITORY_PATH
  scripts/engineering/evidence.sh capture ID --reference URI
  scripts/engineering/evidence.sh verify ID
  scripts/engineering/evidence.sh review ID --reviewer NAME
  scripts/engineering/evidence.sh validate
  scripts/engineering/evidence.sh list
File evidence is SHA-256 fingerprinted. External references are locators only;
they are not cryptographically verified by this local tool.
USAGE
}
init(){ [[ -f "$MANIFEST" ]] || printf 'id\tkind\tlocator\tsha256\tcaptured_at\n' > "$MANIFEST"; }
row(){ awk -F '\t' -v id="$1" 'NR>1&&$1==id{print;found=1}END{if(!found)exit 1}' "$MANIFEST"; }
record_status(){ awk -F '\t' -v id="$1" 'NR>1&&$1==id{print $2;found=1}END{if(!found)exit 1}' "$REG"; }
record_source(){ awk -F '\t' -v id="$1" 'NR>1&&$1==id{print $5;found=1}END{if(!found)exit 1}' "$REG"; }
file_path(){ local p=$1 resolved; [[ "$p" != /* && "$p" != .. && "/$p/" != *"/../"* ]] || fail 'Evidence file must be repository-relative'; [[ -f "$ROOT/$p" ]] || fail "Evidence file not found: $p"; resolved=$(realpath -e -- "$ROOT/$p"); case "$resolved" in "$ROOT"/*) printf '%s' "$resolved";; *) fail 'Evidence file resolves outside repository';; esac; }
verify_id(){ local id=$1 r rid kind locator digest captured actual path status; status=$(record_status "$id") || fail "Unknown evidence record: $id"; [[ "$status" != INVALIDATED ]] || fail "Evidence $id is INVALIDATED"; r=$(row "$id") || fail "Evidence provenance not registered: $id"; IFS=$'\t' read -r rid kind locator digest captured <<< "$r"; [[ "$kind" == file ]] || fail "$id is not file-backed evidence; external references cannot be content-verified"; path=$(file_path "$locator"); actual=$(sha256sum -- "$path" | awk '{print $1}'); [[ "$actual" == "$digest" ]] || fail "Evidence integrity mismatch: $id (expected $digest, got $actual)"; printf 'VERIFIED %s sha256:%s %s\n' "$id" "$actual" "$locator"; }
validate_all(){ local id status title description source owner due evidence resolution related created updated; [[ "$(head -n1 "$MANIFEST")" == $'id\tkind\tlocator\tsha256\tcaptured_at' ]] || fail 'Invalid evidence manifest header'; awk -F '\t' 'NR>1{if(NF!=5||$1!~/^[A-Z][A-Z0-9-]{1,39}$/||$2!~/^(file|reference)$/||$3==""||$4!~/^(-|[0-9a-f]{64})$/||$5!~/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/||seen[$1]++){printf "evidence-manifest.tsv:%d malformed/duplicate row\n",NR;bad=1}if($2=="file"&&$4=="-"){printf "evidence-manifest.tsv:%d file evidence lacks digest\n",NR;bad=1}if($2=="reference"&&$4!="-"){printf "evidence-manifest.tsv:%d reference must not claim a content digest\n",NR;bad=1}}END{exit bad}' "$MANIFEST" || fail 'Evidence manifest validation failed'; while IFS=$'\t' read -r id status title description source owner due evidence resolution related created updated; do [[ "$id" == id || "$status" != REVIEWED ]] && continue; row "$id" >/dev/null || fail "Reviewed evidence has no provenance manifest entry: $id"; verify_id "$id" >/dev/null; done < "$REG"; printf 'Evidence provenance validation: PASSED\n'; }
main(){ (($#)) || { usage; exit 2; }; local cmd=$1; shift; [[ -f "$REG" ]] || fail 'PEMS evidence register is missing'; init; exec {fd}>"$LOCK"; flock -w 5 "$fd" || fail 'Could not acquire evidence lock'; case "$cmd" in
 capture)
  (($#==3)) || fail 'capture ID --file PATH|--reference URI'; local id=$1 mode=$2 value=$3 kind locator digest path ts tmp; [[ "$id" =~ ^[A-Z][A-Z0-9-]{1,39}$ ]] || fail 'Invalid evidence ID'; [[ "$(record_status "$id")" == RECORDED ]] || fail 'Only RECORDED evidence can receive an initial provenance entry'; ! awk -F '\t' -v id="$id" 'NR>1&&$1==id{f=1}END{exit !f}' "$MANIFEST" || fail "Provenance already exists for $id"; case "$mode" in
   --file) kind=file; path=$(file_path "$value"); locator=$value; digest=$(sha256sum -- "$path"|awk '{print $1}'); local src; src=$(record_source "$id"); [[ "$src" == - || "${src%%#*}" == "$locator" ]] || fail "Evidence source ($src) does not match captured file ($locator)";;
   --reference) kind=reference; locator=$value; digest=-; [[ "$locator" =~ ^(https?://|git:|ci:|artifact:) ]] || fail 'Reference must use https://, http://, git:, ci:, or artifact: scheme';;
   *) fail 'Expected --file or --reference';; esac; [[ "$locator" != *$'\t'* && "$locator" != *$'\n'* ]] || fail 'Locator contains forbidden characters'; ts=$(date -u '+%Y-%m-%dT%H:%M:%SZ'); tmp="$MANIFEST.tmp.$$"; cp -- "$MANIFEST" "$tmp"; printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$kind" "$locator" "$digest" "$ts" >> "$tmp"; mv -- "$tmp" "$MANIFEST"; printf 'Captured provenance for %s (%s)\n' "$id" "$kind";;
 verify) (($#==1)) || fail 'verify ID'; verify_id "$1";;
 review) [[ $# -eq 3 && $2 == --reviewer ]] || fail 'review ID --reviewer NAME'; local id=${1-} reviewer_name=${3-}; [[ -n "$reviewer_name" && "$reviewer_name" != *$'\t'* && "$reviewer_name" != *$'\n'* ]] || fail 'Reviewer must be non-empty and single-line'; verify_id "$id" >/dev/null; flock -u "$fd"; PEMS_EVIDENCE_INTERNAL=1 "$HERE/pems.sh" record update evidence "$id" --status REVIEWED --resolution "Reviewed by: $reviewer_name; SHA-256 verified";;
 validate) (($#==0)) || fail 'validate takes no arguments'; validate_all;;
 list) (($#==0)) || fail 'list takes no arguments'; cat "$MANIFEST";;
 *) usage; fail "Unknown command: $cmd";; esac; }
main "$@"
