#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
TEST_DIR="$ROOT/scripts/tests/application"
"$TEST_DIR/test-cargo-resolution.sh"
"$TEST_DIR/test-run.sh"
