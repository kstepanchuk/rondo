#!/bin/bash
# Build the pinned Blood helper. This is only used for the experimental release.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?Usage: build-blood-core.sh /absolute/path/to/rondo-blood-core}"
[[ "$OUT" = /* ]] || { echo 'Output path must be absolute' >&2; exit 2; }
command -v blood >/dev/null || { echo 'Install Blood 0.0.30 from anomalyco/blood first' >&2; exit 2; }
[[ "$(blood --version)" = 'blood 0.0.30 '* ]] || { echo 'Blood 0.0.30 is required' >&2; exit 2; }
mkdir -p "$(dirname "$OUT")"
cd "$ROOT/BloodCore"
blood check
blood test
blood lint
# Use the locked first-party packages; no automatic dependency upgrades.
blood --frozen build -o "$OUT"
"$OUT" --version
codesign --force --options runtime --sign - "$OUT"
