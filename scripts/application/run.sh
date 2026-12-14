#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
BINARY="$ROOT/target/release/event-camera"
if [[ ! -x "$BINARY" ]]; then
  printf 'Исполняемый файл не найден: %s\n' "$BINARY" >&2
  printf 'Сначала выполни ./scripts/application/build.sh и проверь успешное завершение сборки.\n' >&2
  exit 1
fi
printf 'Запуск RetinaForge: %s\n' "$BINARY" >&2
exec "$BINARY" "$@"
