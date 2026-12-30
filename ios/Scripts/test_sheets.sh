#!/bin/bash
# Second step of test_sheets.py.
set -euo pipefail
binary=$(mktemp)
swiftc "$(dirname "$0")/contact-sheets.swift" -o "$binary"
for results in "$1"/*/; do "$binary" "$results" > "$results/log"; done
rm "$binary"
