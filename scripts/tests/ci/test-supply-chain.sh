#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT
mkdir -p "$TMP/.github/workflows" "$TMP/scripts/application" "$TMP/scripts/ci"
cp "$ROOT/.github/workflows/"*.yml "$TMP/.github/workflows/"
cp "$ROOT/scripts/application/build.sh" "$TMP/scripts/application/build.sh"
cp "$ROOT/scripts/application/verify.sh" "$TMP/scripts/application/verify.sh"
cp "$ROOT/scripts/ci/supply-chain.sh" "$TMP/scripts/ci/supply-chain.sh"
cp "$ROOT/Cargo.toml" "$TMP/Cargo.toml"
cp "$ROOT/rust-toolchain.toml" "$TMP/rust-toolchain.toml"
mkdir -p "$TMP/.cargo"
cp "$ROOT/.cargo/config.toml" "$TMP/.cargo/config.toml"
cp -a "$ROOT/scripts/tests" "$TMP/scripts/tests"
check() {
  local label=$1 expected=$2 actual=pass
  if ! PEMS_PROJECT_ROOT="$TMP" "$TMP/scripts/ci/supply-chain.sh" check >"$TMP/out" 2>&1; then actual=fail; fi
  [[ "$actual" == "$expected" ]] || { printf 'FAIL: %s (expected %s, got %s)\n' "$label" "$expected" "$actual" >&2; cat "$TMP/out" >&2; exit 1; }
  printf 'PASS: %s\n' "$label"
}
check 'clean checkout without Cargo.lock is accepted' pass
sed -i 's#actions/checkout@[0-9a-f]\{40\}#actions/checkout@v4#' "$TMP/.github/workflows/ci.yml"
check 'floating GitHub Action ref rejected' fail
cp "$ROOT/.github/workflows/ci.yml" "$TMP/.github/workflows/ci.yml"
sed -i '/persist-credentials: false/d' "$TMP/.github/workflows/ci.yml"
check 'persisted checkout credentials rejected' fail
cp "$ROOT/.github/workflows/ci.yml" "$TMP/.github/workflows/ci.yml"
sed -i '/cargo --locked audit/d' "$TMP/.github/workflows/ci.yml"
check 'missing dependency vulnerability audit rejected' fail
cp "$ROOT/.github/workflows/ci.yml" "$TMP/.github/workflows/ci.yml"
sed -i '/scripts\/ci\/sbom.sh/d' "$TMP/.github/workflows/ci.yml"
check 'missing SBOM generation rejected' fail
cp "$ROOT/.github/workflows/ci.yml" "$TMP/.github/workflows/ci.yml"
sed -i '/contents: read/a\      packages: write' "$TMP/.github/workflows/ci.yml"
check 'excess CI write permission rejected' fail
cp "$ROOT/.github/workflows/ci.yml" "$TMP/.github/workflows/ci.yml"
sed -i '/run: cargo build --workspace/d' "$TMP/.github/workflows/ci.yml"
check 'missing normal Cargo dependency-resolution step rejected' fail
printf 'Supply-chain regression: 7 checks passed\n'
