#!/bin/bash
# Compile once what the Mac jobs test.
#   package.sh FOLDER
# Leaves FOLDER/products.tar.gz, with the test products and the test server, and FOLDER/package.json.
set -euo pipefail
source "$(dirname "$0")/project.sh"
destination=$1
mkdir -p "$destination"
destination=$(cd "$destination" && pwd)
started=$SECONDS
generate
"$ios/Scripts/transport.sh" "$work" test
# The test server's framework has only this Mac's architecture, and a generic destination asks for every one.
"${build[@]}" -configuration Debug -destination 'generic/platform=iOS Simulator' ARCHS="$(uname -m)" build-for-testing
python3 -B "$ios/Scripts/mac_results.py" pack "$work" "$destination" $(( SECONDS - started ))
