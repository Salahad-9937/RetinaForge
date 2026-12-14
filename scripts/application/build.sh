#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
cd "$ROOT"
if ! command -v cargo >/dev/null 2>&1; then
  echo "Cargo не найден. Сначала выполни ./scripts/application/install-deps.sh" >&2
  exit 1
fi
# Cargo resolves dependencies and creates Cargo.lock itself when it is absent.
cargo build --release --workspace
printf '\nБинарный файл: %s/target/release/event-camera\n' "$ROOT"
