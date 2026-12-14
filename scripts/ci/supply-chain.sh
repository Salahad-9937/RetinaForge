#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="${PEMS_PROJECT_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
WORKFLOWS="$ROOT/.github/workflows"
fail() { printf 'FAIL: %s\n' "$*" >&2; return 1; }
check() {
  local line uses
  shopt -s nullglob
  [[ -d "$WORKFLOWS" ]] || fail "missing .github/workflows" || return
  local files=("$WORKFLOWS"/*.yml "$WORKFLOWS"/*.yaml)
  ((${#files[@]})) || fail "no workflow files" || return
  while IFS= read -r line; do
    uses="${line#*uses:}"; uses="${uses%%#*}"; uses="$(printf '%s' "$uses" | xargs)"
    [[ -z "$uses" ]] && continue
    [[ "$uses" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@[0-9a-f]{40}$ ]] || fail "action is not pinned to a full commit SHA: $line" || return
  done < <(grep -hE '^[[:space:]]*-[[:space:]]*uses:' "${files[@]}" || true)
  grep -q 'contents: read' "$WORKFLOWS/ci.yml" || fail "CI must declare contents: read" || return
  ! grep -Eq '^[[:space:]]+(contents|packages|attestations):[[:space:]]*write' "$WORKFLOWS/ci.yml" || fail "CI must not request write permissions" || return
  grep -q 'persist-credentials: false' "$WORKFLOWS/ci.yml" || fail "CI checkout must not persist credentials" || return
  ! grep -Rq 'pull_request_target:' "$WORKFLOWS" || fail "pull_request_target requires separate security review" || return
  grep -q 'contents: write' "$WORKFLOWS/release.yml" || fail "release job requires contents: write" || return
  grep -q 'id-token: write' "$WORKFLOWS/release.yml" || fail "release job requires id-token: write" || return
  grep -q 'attestations: write' "$WORKFLOWS/release.yml" || fail "release job requires attestations: write" || return
  grep -q 'actions/attest@' "$WORKFLOWS/release.yml" || fail "release must attest artifacts" || return
  grep -q 'scripts/ci/sbom.sh' "$WORKFLOWS/ci.yml" || fail "CI must generate an SBOM" || return
  grep -q 'sbom-path:' "$WORKFLOWS/release.yml" || fail "release must attest SBOM" || return
  for suite in application ci engineering; do
    grep -q "scripts/tests/$suite/run-all.sh" "$WORKFLOWS/ci.yml" || fail "CI must run the $suite script regression suite" || return
    grep -q "scripts/tests/$suite/run-all.sh" "$WORKFLOWS/release.yml" || fail "release must run the $suite script regression suite" || return
  done
  grep -q scripts/tests/engineering/test-resilience.sh "$WORKFLOWS/ci.yml" || fail "CI must run the recovery/resilience integration test separately" || return
  grep -q scripts/tests/engineering/test-resilience.sh "$WORKFLOWS/release.yml" || fail "release must run the recovery/resilience integration test separately" || return
  grep -q 'rustup toolchain install 1.89.0' "$WORKFLOWS/ci.yml" || fail "CI must install the declared Rust toolchain" || return
  grep -q 'rustup toolchain install 1.89.0' "$WORKFLOWS/release.yml" || fail "release must install the declared Rust toolchain" || return
  grep -q 'rust-version = "1.89"' "$ROOT/Cargo.toml" || fail "workspace MSRV must remain Rust 1.89" || return
  grep -q 'channel = "1.89.0"' "$ROOT/rust-toolchain.toml" || fail "project toolchain pin must be Rust 1.89.0" || return
  grep -q 'incompatible-rust-versions = "fallback"' "$ROOT/.cargo/config.toml" || fail "Cargo resolver must prefer MSRV-compatible dependencies" || return
  [[ -x "$ROOT/scripts/tests/run-all.sh" ]] || fail "top-level script regression runner missing" || return
  [[ -x "$ROOT/scripts/tests/application/run-all.sh" && -x "$ROOT/scripts/tests/ci/run-all.sh" && -x "$ROOT/scripts/tests/engineering/run-all.sh" ]] || fail "a responsibility-specific test runner is missing" || return
  ! find "$ROOT/scripts/tests" -maxdepth 1 -type f -name 'test-*.sh' | grep -q . || fail "tests must be grouped by responsibility, not left flat" || return
  ! grep -Rq 'cargo generate-lockfile' "$WORKFLOWS" || fail "workflows should use normal Cargo build resolution" || return
  for workflow in ci.yml release.yml; do
    grep -q 'run: cargo build --workspace' "$WORKFLOWS/$workflow" || fail "$workflow must resolve dependencies with a normal Cargo build before locked checks" || return
    local build_line audit_line
    build_line=$(grep -n 'run: cargo build --workspace' "$WORKFLOWS/$workflow" | head -n1 | cut -d: -f1)
    audit_line=$(grep -n 'cargo --locked audit' "$WORKFLOWS/$workflow" | head -n1 | cut -d: -f1)
    [[ -n "$audit_line" && "$build_line" -lt "$audit_line" ]] || fail "$workflow must resolve Cargo dependencies before locked audit" || return
    for cmd in audit 'deny check' test build clippy; do
      grep -q "cargo --locked $cmd" "$WORKFLOWS/$workflow" || fail "$workflow missing locked cargo $cmd" || return
    done
  done
  [[ -x "$ROOT/scripts/application/build.sh" ]] || fail "application build entrypoint missing" || return
  grep -q 'cargo build --release --workspace' "$ROOT/scripts/application/build.sh" || fail "local build must use Cargo's normal dependency resolution" || return
  ! grep -Eq 'seed-lockfile|git hash-object|raw\.githubusercontent\.com|--locked' "$ROOT/scripts/application/build.sh" || fail "local build must not fetch, synthesize, or lock Cargo.lock before Cargo resolution" || return
  [[ -x "$ROOT/scripts/application/verify.sh" ]] || fail "application verification entrypoint missing" || return
  grep -q 'cargo build --workspace' "$ROOT/scripts/application/verify.sh" || fail "local verification must resolve dependencies before locked checks" || return
  echo "Supply-chain workflow policy: PASS"
}
case "${1:-check}" in check) check ;; *) echo "Usage: $0 [check]" >&2; exit 2 ;; esac
