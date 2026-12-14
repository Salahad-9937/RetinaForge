#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
TEST_DIR="$ROOT/scripts/tests/engineering"
for test in \
  test-project.sh \
  test-pems.sh \
  test-impact.sh \
  test-audit.sh \
  test-flow.sh \
  test-policy.sh; do
  "$TEST_DIR/$test"
done
