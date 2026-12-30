#!/bin/bash
# Second step of test_sheets.py.
set -euo pipefail
binary=$(mktemp)
swiftc "$(dirname "$0")/contact-sheets.swift" -o "$binary"
for results in "$1"/*/; do "$binary" "$results" > "$results/log"; done
"$binary" "$1/asymmetric" partial rest iPad > "$1/partial.log"
grep -qx iPad-connect.mp4 "$1/asymmetric/rest/printed-iPad"
"$binary" "$1/asymmetric-files" partial rest iPad >> "$1/partial.log"
grep -qx iPad-files-retry.mp4 "$1/asymmetric-files/rest/printed-iPad"
rm "$binary"
