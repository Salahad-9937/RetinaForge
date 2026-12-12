#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
if [[ ! -x target/release/event-camera ]]; then
  echo "Сначала собери проект: ./scripts/build.sh" >&2
  exit 1
fi
exec ./target/release/event-camera "$@"
