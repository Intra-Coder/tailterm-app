#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../ios/Packages/Preview/Sources/CMarkdown"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
sha256sum --check SHA256SUMS
cp -r upstream "$scratch"
patch --reverse --batch --fuzz=0 --directory="$scratch" -p0 < preview.patch
grep -E '^[0-9a-f]{64}  upstream/' ORIGIN > "$scratch/expected"
test "$(wc -l < "$scratch/expected")" = 5
(cd "$scratch" && sha256sum --check expected)
