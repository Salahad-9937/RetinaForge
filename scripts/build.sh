#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
if ! command -v cargo >/dev/null 2>&1; then
  echo "Cargo не найден. Сначала выполни ./scripts/install-deps.sh" >&2
  exit 1
fi
cargo build --release --workspace
printf '\nБинарный файл: %s/target/release/event-camera\n' "$ROOT"
