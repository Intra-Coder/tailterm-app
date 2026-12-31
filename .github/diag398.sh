#!/bin/bash
# Directed proof for Item 398 on top of 077b8857: only ConnectionUITests.testChangedIdentityHasNoWayPast,
# on the same iPhone SE 3 / iOS 26.5 simulator, with temporary app markers and filtered device logs.
set -euo pipefail

root=$(pwd)
ios="$root/ios"
out="$root/diag398-out"
mkdir -p "$out"
base=077b8857b3f60e21e37130d16362a8cd102a05b7

git rev-parse HEAD > "$out/commit.txt"
git rev-parse "$base" > "$out/base.txt"
git diff --stat "$base" HEAD > "$out/diff-stat.txt"
git diff --name-only "$base" HEAD > "$out/diff-files.txt"
xcodebuild -version > "$out/xcode.txt" 2>&1 || true
uname -m > "$out/arch.txt"
date -u "+%Y-%m-%dT%H:%M:%SZ" > "$out/started-utc.txt"

export TAILTERM_WORK_ROOT="$root/diag398-work"
mkdir -p "$TAILTERM_WORK_ROOT"
source ios/Scripts/project.sh
generate
"$ios/Scripts/transport.sh" "$work" test

choice=$(xcrun simctl list -j | python3 "$ios/Scripts/simulator.py" iPhone)
read -r kind runtime <<< "$choice"
printf '%s %s\n' "$kind" "$runtime" > "$out/device-choice.txt"
if [[ $kind != "com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation" || $runtime != *"iOS-26-5"* ]]; then
    echo "Unexpected simulator: $kind $runtime" >&2
    exit 3
fi

name="Tailterm-${work##*.}-iPhone"
python3 "$ios/Scripts/simulator-owner.py" reserve "$work" "$name"
xcrun simctl create "$name" "$kind" "$runtime" > "$work/simulator.udid"
simulator=$(cat "$work/simulator.udid")
echo "$simulator" > "$out/simulator-udid.txt"
xcrun simctl bootstatus "$simulator" -b
xcrun simctl status_bar "$simulator" override --time 09:41 --batteryState charged --batteryLevel 100

cd "$work/ios"
set +e
"${build[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$simulator" \
    build-for-testing 2>&1 | tee "$out/build-for-testing.log"
build_status=${PIPESTATUS[0]}
set -e
echo "$build_status" > "$out/build-status.txt"
if [[ $build_status -ne 0 ]]; then exit "$build_status"; fi

# The server ends with descriptor 9, as in check.sh.
exec 9>&-
rm -f "$work/ports"
exec 9> >(exec "$work/testserver" > "$work/ports")
for _ in {1..50}; do [[ -s "$work/ports" ]] && break; sleep 0.2; done
TEST_RUNNER_TAILTERM_TEST_PORTS=$(cat "$work/ports")
[[ -n $TEST_RUNNER_TAILTERM_TEST_PORTS ]] || { echo "The test server did not start" >&2; exit 1; }
export TEST_RUNNER_TAILTERM_TEST_PORTS

video="$out/run.mp4"
video_log="$out/recordvideo.log"
xcrun simctl io "$simulator" recordVideo --codec=h264 "$video" > "$video_log" 2>&1 &
video_pid=$!
for _ in {1..100}; do grep -q "Recording started" "$video_log" && break; sleep 0.1; done

start_local=$(date "+%Y-%m-%d %H:%M:%S")
start_utc=$(date -u "+%Y-%m-%d %H:%M:%S")
printf '%s\n' "$start_local" > "$out/window-start-local.txt"
printf '%s\n' "$start_utc" > "$out/window-start-utc.txt"

set +e
"${build[@]}" -configuration Debug -destination "platform=iOS Simulator,id=$simulator" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
    -parallel-testing-enabled NO \
    -resultBundlePath "$out/iPhone-diag.xcresult" \
    -only-testing:TailtermUITests/ConnectionUITests/testChangedIdentityHasNoWayPast \
    test-without-building 2>&1 | tee "$out/test.log"
test_status=${PIPESTATUS[0]}
set -e
echo "$test_status" > "$out/test-status.txt"

end_local=$(date "+%Y-%m-%d %H:%M:%S")
end_utc=$(date -u "+%Y-%m-%d %H:%M:%S")
printf '%s\n' "$end_local" > "$out/window-end-local.txt"
printf '%s\n' "$end_utc" > "$out/window-end-utc.txt"

if [[ -n ${video_pid:-} ]]; then
    kill -INT "$video_pid" 2>/dev/null || true
    for _ in {1..100}; do kill -0 "$video_pid" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$video_pid" 2>/dev/null; then kill -TERM "$video_pid" 2>/dev/null || true; fi
    wait "$video_pid" 2>/dev/null || true
fi

xcrun xcresulttool export attachments --path "$out/iPhone-diag.xcresult" \
    --output-path "$out/attachments" > "$out/attachments-export.log" 2>&1 || true

xcrun simctl spawn "$simulator" log show --style compact --info --debug \
    --start "$start_local" --end "$end_local" \
    --predicate 'subsystem == "tech.intrador.tailterm.diag398"' \
    > "$out/diag-app.log" 2> "$out/log-show-app.err" || true
if [[ ! -s $out/diag-app.log ]]; then
    xcrun simctl spawn "$simulator" log show --style compact --info --debug --last 3m \
        --predicate 'subsystem == "tech.intrador.tailterm.diag398"' \
        > "$out/diag-app.log" 2>> "$out/log-show-app.err" || true
fi

xcrun simctl spawn "$simulator" log show --style compact --info --debug \
    --start "$start_local" --end "$end_local" \
    --predicate '(process == "backboardd" OR subsystem BEGINSWITH "com.apple.IOHID")' \
    > "$out/backboardd-raw.log" 2> "$out/log-show-backboardd.err" || true
if [[ ! -s $out/backboardd-raw.log ]]; then
    xcrun simctl spawn "$simulator" log show --style compact --info --debug --last 3m \
        --predicate '(process == "backboardd" OR subsystem BEGINSWITH "com.apple.IOHID")' \
        > "$out/backboardd-raw.log" 2>> "$out/log-show-backboardd.err" || true
fi
if [[ -s $out/backboardd-raw.log ]]; then
    grep -aiE 'HID|hid|digitizer|Recap|recap|touch|Touch|contact|Contact|cancel|Cancel|sender|Sender|skip|Skip|pathIndex|path index|Service added|unknown|disappear|unsupported' \
        "$out/backboardd-raw.log" | head -n 3000 > "$out/backboardd-iohid.log" || true
    wc -l < "$out/backboardd-raw.log" > "$out/backboardd-raw-lines.txt"
    rm -f "$out/backboardd-raw.log"
else
    : > "$out/backboardd-iohid.log"
fi

echo "DIAG398 summary:"
echo "device: $kind $runtime"
echo "test status: $test_status"
echo "app markers:"
cat "$out/diag-app.log" || true
echo "backboardd/IOHID relevant lines: $(wc -l < "$out/backboardd-iohid.log")"
grep -aiE 'backboardd|IOHID|Recap|digitizer|DIAG398' "$out/backboardd-iohid.log" | head -n 60 || true

if grep -RIlE 'gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|Authorization: Bearer|GITHUB_TOKEN=' "$out" >/dev/null 2>&1; then
    echo "Potential credential in evidence; refusing to keep it" >&2
    exit 4
fi

exit "$test_status"
