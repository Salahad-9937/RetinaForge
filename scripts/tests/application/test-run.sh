#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
ROOT="$TMP/repo"; mkdir -p "$ROOT/scripts/application" "$ROOT/target/release"
cp "$SCRIPT_DIR/../../application/run.sh" "$ROOT/scripts/application/run.sh"
if (cd "$ROOT" && scripts/application/run.sh >"$TMP/out" 2>"$TMP/err"); then
  echo 'FAIL: run without binary must fail' >&2; exit 1
fi
grep -q 'Исполняемый файл не найден:' "$TMP/err"
grep -q 'scripts/application/build.sh' "$TMP/err"
printf 'PASS: missing binary has actionable diagnostic\n'
cat > "$ROOT/target/release/event-camera" <<'BIN'
#!/usr/bin/env bash
printf 'ARGS:%s\n' "$*"
BIN
chmod +x "$ROOT/target/release/event-camera"
output=$(cd "$ROOT" && scripts/application/run.sh --validate --source screen)
[[ "$output" == 'ARGS:--validate --source screen' ]]
printf 'PASS: run forwards CLI arguments\n'
