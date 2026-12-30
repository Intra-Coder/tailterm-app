# Sourced by check.sh after generating the project, before building Debug.
prova_app_settings() {
    local config=$1 destination=$2 receipt=$3 scheme=$4
    xcodebuild "${xcode_options[@]}" -project Tailterm.xcodeproj -scheme "$scheme" -derivedDataPath "$work/DerivedData" \
        -configuration "$config" -destination "generic/platform=$destination" \
        -showBuildSettings -json > "$work/$receipt.json"
}

prova_device_settings() {
    if [[ ! -s $work/ReleaseDevice.log ]]; then
        "$ios/Scripts/transport.sh" "$work" product || return
        "${build[@]}" -configuration Release -destination 'generic/platform=iOS' \
            CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$work/ReleaseDevice.log" || return
    fi
    "${build[@]}" -configuration Debug -destination 'generic/platform=iOS' \
        CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$work/DebugDevice.log" || return
    prova_app_settings Debug iOS DebugDevice Tailterm || return
    prova_app_settings Release iOS ReleaseDevice Tailterm
}

prova_shared_checks() {
    local receipt
    python3 -B "$ios/Scripts/prova.py" schemes Tailterm.xcodeproj/xcshareddata/xcschemes || return
    xcodebuild "${xcode_options[@]}" -project Tailterm.xcodeproj -scheme Tailterm -derivedDataPath "$work/ReleaseSimulatorData" \
        -jobs 2 -configuration Release -destination 'generic/platform=iOS Simulator' \
        ARCHS="$(uname -m)" CODE_SIGNING_ALLOWED=NO build 2>&1 | tee "$work/ReleaseSimulator.log" || return
    prova_app_settings Release 'iOS Simulator' ReleaseSimulator Tailterm || return
    prova_app_settings Prova 'iOS Simulator' Prova TailtermProva || return
    # Scheme settings can omit dependencies. SwiftDriver invocations capture
    # the app and each Swift module with its actual compilation conditions.
    for receipt in ReleaseDevice DebugDevice ReleaseSimulator; do
        python3 -B "$ios/Scripts/prova.py" compiler-settings "$work/$receipt.log" > "$work/$receipt.swift.json" || return
    done
    python3 -B "$ios/Scripts/prova.py" compiler-settings "$output/prova-iPhone.log" > "$work/Prova.swift.json" || return
    python3 -B "$ios/Scripts/prova.py" compare "$work" || return
    python3 -B "$ios/Scripts/prova.py" protection "$work"
}

prova_transport() {
    "$ios/Scripts/transport.sh" "$work" simulator || return
    python3 -B "$ios/Scripts/prova.py" slice \
        "$ios/Packages/TransportBridge/build/Transport.xcframework/Info.plist" simulator "$(uname -m)"
}

prova() {
    python3 -B "$ios/Scripts/prova_network.py" guard || return
    local family=$1 owner=$2 choice kind runtime log app first
    local -a prova_build=(xcodebuild "${xcode_options[@]}" -project Tailterm.xcodeproj -scheme TailtermProva
                          -derivedDataPath "$work/DerivedData" -jobs 2)
    if [[ -n ${MAC_RESULTS:-} ]]; then
        choice=$(cat "$output/device-$family") || return
    else
        choice=$(xcrun simctl list -j | python3 "$ios/Scripts/simulator.py" "$family") || return
    fi
    read -r kind runtime <<< "$choice" || return
    log="$output/prova-$family.log"
    : > "$log" || return
    # Keep the second reservation with check.sh. The exit trap also owns the first
    # if its test or cleanup fails before the second simulator can start.
    first=$(mktemp -d "$work/tailterm.XXXXXXXX") || return
    prova_screen "$first" testSearchAndTerminal_P013 || return
    clean "$first" || return
    prova_screen "$owner" testManualMachineSurvivesRelaunch || return
    app="$work/DerivedData/Build/Products/Prova-iphonesimulator/Tailterm.app"
    "$ios/Scripts/test-code.sh" "$app" absent
}

prova_screen() {
    local owner=$1 method=$2 name simulator
    name="Tailterm-${owner##*.}-$family"
    python3 "$ios/Scripts/simulator-owner.py" reserve "$owner" "$name" || return
    xcrun simctl create "$name" "$kind" "$runtime" > "$owner/simulator.udid" || return
    simulator=$(cat "$owner/simulator.udid") || return
    xcrun simctl bootstatus "$simulator" -b || return
    python3 -B "$ios/Scripts/prova_network.py" test "$work/testserver" \
        "${prova_build[@]}" -configuration Prova -destination "platform=iOS Simulator,id=$simulator" \
        -only-testing:TailtermProvaUITests/ProvaUITests/$method \
        -parallel-testing-enabled NO test 2>&1 | tee -a "$log" || return
    if ! grep -Eq "^Test Case '-\[TailtermProvaUITests\.ProvaUITests $method\]' passed " "$log"; then
        echo "::error::$family: Prova must pass $method"
        return 1
    fi
}
