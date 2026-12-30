#!/bin/bash
# The tests of TerminalInput with the real SwiftTerm, optimised, on a simulator. Linux runs them without it.
# terminal.sh SIMULATOR WORK
set -euo pipefail
cd "$(dirname "$0")/../Packages/TerminalInput"
xcodebuild -scheme TerminalInput -configuration Release -destination "platform=iOS Simulator,id=$1" \
    -derivedDataPath "$2/TerminalData" -jobs 2 -skipPackagePluginValidation ENABLE_TESTABILITY=YES test
