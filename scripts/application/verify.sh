#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
cd "$ROOT"
if ! command -v cargo >/dev/null 2>&1; then
  echo "Cargo не найден. Сначала выполни ./scripts/application/install-deps.sh" >&2
  exit 1
fi
# The first Cargo operation resolves dependencies and creates Cargo.lock when needed.
cargo build --workspace
cargo fmt --all -- --check
cargo --locked clippy --workspace --all-targets -- -D warnings
cargo --locked test --workspace
cargo --locked build --release --workspace
