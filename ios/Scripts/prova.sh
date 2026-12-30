# Sourced by check.sh after generating the project, before building Debug.
prova() {
    local framework="$ios/Packages/TransportBridge/build/Transport.xcframework/Info.plist"
    local status=0 family choice kind runtime name simulator app log
    local -a prova_build=(xcodebuild -project Tailterm.xcodeproj -scheme TailtermProva
                          -derivedDataPath "$work/DerivedData" -jobs 2)
    "$ios/Scripts/transport.sh" "$work" simulator
    python3 -B "$ios/Scripts/prova.py" slice "$framework" simulator "$(uname -m)"
    python3 -B "$ios/Scripts/prova.py" schemes Tailterm.xcodeproj/xcshareddata/xcschemes

    # Compare both configurations on one SDK. Independently check the actual
    # device settings for the protection compilation and the framework slices.
    "${build[@]}" -configuration Release -destination 'generic/platform=iOS Simulator' \
        -showBuildSettings -json > "$work/ReleaseSimulator.json"
    "${prova_build[@]}" -configuration Prova -destination 'generic/platform=iOS Simulator' \
        -showBuildSettings -json > "$work/Prova.json"
    python3 -B "$ios/Scripts/prova.py" compare "$work/ReleaseSimulator.json" "$work/Prova.json"
    "${build[@]}" -configuration Debug -destination 'generic/platform=iOS' \
        -showBuildSettings -json > "$work/DebugDevice.json"
    "${build[@]}" -configuration Release -destination 'generic/platform=iOS' \
        -showBuildSettings -json > "$work/ReleaseDevice.json"
    python3 -B "$ios/Scripts/prova.py" protection "$work" \
        "$work/DebugDevice.json" "$work/ReleaseDevice.json" "$work/Prova.json"

    for family in "$@"; do
        if [[ -n ${MAC_RESULTS:-} ]]; then
            choice=$(cat "$output/device-$family")
        else
            choice=$(xcrun simctl list -j | python3 "$ios/Scripts/simulator.py" "$family")
        fi
        read -r kind runtime <<< "$choice"
        name="Tailterm-${work##*.}-$family"
        python3 "$ios/Scripts/simulator-owner.py" reserve "$work" "$name"
        xcrun simctl create "$name" "$kind" "$runtime" > "$work/simulator.udid"
        simulator=$(cat "$work/simulator.udid")
        xcrun simctl bootstatus "$simulator" -b
        log="$output/prova-$family.log"
        "${prova_build[@]}" -configuration Prova -destination "platform=iOS Simulator,id=$simulator" \
            -parallel-testing-enabled NO test 2>&1 | tee "$log" || {
            status=$?
            if (( status > 128 )); then return "$status"; fi
        }
        if ! grep -Eq "^Test Case '-\[TailtermProvaUITests\.ProvaUITests testManualMachineSurvivesRelaunch\]' passed " "$log"; then
            echo "::error::$family: Prova must pass the manual Machine relaunch test"
            if (( !status )); then status=1; fi
        fi
        python3 "$ios/Scripts/simulator-owner.py" clean "$work"
    done
    app="$work/DerivedData/Build/Products/Prova-iphonesimulator/Tailterm.app"
    "$ios/Scripts/test-code.sh" "$app" absent
    return "$status"
}
