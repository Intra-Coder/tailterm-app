#!/bin/bash
set -euo pipefail
# No signing account is used by this script.
source "$(dirname "$0")/project.sh"
output=${1:-$(mktemp -d "${TMPDIR:-/tmp}/tailterm-results.XXXXXXXX")}
mkdir -p "$output"
output=$(cd "$output" && pwd)
exec > >(tee "$output/build.log") 2>&1
echo "Results: $output"
if [[ -n ${MAC_RESULTS:-} ]]; then
    MAC_FAMILY="${2:-}" python3 -B "$ios/Scripts/mac_results.py" plan "$output"
else
    python3 -B "$ios/Scripts/ui_selection.py" "$output/ui-classes"
    touch "$output/release" "$output/prova"
fi
selection=$(cat "$output/ui-classes")
env -u FAMILY -u MAC_SCOPE -u MAC_CLASSES -u MAC_PART -u PACKAGE_DIR -u PACKAGE_HASH "$ios/Scripts/test-ci.sh"
python3 "$ios/Scripts/simulator-owner.py" list
families=(iPhone iPad)
shared_clips=(connect files files-retry session)
case ${2:-} in
    iPhone|iPad) families=("$2") ;;
    "") ;;
    *) exit 2 ;;
esac
if [[ ! -e $output/release && ! -e $output/debug && ! -e $output/prova && ! -e $output/terminal &&
      ! -d $output/first && ! -d $output/rest ]]; then exit 0; fi
generate
if [[ -e $output/release ]]; then
    "$ios/Scripts/transport.sh" "$work" product
    python3 -B "$ios/Scripts/prova.py" slice \
        "$ios/Packages/TransportBridge/build/Transport.xcframework/Info.plist" product arm64
    "${build[@]}" -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build \
        2>&1 | tee "$work/ReleaseDevice.log"
    "$ios/Scripts/test-code.sh" "$work/DerivedData/Build/Products/Release-iphoneos/Tailterm.app" absent release
    touch "$output/release-ok"
fi
source "$ios/Scripts/prova.sh"
prova_status=0
run_prova() {
    local step=$1 status message
    shift
    "$@" && return 0
    status=$?
    if (( status > 128 )); then exit "$status"; fi
    if (( !prova_status )); then prova_status=$status; fi
    message="Prova falhou · $step (código $status)"
    echo "::error::$message"
    if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then printf '%s\n' "- $message" >> "$GITHUB_STEP_SUMMARY"; fi
    return "$status"
}
clean() { python3 "$ios/Scripts/simulator-owner.py" clean "${1:-$work}"; }

if [[ -e $output/prova && ${MAC_PART:-1} == 1 ]]; then
    rm -f "$output/prova-ok"
    # The iPhone job owns the shared checks. A local run covers them once as well.
    if [[ ${2:-} != iPad ]]; then
        run_prova "ajustes de aparelho" prova_device_settings || true
    fi
    if run_prova "transporte do simulador" prova_transport; then
        for family in "${families[@]}"; do
            owner=$(mktemp -d "$work/tailterm.XXXXXXXX")
            run_prova "tela e pacote · $family" prova "$family" "$owner" || true
            # A simulator that stays fails the job at the end, and the exit tries it again. Debug still runs.
            if ! run_prova "limpeza do simulador · $family" clean "$owner"; then clean "$owner" || true; fi
        done
        if [[ ${2:-} != iPad ]]; then
            run_prova "ajustes, esquemas e proteção" prova_shared_checks || true
        fi
    fi
    if (( !prova_status )); then touch "$output/prova-ok"; fi
fi
# Test what another job compiled, when it is there and checks out. Otherwise this job compiles, as alone.
package=false
if [[ -n ${PACKAGE_DIR:-} ]] && [[ -d $output/first || -d $output/rest || -e $output/debug ]]; then
    status=0
    python3 -B "$ios/Scripts/mac_results.py" unpack "$PACKAGE_DIR" "$work" "$output" || status=$?
    if (( status == 0 )); then
        package=true
    elif (( status != 1 )); then
        exit "$status"
    fi
