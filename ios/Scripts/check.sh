#!/bin/bash
set -euo pipefail
# No signing account is used by this script.
source "$(dirname "$0")/project.sh"
output=${1:-$(mktemp -d "${TMPDIR:-/tmp}/tailterm-results.XXXXXXXX")}
mkdir -p "$output"
output=$(cd "$output" && pwd)
exec > >(tee "$output/build.log") 2>&1
echo "Results: $output"
python3 -B "$ios/Scripts/ui_selection.py" "$output/ui-classes"
selection=$(cat "$output/ui-classes")
"$ios/Scripts/test-ci.sh"
python3 "$ios/Scripts/simulator-owner.py" list
generate
"$ios/Scripts/transport.sh" "$work" product
"${build[@]}" -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
"$ios/Scripts/test-code.sh" "$work/DerivedData/Build/Products/Release-iphoneos/Tailterm.app" absent
"$ios/Scripts/transport.sh" "$work" test

# Verify the built Release binary, including accidental test-source membership.
release="$work/DerivedData/Build/Products/Release-iphoneos/Tailterm.app/Tailterm"
python3 - "$release" <<'PYTHON'
from pathlib import Path
import sys
binary = Path(sys.argv[1]).read_bytes()
if b"tech.intrador.tailterm.device" not in binary:
    sys.exit("Device Keychain service missing in Release")
for marker in [b"TrustMemory", b"InMemoryTrustStorage", b"DiskTrustFixture", b"TAILTERM_PROTECTION_TEST", b"test.tailterm."]:
    if marker in binary:
        sys.exit("Unexpected test storage in Release")
print("Release contains the device Keychain service and no test storage")
PYTHON

families=(iPhone iPad)
case ${2:-} in
    iPhone|iPad) families=("$2") ;;
    "") ;;
    *) exit 2 ;;
esac
for family in "${families[@]}"; do
    choice=$(xcrun simctl list -j | python3 "$ios/Scripts/simulator.py" "$family")
    read -r kind runtime <<< "$choice"
    echo "Testing $kind on $runtime"
    name="Tailterm-${work##*.}-$family"
    python3 "$ios/Scripts/simulator-owner.py" reserve "$work" "$name"
    xcrun simctl create "$name" "$kind" "$runtime" > "$work/simulator.udid"
    simulator=$(cat "$work/simulator.udid")
    xcrun simctl bootstatus "$simulator" -b
    xcrun simctl status_bar "$simulator" override --time 09:41 --batteryState charged --batteryLevel 100
    bundle="$work/$family.xcresult"
    # The server ends when this script does, however that happens: only descriptor 9 keeps its input open.
    exec 9>&-
    rm -f "$work/ports"
    exec 9> >(exec "$work/testserver" > "$work/ports")
    for _ in {1..50}; do [[ -s "$work/ports" ]] && break; sleep 0.2; done
    # xcodebuild hands TEST_RUNNER_X to the tests as X.
    TEST_RUNNER_TAILTERM_TEST_PORTS=$(cat "$work/ports")
    [[ -n $TEST_RUNNER_TAILTERM_TEST_PORTS ]] || { echo "The test server did not start" >&2; exit 1; }
    export TEST_RUNNER_TAILTERM_TEST_PORTS
    test_command=("${build[@]}")
    clips=$(cat "$output/ui-clips-$family")
    if [[ -n $clips ]]; then
        test_command=(env "TAILTERM_CLIPS=$clips" python3 -B "$ios/Scripts/record-ipad.py" "$simulator" "$output" "${build[@]}")
    fi
    while IFS= read -r arg; do test_command+=("$arg"); done < "$output/ui-arguments"
    "${test_command[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$simulator" \
        -parallel-testing-enabled NO -resultBundlePath "$bundle" test 9>&-
    if [[ -z $selection ]]; then
        python3 "$ios/Scripts/simulator-owner.py" clean "$work"
        continue
    fi
    # Both families record this one.
    if [[ -f "$output/connect.mp4" ]]; then mv "$output/connect.mp4" "$output/$family-connect.mp4"; fi
    xcrun xcresulttool export attachments --path "$bundle" --output-path "$output/$family"
    minimum=29
    if [[ $family == iPad ]]; then minimum=51; fi
    images=$(find "$output/$family" -type f \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.heic' \) | wc -l)
    if [[ $selection == all ]] && (( images < minimum )); then
        echo "Expected at least $minimum screenshots for $family, exported $images" >&2
        exit 1
    fi
    python3 "$ios/Scripts/simulator-owner.py" clean "$work"
done
"$ios/Scripts/test-code.sh" "$work/DerivedData/Build/Products/Debug-iphonesimulator/Tailterm.app" present
