#!/bin/bash
# The tests of TerminalInput with the real SwiftTerm, optimised, on a simulator. Linux runs them without it.
# terminal.sh SIMULATOR WORK
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)
cd "$scripts/../Packages/TerminalInput"
xcodebuild -scheme TerminalInput -configuration Release -destination "platform=iOS Simulator,id=$1" \
    -derivedDataPath "$2/TerminalData" -jobs 2 -skipPackagePluginValidation ENABLE_TESTABILITY=YES \
    -resultBundlePath "$2/terminal.xcresult" test
# A scheme that runs nothing also ends in success: the result has to show that tests ran.
xcrun xcresulttool get test-results summary --path "$2/terminal.xcresult" --compact |
    python3 -B "$scripts/mac_results.py" executed
