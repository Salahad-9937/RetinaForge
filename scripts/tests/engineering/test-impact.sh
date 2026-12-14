#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
ROOT="$TMP/repo"; mkdir -p "$ROOT/scripts/engineering"; cp "$SCRIPT_DIR/../../engineering/pems.sh" "$ROOT/scripts/engineering/pems.sh"; cp "$SCRIPT_DIR/../../engineering/evidence.sh" "$ROOT/scripts/engineering/evidence.sh"; cp "$SCRIPT_DIR/../../engineering/policy.sh" "$ROOT/scripts/engineering/policy.sh"; chmod +x "$ROOT/scripts/engineering/pems.sh"
P="$ROOT/scripts/engineering/pems.sh"
"$P" init >/dev/null
"$P" record add evidence EVD-001 --title 'CI evidence' --description 'Recorded passing CI run' --status RECORDED
"$P" record add control CTRL-001 --title 'Build gate' --description 'Build and test gate' --status PASSED --evidence 'EVD-001: run 1'
printf 'path_pattern\tcontrol_id\trationale\ncrates/**\tCTRL-001\tCore source changed\n' > "$ROOT/.project/control-rules.tsv"
"$P" impact crates/core.rs > "$TMP/dry"
grep -Fq 'CTRL-001         PASSED -> STALE' "$TMP/dry"
grep -Fq 'PASSED' <("$P" record show control CTRL-001)
printf 'PASS: impact dry run reports without mutation\n'
"$P" impact --apply crates/core.rs > "$TMP/apply"
grep -Fq 'STALE' <("$P" record show control CTRL-001)
grep -Fq 'IMPACT:Core source changed' "$ROOT/.project/pems-events.tsv"
"$P" validate >/dev/null
printf 'PASS: impact apply invalidates and journals control\n'
# A matching unconfigured control is reported but never promoted or invalidated.
"$P" record add control CTRL-002 --title 'Unconfigured check' --description 'Not configured yet' --status NOT_CONFIGURED
printf 'crates/**\tCTRL-002\tUnconfigured check remains untouched\n' >> "$ROOT/.project/control-rules.tsv"
"$P" impact --apply crates/core.rs > "$TMP/unconfigured"
grep -Fq 'NOT_CONFIGURED (no automatic transition)' "$TMP/unconfigured"
grep -Fq 'NOT_CONFIGURED' <("$P" record show control CTRL-002)
printf 'PASS: impact never changes an unconfigured control\n'
