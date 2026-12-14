#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUTPUT="${1:-$ROOT/dist/retinaforge.spdx.json}"
cd "$ROOT"
command -v cargo >/dev/null 2>&1 || { echo "cargo is required" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 1; }
[[ -f Cargo.lock ]] || { echo "Cargo.lock is missing; run a normal Cargo build first so Cargo can resolve dependencies and create the lockfile" >&2; exit 1; }

mkdir -p "$(dirname "$OUTPUT")"
metadata="$(mktemp)"
trap 'rm -f "$metadata"' EXIT
cargo metadata --format-version 1 --locked > "$metadata"
created="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
namespace="https://spdx.org/spdxdocs/retinaforge-$(sha256sum Cargo.lock | awk '{print $1}')"
jq --arg created "$created" --arg namespace "$namespace" -f "$ROOT/scripts/ci/sbom.jq" "$metadata" > "$OUTPUT"
jq -e '.spdxVersion == "SPDX-2.3" and (.packages | length > 0)' "$OUTPUT" >/dev/null
echo "SBOM written: $OUTPUT"
