#!/usr/bin/env bash
# Pass the extracted, checksum-verified archive. Only the test executable
# uses the upstream HTML renderer, outside the package.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
source="$here/../../ios/Packages/Preview/Sources/CMarkdown/upstream"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cd "$1"
for tree in src "$source"; do
    clang -O2 -DMD_VERSION_MAJOR=0 -DMD_VERSION_MINOR=6 -DMD_VERSION_RELEASE=0 \
        -Isrc "$tree/md4c.c" "$tree/entity.c" src/md4c-html.c md2html/{md2html,cmdline}.c -o "$scratch/parser"
    for spec in test/spec*.txt test/regressions.txt; do
        python3 test/run-testsuite.py -p "$scratch/parser" -s "$spec"
    done
    python3 test/pathological-tests.py -p "$scratch/parser"
done
