#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/project.sh"
python3 -B "$ios/Scripts/prova_network.py" guard
family=$1
choice=$(xcrun simctl list -j | python3 "$ios/Scripts/simulator.py" "$family")
read -r kind runtime <<< "$choice"
name="Tailterm-${work##*.}-$family"
python3 "$ios/Scripts/simulator-owner.py" reserve "$work" "$name"
xcrun simctl create "$name" "$kind" "$runtime" > "$work/simulator.udid"
simulator=$(cat "$work/simulator.udid")
xcrun simctl bootstatus "$simulator" -b
xcrun --sdk iphonesimulator clang -target "$(uname -m)-apple-ios26.0-simulator" \
    "$ios/Scripts/prova_lookup.c" -o "$work/lookup"
python3 -B "$ios/Scripts/prova_network.py" probe "$simulator" "$work/lookup"
