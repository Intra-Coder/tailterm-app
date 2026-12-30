#!/bin/bash
# Shared by check.sh and install.sh. Keep the project, tools and DerivedData
# in one private tree, separate from any project the owner has open.
set -euo pipefail
ios=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d "${TAILTERM_WORK_ROOT:-${TMPDIR:-/tmp}}/tailterm.XXXXXXXX")
# SwiftTerm stamps its version with a build plugin, which every xcodebuild of the project has to accept.
xcode_options=(-skipPackagePluginValidation)
cleanup() {
    local owner failed=false
    # Prova keeps each of its simulators in a folder of its own, so that one that stays does not stop Debug.
    for owner in "$work" "$work"/tailterm.*; do
        [[ -f "$owner/simulator.name" ]] || continue
        python3 "$ios/Scripts/simulator-owner.py" clean "$owner" || failed=true
    done
    if [[ $failed == true ]]; then
        echo "::warning::Simulator cleanup failed, preserving $work for retry" >&2
        return 0
    fi
    # Go keeps the modules it downloads read-only.
    chmod -R u+w "$work" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

generate() {
    local version=2.49.1
    local checksum=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
    xcodebuild -version
    xcrun swift --version
    cd "$work"
    curl -fsSL --retry 3 "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip" -o xcodegen.zip
    echo "$checksum  xcodegen.zip" | shasum -a 256 -c -
    unzip -q xcodegen.zip
    mkdir ios
    cp -R "$ios"/{App,AppTests,UITests,Resources,project.yml} ios/
    ln -s "$ios/Packages" ios/Packages
    ln -s "$ios/../app" app
    cd ios
    "$work/xcodegen/bin/xcodegen" generate --no-env
    plutil -lint Generated/Info.plist
    build=(xcodebuild "${xcode_options[@]}" -project Tailterm.xcodeproj -scheme Tailterm
           -derivedDataPath "$work/DerivedData" -jobs 2)
}