fi
# Without a batch of tests, the app is only built for Debug when that check is pending.
app_built=true
if [[ -n ${MAC_RESULTS:-} && ! -d $output/first && ! -d $output/rest ]]; then
    [[ -e $output/debug || -e $output/terminal ]] || exit "$prova_status"
    if [[ $package == false ]]; then
        "$ios/Scripts/transport.sh" "$work" test
        if [[ -e $output/debug ]]; then
            "${build[@]}" -configuration Debug -destination 'generic/platform=iOS Simulator' build
        else
            app_built=false
        fi
    fi
elif [[ $package == false ]]; then
    "$ios/Scripts/transport.sh" "$work" test
fi
# How xcodebuild is asked to run a batch: the project, or the products of the package.
if [[ $package == true ]]; then
    products="$work/package/DerivedData/Build/Products"
    runner=(xcodebuild "${xcode_options[@]}" -xctestrun "$(echo "$products"/*.xctestrun)")
    action=test-without-building
else
    products="$work/DerivedData/Build/Products"
    runner=("${build[@]}" -configuration Debug)
    action=test
fi

# A failure on one device does not hide the other one. It is kept here, and the last line of this script tells it.
failed="" code=0 debug_ready=true
broke() {
    batch_failed=true
    echo "::error::$family: $1"
    [[ " $failed " == *" $family "* ]] || failed="${failed:+$failed }$family"
    (( code )) || code=$2
}
for family in "${families[@]}"; do
    # The tests of TerminalInput run once, on the iPhone: in one job of a divided run.
    terminal=false
    if [[ $family == iPhone && ( -z ${MAC_RESULTS:-} || -e $output/terminal ) ]]; then terminal=true; fi
    if [[ -n ${MAC_RESULTS:-} ]]; then
        [[ $terminal == true || -e $output/first/arguments-$family || -e $output/rest/arguments-$family ]] || continue
        choice=$(cat "$output/device-$family")
    else
        choice=$(xcrun simctl list -j | python3 "$ios/Scripts/simulator.py" "$family")
    fi
    read -r kind runtime <<< "$choice"
    echo "Testing $kind on $runtime"
    name="Tailterm-${work##*.}-$family"
    python3 "$ios/Scripts/simulator-owner.py" reserve "$work" "$name"
    xcrun simctl create "$name" "$kind" "$runtime" > "$work/simulator.udid"
    simulator=$(cat "$work/simulator.udid")
    xcrun simctl bootstatus "$simulator" -b
    # iPad also shows the date. Newer simctl parsers require milliseconds.
    status_bar=(xcrun simctl status_bar "$simulator" override --time)
    battery=(--batteryState charged --batteryLevel 100)
    if [[ $family == iPad ]]; then
        if ! "${status_bar[@]}" 2025-01-15T09:41:00.000-03:00 "${battery[@]}"; then
            echo "::warning::Simulator rejected the date. Check the iPad status bar before sharing media."
            "${status_bar[@]}" 09:41 "${battery[@]}"
        fi
    else
        "${status_bar[@]}" 09:41 "${battery[@]}"
    fi
    # The server ends when this script does, however that happens: only descriptor 9 keeps its input open.
    exec 9>&-
    rm -f "$work/ports"
    exec 9> >(exec "$work/testserver" > "$work/ports")
    for _ in {1..50}; do [[ -s "$work/ports" ]] && break; sleep 0.2; done
    # xcodebuild hands TEST_RUNNER_X to the tests as X.
    TEST_RUNNER_TAILTERM_TEST_PORTS=$(cat "$work/ports")
    [[ -n $TEST_RUNNER_TAILTERM_TEST_PORTS ]] || { echo "The test server did not start" >&2; exit 1; }
    export TEST_RUNNER_TAILTERM_TEST_PORTS
    if [[ $terminal == true ]]; then
        "$ios/Scripts/terminal.sh" "$simulator" "$work" 9>&- && touch "$output/terminal-ok" || {
            status=$?
            if (( status > 128 )); then exit "$status"; fi
            # No class of this device runs, so none can be reused and the next run comes back here.
            broke "the terminal tests ended with status $status" "$status"
            debug_ready=false
            clean || clean
            continue
        }
    fi
    for folder in "$output/first" "$output/rest" "$output"; do
        if [[ $folder == "$output" ]]; then
            [[ -z ${MAC_RESULTS:-} ]] || continue
            args=$output/ui-arguments
            selected=$selection
        else
            args=$folder/arguments-$family
            [[ -e $args ]] || continue
            selected=$(cat "$folder/ui-classes-$family")
        fi
        batch_failed=false
        adjusted_minimum=""
        rm -f "$folder"/{ok,partial,sheets-ok,printed}-"$family"
        bundle="$work/$family-${folder##*/}.xcresult"
        test_command=("${runner[@]}")
        clips=$(cat "$folder/ui-clips-$family")
        if [[ -n $clips ]]; then
            incomplete="$folder/incomplete-recordings-$family"
            rm -f "$incomplete"
            IFS=, read -r -a batch_clips <<< "$clips"
            for clip in "${batch_clips[@]}"; do rm -f "$folder/$clip.mp4"; done
            for clip in "${shared_clips[@]}"; do
                if [[ ,$clips, == *",$clip,"* ]]; then rm -f "$folder/$family-$clip.mp4"; fi
            done
            test_command=(env "TAILTERM_CLIPS=$clips" "TAILTERM_INCOMPLETE_RECORDINGS=$incomplete"
                          python3 -B "$ios/Scripts/record-ipad.py" "$simulator" "$folder" "${runner[@]}")
        fi
        while IFS= read -r arg; do test_command+=("$arg"); done < "$args"
        "${test_command[@]}" -destination "platform=iOS Simulator,id=$simulator" \
            -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
            -parallel-testing-enabled NO -resultBundlePath "$bundle" "$action" 9>&- 2>&1 | tee "$folder/$family.log" 9>&- || {
            status=$?
            # Killed by a signal: someone is cancelling the run.
            if (( status > 128 )); then exit "$status"; fi
            if [[ -n $clips && $status == 1 && -s $incomplete ]]; then
                broke "missing recordings: $(cat "$incomplete")" "$status"
                # xcodebuild passed. Only the media printed for each class can prove it.
                batch_failed=false
                touch "$folder/partial-$family"
            else
                broke "the tests ended with status $status" "$status"
                if [[ -n ${MAC_RESULTS:-} && $status == 65 ]] &&
                    adjusted_minimum=$(python3 -B "$ios/Scripts/mac_results.py" failed-batch "$folder" "$family"); then
                    debug_ready=false
                    batch_failed=false
                    touch "$folder/partial-$family"
                fi
            fi
        }
        if [[ -n $selected ]]; then
            # Both families record these; the recordings share one output directory.
            for clip in "${shared_clips[@]}"; do
                if [[ -f "$folder/$clip.mp4" ]]; then mv "$folder/$clip.mp4" "$folder/$family-$clip.mp4"; fi
            done
            xcrun xcresulttool export attachments --path "$bundle" --output-path "$folder/$family" || {
                status=$?
                if (( status > 128 )); then exit "$status"; fi
                broke "the attachments were not exported" "$status"
            }
            minimum=1
            if [[ -n $adjusted_minimum ]]; then
                minimum=$adjusted_minimum
            elif [[ $selected == all ]]; then
                minimum=33
                if [[ $family == iPad ]]; then minimum=53; fi
            elif [[ -f $folder/minimum-$family ]]; then
                minimum=$(cat "$folder/minimum-$family")
            fi
            images=$(find "$folder/$family" -type f \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.heic' \) | wc -l) || {
                status=$?
                if (( status > 128 )); then exit "$status"; fi
                broke "could not count the screenshots" "$status"
                images=0
            }
            if (( images < minimum )); then
                broke "Expected at least $minimum screenshots for $family, exported $images" 1
            fi
        fi
        if [[ $batch_failed == false ]]; then
            touch "$folder/ok-$family"
        else
            debug_ready=false
        fi
    done
    if ! clean; then
        echo "::warning::Simulator cleanup failed, trying again"
        clean
    fi
done
if [[ -n $failed ]]; then
    # CI prints every batch independently in the always() step.
    if [[ -z ${MAC_RESULTS:-} && -n $selection ]]; then
        xcrun swift "$ios/Scripts/contact-sheets.swift" "$output" partial || echo "::warning::The contact sheets are incomplete"
    fi
    echo "::error::Failed on: $failed"
fi
if [[ $debug_ready == true && $app_built == true ]]; then
    touch "$output/debug-started"
    "$ios/Scripts/test-code.sh" "$products/Debug-iphonesimulator/Tailterm.app" present
    touch "$output/debug-ok"
fi
if (( prova_status )); then exit "$prova_status"; fi
exit "$code"
