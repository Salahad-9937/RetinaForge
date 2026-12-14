#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
"$ROOT/scripts/tests/application/run-all.sh"
"$ROOT/scripts/tests/ci/run-all.sh"
"$ROOT/scripts/tests/engineering/run-all.sh"
