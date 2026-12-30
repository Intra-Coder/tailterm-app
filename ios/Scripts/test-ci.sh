#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# A mark that the doubles no longer carry would find nothing in Release.
grep -qx 'public enum TailtermAccessDoubles {}' ../Packages/Access/Sources/AccessTesting/FakeFiles.swift
python3 -B ../../contracts/App/estados.py --check
python3 -B test_prova.py
# On a clean Mac an xcodebuild that compiles without accepting the build plugin of SwiftTerm fails.
python3 -B - <<'PYTEST'
from pathlib import Path
import re

for script in Path(".").glob("*.sh"):
    for line in script.read_text().replace("\\\n", " ").splitlines():
        if script.name == "test-ci.sh" or line.lstrip().startswith("#"):
            continue
        if re.search(r"\bxcodebuild (?!-version)[-\"]", line):
            assert "-skipPackagePluginValidation" in line or '"${xcode_options[@]}"' in line, f"{script}: {line.strip()}"
PYTEST
diff -u <(printf '%s\n' regular inlineTest annotated) <(
    awk -f directory-tests.awk <<'KT'
    @Test
    fun regular() {}
    @Test fun inlineTest() {}
    @Test
    @Suppress("unused")
    fun annotated() {}
KT
)
inventory='{"runtimes":[
  {"identifier":"x.SimRuntime.iOS-18-6","isAvailable":true,"version":"18.6"},
  {"identifier":"x.SimRuntime.iOS-27-0","isAvailable":false,"version":"27.0"},
  {"identifier":"x.SimRuntime.iOS-26-1","isAvailable":true,"version":"26.1",
   "supportedDeviceTypes":[{"identifier":"x.SimDeviceType.iPad-Pro-13-inch"}]},
  {"identifier":"x.SimRuntime.iOS-26-0","isAvailable":true,"version":"26.0"}
],"devices":{"x.SimRuntime.iOS-26-0":[{"deviceTypeIdentifier":"x.SimDeviceType.iPhone-17","isAvailable":true}]}}'
[[ $(python3 simulator.py iPhone <<< "$inventory") == 'x.SimDeviceType.iPhone-17 x.SimRuntime.iOS-26-0' ]]
[[ $(python3 simulator.py iPad <<< "$inventory") == 'x.SimDeviceType.iPad-Pro-13-inch x.SimRuntime.iOS-26-1' ]]
if python3 simulator.py iPad <<< '{"runtimes":[]}' 2>/dev/null; then exit 1; fi

# Run the same selection logic used by the Mac. The Linux container has no Git.
python3 -B - <<'PYTEST'
import runpy
import subprocess
from pathlib import Path
import ui_selection
from ui_selection import select, clips, owners, ALL, RECORDINGS, arguments, summary

files = ["ios/UITests/FilesUITests.swift"]
draft = ("pull_request", "true")
def check(expected, event, flag, paths):
    assert select(event, flag, lambda: paths) == expected

check(["FilesUITests"], *draft, files)
check(["ConnectionUITests", "FilesUITests"], *draft, files + ["ios/UITests/ConnectionUITests.swift"])
check(ALL, "pull_request", "false", files)
check(ALL, "push", "true", files)
check([], *draft, [])
check(ALL, "pull_request", "false", [])
check(ALL, "push", "true", [])
# The extension in WorkspaceUITests is private.
check(["WorkspaceUITests"], *draft, ["ios/UITests/WorkspaceUITests.swift"])
check(ALL, *draft, files + ["ios/UITests/TestSignal.swift"])
check(ALL, *draft, files + ["ios/UITests/RenderedContrast.swift"])
check(ALL, *draft, ["ios/UITests/DeletedUITests.swift"])
check(["MachineUITests"], *draft, ["ios/UITests/MachineUITests.swift"])
check(["MachineUITests", "WorkspaceUITests"], *draft, ["ios/UITests/WorkspaceUITests.swift", "ios/UITests/MachineUITests.swift"])
# MachineUITests calls the extension declared next to ListStateUITests.
check(ALL, *draft, ["ios/UITests/ListStateUITests.swift"])
check(ALL, *draft, files + ["ios/UITests/RenderedContrast.swift"])
def broken():
    raise subprocess.CalledProcessError(1, ["git", "diff"])
assert select(*draft, broken) == ALL
assert arguments(["FilesUITests"]) == ["-only-testing:TailtermTests", "-only-testing:TailtermUITests/FilesUITests"]
assert arguments(ALL) == []
assert arguments([]) == ["-only-testing:TailtermTests"]
assert "seleção parcial" in summary([])
assert "seleção parcial" in summary(["FilesUITests"])
assert all(name in summary(["FilesUITests"]) for name in ALL if name != "FilesUITests")
assert "seleção parcial" not in summary(ALL)

recorded = {
    "iPhone": ["add", "connect", "files", "files-retry", "session", "reset", "unmark", "remove"],
    "iPad": ["navigation", "keys", "seeds", "connect", "files", "files-retry", "session", "windows", "taken"],
}
by_class = {
    "MachineUITests": {"iPhone": ["add"], "iPad": ["keys", "seeds"]},
    "WorkspaceUITests": {"iPhone": [], "iPad": ["navigation"]},
    "ListStateUITests": {"iPhone": [], "iPad": []},
    "ManualNoticeUITests": {"iPhone": [], "iPad": []},
    "PreferenceFailureUITests": {"iPhone": [], "iPad": []},
    "ProtectionUITests": {"iPhone": ["reset"], "iPad": []},
    "ConnectionUITests": {"iPhone": ["connect"], "iPad": ["connect"]},
    "FilesUITests": {"iPhone": ["files", "files-retry"], "iPad": ["files", "files-retry"]},
    "SessionUITests": {"iPhone": ["session"], "iPad": ["session"]},
    "WorkspaceWindowUITests": {"iPhone": [], "iPad": ["windows", "taken"]},
    "HomonymUITests": {"iPhone": [], "iPad": []},
    "RemovalUITests": {"iPhone": ["unmark", "remove"], "iPad": []},
}
media = runpy.run_path("extract-sheets.py")
assert set(by_class) <= set(ALL) and set(by_class) <= set(media["BY_CLASS"])
for family, names in recorded.items():
    assert clips(ALL, family) == names
    assert clips([], family) == []
    for name in by_class:
        assert clips([name], family) == by_class[name][family], (name, family)
# A clip that both families record carries the family in its file name.
for name in by_class:
    movies = {(family + "-" if all(clip in names for names in RECORDINGS.values()) else "") + clip + ".mp4"
              for family in RECORDINGS for clip in clips([name], family)}
    assert movies == {item for item in media["BY_CLASS"][name] if item.endswith(".mp4")}, name
# A capture that either list omits never leaves the Mac.
shots = set(ui_selection.re.findall(r'shot\("([\w-]+)"\)', (Path("../UITests") / "FilesUITests.swift").read_text()))
listed = {item.split("-files-", 1)[1][:-4] for item in media["BY_CLASS"]["FilesUITests"]
          if item.endswith(".png") and "-gallery-" not in item}
assert shots == listed, sorted(shots ^ listed)
sheets = Path("contact-sheets.swift").read_text()
assert all(f'"{name}"' in sheets or f'"files-{name}"' in sheets for name in listed)
known = {clip for names in RECORDINGS.values() for clip in names}
found = set().union(*(ui_selection.marked(text) for text in ui_selection.TEXT.values()))
assert known <= found
parameter = '''func mark(_ phase: String, clip: String = "files") { "tailterm-" + clip + "-" + phase }
mark("start"); mark("start", clip: "files-retry"); shot("add"); write("tailterm-failed")'''
assert ui_selection.marked(parameter) == {"files", "files-retry"}
assert ui_selection.marked('mark("start", clip: computed); "tailterm-" + clip') == set()
for clip, count in [("navigation", 0), ("add", 2)]:
    # A clip nobody marks, or that two files mark, cannot restrict the run.
    original = dict(ui_selection.TEXT)
    for path in owners(clip):
        ui_selection.TEXT[path] = original[path].replace('clip: String = "navigation"', 'clip: String = computed')
    if count == 2:
        ui_selection.TEXT["ios/UITests/WorkspaceUITests.swift"] += '"add-start"'
    assert len(owners(clip)) == count
    check(ALL, *draft, ["ios/UITests/MachineUITests.swift"])
    check([], *draft, [])
    ui_selection.TEXT.clear()
    ui_selection.TEXT.update(original)
for name in by_class:
    try:
        media["extract"](["log TAILTERM-UI " + name])
    except ValueError as error:
        assert str(error) == f"Missing sheets: {sorted(media['BY_CLASS'][name] | media['HOSTED'])}"
    else:
        raise AssertionError("Accepted a log without media")
print("Draft, ready, main, shared support, missing classes and diff failure passed")
PYTEST

sandbox=$(mktemp -d "${TMPDIR:-/tmp}/tailterm-test.XXXXXXXX")
trap 'rm -rf -- "$sandbox"' EXIT
test_clip_markers() {
    cat > "$sandbox/main.swift" <<'SWIFT'
import Foundation

try ClipRecording.mark(
    CommandLine.arguments[1],
    directory: URL(fileURLWithPath: CommandLine.arguments[2]),
    startTimeout: Double(CommandLine.arguments[3])!
)
SWIFT
    "$@" -swift-version 6 ../UITests/ClipRecording.swift "$sandbox/main.swift" -o "$sandbox/clip-markers"
    python3 -B - "$sandbox" <<'PYTEST'
import os
from pathlib import Path
import subprocess
import sys
import time

root = Path(sys.argv[1])
for case in ("inactive", "unselected", "ready", "unavailable", "timeout", "stop"):
    directory = root / case
    directory.mkdir()
    env = dict(os.environ)
    env.pop("TAILTERM_CLIPS", None)
    if case != "inactive":
        env["TAILTERM_CLIPS"] = "connect" if case == "unselected" else "add"
    phase = "stop" if case == "stop" else "start"
    wait = "0.2" if case == "timeout" else "10"
    with subprocess.Popen([root / "clip-markers", "add-" + phase, directory, wait], env=env) as test:
        try:
            if case in ("ready", "unavailable"):
                deadline = time.monotonic() + 8
                while not (directory / "tailterm-add-start").is_file():
                    assert test.poll() is None and time.monotonic() < deadline, case
                    time.sleep(0.02)
                (directory / f"tailterm-add-{case}").touch()
            assert test.wait(timeout=12) == 0, case
        finally:
            if test.poll() is None:
                test.kill()
    expected = {
        "ready": {"tailterm-add-start", "tailterm-add-ready"},
        "unavailable": {"tailterm-add-start", "tailterm-add-unavailable"},
        "timeout": {"tailterm-add-start", "tailterm-add-unavailable"},
        "stop": {"tailterm-add-stop"},
    }
    assert {file.name for file in directory.iterdir()} == expected.get(case, set()), case
print("Clip marker wait, timeout and inactive recordings passed")
PYTEST
}

test_sheet_drag() {
    mkdir "$sandbox/drag"
    cat > "$sandbox/drag/main.swift" <<'SWIFT'
import Foundation

// The Options of a long name on a small phone, above the keyboard: the row of one switch covers every usual start.
let viewport = CGRect(x: 0, y: 30, width: 375, height: 421)
let row = CGRect(x: 16, y: 188, width: 343, height: 280)
let found = sheetDrag(in: viewport, avoiding: [row], down: true)!
precondition(found.start.y < 183 && found.start.y - found.end.y >= 40 && found.end.y == 38, "\(found)")
// With nothing in the way, the long drag.
let free = sheetDrag(in: viewport, avoiding: [], down: true)!
precondition(free.start.y > 370 && free.end.y == 38, "\(free)")
// With no room between the controls, the margin.
for down in [true, false] {
    let margin = sheetDrag(in: viewport, avoiding: [viewport.insetBy(dx: 16, dy: 0)], down: down)!
    precondition(margin.start.x < 16 && margin.start.x == margin.end.x, "\(margin)")
}
precondition(sheetDrag(in: CGRect(x: 0, y: 0, width: 375, height: 90), avoiding: [], down: true) == nil)
print("Sheet drag passed")
SWIFT
    "$@" -swift-version 6 ../UITests/SheetDrag.swift "$sandbox/drag/main.swift" -o "$sandbox/drag/check"
    "$sandbox/drag/check"
}

# The Options and the seeds focus a field by themselves. The UI tests only run on a Mac: this keeps, on any system,
# the wait for that keyboard before a test scrolls the sheet.
test_sheet_keyboard_wait() {
    sed -n '/func waitForFocused(/,/^    }/p' ../UITests/SheetScroll.swift | grep -q 'keyboards\.firstMatch\.waitForExistence'
    grep -q 'app\.waitForFocused(field, within: 5)' ../UITests/PreferenceFailureUITests.swift
    if grep -n 'textFields\["login-user"\]\.firstMatch\.waitForExistence' ../UITests/RemovalUITests.swift; then
        echo "Wait for the Options with waitForFocused, which also waits for the keyboard." >&2
        return 1
    fi
}

test_sheet_keyboard_wait
# Run the real check and EXIT trap in isolation. No Apple tools, network or signing.
if [[ $(uname) != Linux ]]; then
    # Linux runs this script without AppKit, see test_sheets.py.
    xcrun swiftc -typecheck contact-sheets.swift
    test_clip_markers xcrun swiftc
    test_sheet_drag xcrun swiftc
    exit 0
fi
if command -v swiftc >/dev/null; then
    test_clip_markers swiftc
    test_sheet_drag swiftc
fi
mkdir -p "$sandbox/bin" "$sandbox/ios/Scripts"
cp ./*.sh ./*.py "$sandbox/ios/Scripts/"
cp -R ../{UITests,AppTests,App} "$sandbox/ios/"
for manifest in ../Packages/*/Package.swift ../Packages/Drafts/Tests/DraftsTests/PlatformTests.swift; do
    mkdir -p "$sandbox/ios/$(dirname "${manifest#../}")"
    cp "$manifest" "$sandbox/ios/${manifest#../}"
done
cd "$sandbox/ios/Scripts"
printf '#!/bin/bash\nexit 0\n' > test-ci.sh
mv test-code.sh test-code-real.sh
cat > test-code.sh <<'SH'
#!/bin/bash
if [[ $2 == absent ]]; then exec "$(dirname "$0")/test-code-real.sh" "$@"; fi
SH
chmod +x test-code.sh
# Record Prova's phases without invoking Apple tools in the Debug server scenarios.
cat > prova.sh <<'SH'
prova_device_settings() { echo device-settings >> "$TAILTERM_WORK_ROOT/prova"; }
prova_shared_checks() { echo shared-checks >> "$TAILTERM_WORK_ROOT/prova"; }
prova_transport() { return 0; }
prova() {
    echo "$1" >> "$TAILTERM_WORK_ROOT/prova"
    if [[ $scenario == prova-failure && $1 == iPhone ]]; then return 67; fi
    # A reservation that cleanup refuses, as when the simulator of Prova cannot be deleted.
    if [[ $scenario == prova-cleanup && $1 == iPhone ]]; then echo stuck > "$2/simulator.name"; fi
}
SH
printf 'raise SystemExit(0)\n' > prova.py
printf '#!/bin/bash\necho "$1" >> "$TAILTERM_WORK_ROOT/terminal"\nif [[ $scenario == terminal-iPhone ]]; then exit 65; fi\n' > terminal.sh
cat > transport.sh <<'SH'
#!/bin/bash
[[ $2 == test ]] || exit 0
printf '#!/bin/bash\necho $$ >> "$TAILTERM_WORK_ROOT/servers"\necho "{}"\nexec cat > /dev/null\n' > "$1/testserver"
chmod +x "$1/testserver"
SH
cat >> project.sh <<'SH'
generate() {
    export check_pid=$$ work
    cd "$work"
    build=(xcodebuild)
}
SH
export PATH="$sandbox/bin:$PATH" TAILTERM_WORK_ROOT="$sandbox/job"
export phone=11111111-1111-4111-8111-111111111111 pad=22222222-2222-4222-8222-222222222222
export inventory session_methods="$sandbox/session-methods"
python3 -B - <<'PYTEST' > "$session_methods"
from pathlib import Path
from mac_results import methods, source

path = source("SessionUITests")
print(*methods({path: Path("..", "..", path).read_bytes()})["SessionUITests"], sep="\n")
PYTEST
unset GITHUB_STEP_SUMMARY UI_DRAFT MAC_RESULTS
cat > "$sandbox/bin/xcodebuild" <<'SH'
#!/bin/bash
if [[ $1 == -version ]]; then echo Xcode; exit 0; fi
if [[ ${!#} != test && ${!#} != test-without-building ]]; then
    app="$work/DerivedData/Build/Products/Release-iphoneos/Tailterm.app"
    mkdir -p "$app"
    printf '%s\n' tech.intrador.tailterm.device tailterm.local/transport.NewConnection TransportDialer > "$app/Tailterm"
    if [[ $scenario == testStorage-* ]]; then printf %s "${scenario#testStorage-}" >> "$app/Tailterm"; fi
    exit 0
fi
if [[ -e /proc/$$/fd/9 ]]; then echo "xcodebuild would keep the test server alive" >&2; exit 3; fi
family=iPhone
if [[ " $* " == *"id=$pad "* ]]; then family=iPad; fi
runs=""
for arg in "$@"; do
    case $arg in -only-testing:*) runs+=" ${arg#-only-testing:}" ;; esac
done
echo "$family${runs:- all} | ${TAILTERM_CLIPS:-direct}" >> "$TAILTERM_WORK_ROOT/tests"
printf '%s\n' "$*" >> "$TAILTERM_WORK_ROOT/invocations"
case "$scenario" in
    ci-recordings|ci-session-recording|ci-stale-session) ;;
    ci-video)
        echo "Test Suite 'MachineUITests' started at 12."
        echo "Test Case '-[TailtermUITests.MachineUITests testMachinePreferencesSurviveRelaunch]' passed (0.2 seconds)."
        echo "Test Suite 'MachineUITests' passed at 12."
        exit 0 ;;
    ci-*)
        echo "Test Suite 'ManualNoticeUITests' started at 12."
        echo "Test Case '-[TailtermUITests.ManualNoticeUITests testAddingIsOfferedOnlyWhenItWorks]' passed (0.2 seconds)."
        if [[ $scenario != ci-incomplete ]]; then echo "Test Suite 'ManualNoticeUITests' passed at 12."; fi
        if [[ $scenario == ci-class || $scenario == ci-incomplete ]]; then
            echo "Test Suite 'EndedShellTests' started at 12."
            echo "Test Case '-[TailtermTests.EndedShellTests testLateKeyAndTurnDoNotHoldTheConnection]' failed (1 seconds)."
            echo "Test Suite 'EndedShellTests' failed at 12."
            exit 65
        fi
        if [[ $scenario == ci-xcode ]]; then exit 65; fi
        exit 0 ;;
    killed) kill -KILL "$check_pid"; exit ;;
    failure|retry) exit 42 ;;
    cancelled) exit 143 ;;
    fails-"$family"|lost-"$family") exit 65 ;;
esac
# Mark the clips like the UI tests that really run here, whatever was requested.
marks=""
if [[ -z $runs || $runs == */MachineUITests* ]]; then
    if [[ $family == iPad ]]; then marks+=" seeds keys"; else marks+=" add"; fi
fi
if [[ $family == iPad && ( -z $runs || $runs == */WorkspaceUITests* ) ]]; then marks+=" navigation"; fi
if [[ -z $runs || $runs == */ConnectionUITests* ]]; then marks+=" connect"; fi
if [[ -z $runs || $runs == */FilesUITests* ]]; then marks+=" files files-retry"; fi
if [[ -z $runs || $runs == */SessionUITests* ]]; then marks+=" session"; fi
if [[ $family == iPad && ( -z $runs || $runs == */WorkspaceWindowUITests* ) ]]; then marks+=" windows taken"; fi
if [[ $family == iPhone && ( -z $runs || $runs == */ProtectionUITests* ) ]]; then marks+=" reset"; fi
if [[ $family == iPhone && ( -z $runs || $runs == */RemovalUITests* ) ]]; then marks+=" unmark remove"; fi
runner="$TAILTERM_WORK_ROOT/runner-$family/tmp"
mkdir -p "$runner"
if [[ $scenario == unmarked ]]; then marks=""; fi
for clip in $marks; do
    if [[ ,${TEST_RUNNER_TAILTERM_CLIPS:-}, != *",$clip,"* ]]; then echo "No recorder for $clip" >&2; exit 3; fi
    if [[ $scenario == recorder-missed ]]; then touch "$runner/tailterm-$clip-stop"; fi
    touch "$runner/tailterm-$clip-start"
    for _ in {1..100}; do
        [[ -e $runner/tailterm-$clip-ready || -e $runner/tailterm-$clip-unavailable ]] && break
        sleep 0.05
    done
    if [[ ! -e $runner/tailterm-$clip-unavailable ]]; then
        [[ -e $runner/tailterm-$clip-ready && -e $runner/$clip.announced ]] || exit 3
        if [[ $scenario == recorder-build-exit ]]; then exit 42; fi
        if [[ $scenario != recorder-long ]]; then touch "$runner/tailterm-$clip-stop"; fi
        for _ in {1..100}; do
            [[ -e $runner/$clip.done || -e $runner/tailterm-$clip-unavailable ]] && break
            sleep 0.05
        done
        [[ -e $runner/$clip.done || -e $runner/tailterm-$clip-unavailable ]] || exit 3
    fi
done
if [[ $scenario == recorder-late-report ]]; then
    touch "$runner/tailterm-failed"
    for _ in {1..100}; do
        [[ -e $TAILTERM_WORK_ROOT/reported ]] && break
        sleep 0.05
    done
    [[ -e $TAILTERM_WORK_ROOT/reported ]] || exit 3
fi
if [[ $scenario == ci-session-recording || $scenario == ci-stale-session ]]; then
    echo "Test Suite 'SessionUITests' started at 12."
    while IFS= read -r method; do
        echo "Test Case '-[TailtermUITests.SessionUITests $method]' passed (0.2 seconds)."
    done < "$session_methods"
    echo "Test Suite 'SessionUITests' passed at 12."
fi
if [[ $scenario == ci-recordings ]]; then
    echo "Test Suite 'MachineUITests' started at 12."
    echo "Test Case '-[TailtermUITests.MachineUITests testMachinePreferencesSurviveRelaunch]' passed (0.2 seconds)."
    echo "Test Suite 'MachineUITests' passed at 12."
fi
if [[ $scenario == ci-recordings || $scenario == ci-session-recording || $scenario == ci-stale-session ]]; then
    echo "Test Suite 'ManualNoticeUITests' started at 12."
    echo "Test Case '-[TailtermUITests.ManualNoticeUITests testAddingIsOfferedOnlyWhenItWorks]' passed (0.2 seconds)."
    echo "Test Suite 'ManualNoticeUITests' passed at 12."
fi
touch "$TAILTERM_WORK_ROOT/build-complete"
SH
cat > "$sandbox/bin/xcrun" <<'SH'
#!/bin/bash
set -eu
cd "$TAILTERM_WORK_ROOT"
case "$1 $2" in
    'simctl list')
        if [[ $3 == -j ]]; then echo "$inventory"; exit; fi
        printf '{"devices":{"runtime":[{"name":"Tailterm-a1B2c3D4-iPad","udid":"33333333-3333-4333-8333-333333333333"},{"name":"Tailterm-foreign","udid":"44444444-4444-4444-8444-444444444444"}'
        if [[ -s device ]]; then cat device; fi
        echo ']}}' ;;
    'simctl create')
        id=$phone
        if [[ $3 == *-iPad ]]; then id=$pad; fi
        printf ',{"name":"%s","udid":"%s"}' "$3" "$id" > device
        echo "create $id" >> trace
        if [[ $scenario == creating ]]; then kill -KILL "$check_pid"; exit; fi
        echo "$id" ;;
    'simctl delete')
        echo "delete $3" >> trace
        grep -q "$3" device || exit 1
        if [[ $scenario == retry && ! -e retried ]]; then touch retried; exit 1; fi
        if [[ $scenario == lingering && $3 == "$pad" ]]; then exit 1; fi
        rm device ;;
    'simctl bootstatus') ;;
    'simctl status_bar')
        if [[ $3 == "$pad" && ! -f rejected-clock ]]; then
            [[ $6 == 2025-01-15T09:41:00.000-03:00 ]] || { echo "Invalid, non-ISO date/time string"; exit 22; }
            if [[ $scenario == lingering ]]; then touch rejected-clock; exit 22; fi
        else
            [[ $6 == 09:41 ]]
        fi ;;
    'simctl get_app_container')
        case ${scenario:-} in
            recorder-retry|recorder-exit|recorder-missing)
                if [[ $scenario != recorder-retry || ! -e lookup.pid ]]; then
                    echo "$$" > lookup.pid
                    if [[ $scenario != recorder-retry ]]; then echo lookup > lookup; fi
                    exec python3 -c 'import signal; signal.alarm(10); signal.pause()'
                fi ;;
        esac
        runner="$PWD/runner-iPhone"
        if [[ $3 == "$pad" ]]; then runner="$PWD/runner-iPad"; fi
        echo "$runner" ;;
    'simctl spawn')
        [[ $scenario == recorder-late-report && $4 == launchctl && $5 == list ]]
        printf '%s\n' '123 - UIKitApplication:tech.intrador.tailterm.teste[0]' ;;
    'simctl io')
        runner="$PWD/runner-iPhone/tmp"
        if [[ $3 == "$pad" ]]; then runner="$PWD/runner-iPad/tmp"; fi
        # Like simctl without --force. The first family leaves its raw clips behind.
        if [[ -e ${!#} ]]; then echo "Recording already exists" >&2; exit 1; fi
        clip=$(basename "${!#}" .mp4)
        exec python3 -B "$record_video" "$runner" "$clip" "${!#}" ;;
    'swift '*contact-sheets.swift) echo "$4" >> sheets ;;
    'xcresulttool export')
        [[ $scenario != draft ]] || exit 2
        if [[ $scenario == lost-iPhone && ${!#} == *iPhone ]]; then exit 1; fi
        if [[ $scenario == export-iPhone && ${!#} == *iPhone ]]; then exit 17; fi
        if [[ $scenario == signal-export && ${!#} == *iPhone ]]; then exit 143; fi
        mkdir -p "${!#}"
        if [[ $scenario == ci-export ]]; then exit 17; fi
        count=53
        if [[ $scenario == ci-few ]]; then count=1; fi
        if [[ $scenario == few-iPad ]]; then count=52; fi
        if [[ ${!#} == *iPhone ]]; then count=33; fi
        if [[ $scenario == few-iPhone && ${!#} == *iPhone ]]; then count=32; fi
        for ((i = 0; i < count; i++)); do touch "${!#}/$i.png"; done ;;
    *) exit 2 ;;
esac
SH
cat > "$sandbox/bin/sample" <<'SH'
#!/bin/bash
set -eu
[[ $scenario == recorder-late-report && $1 == 123 ]]
printf 'Call graph:\n  synthetic frame\nTotal number in stack\n'
touch "$TAILTERM_WORK_ROOT/reported"
SH
export record_video="$sandbox/record-video.py"
cat > "$record_video" <<'PYFAKE'
import os
from pathlib import Path
import signal
import sys

runner = Path(sys.argv[1])
clip = sys.argv[2]
movie = Path(sys.argv[3])
scenario = os.environ["scenario"]

def stop(*_):
    if scenario != "recorder-no-file":
        movie.write_text(clip + "\n")
        (runner / f"{clip}.done").touch()
    sys.exit(0)

signal.signal(signal.SIGINT, stop)
signal.alarm(12)
with Path("recording-pids").open("a") as pids:
    print(os.getpid(), file=pids)
print("Note: No display specified", flush=True, file=sys.stderr)
if (scenario, clip) in {("ci-recordings", "keys"), ("ci-session-recording", "session"),
                        ("ci-stale-session", "session")}:
    sys.exit(1)
if scenario == "recorder-stop-timeout":
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
if scenario != "recorder-open":
    (runner / f"{clip}.announced").touch()
    print("Recording started", flush=True, file=sys.stderr)
while True:
    signal.pause()
PYFAKE
cat > "$sandbox/bin/git" <<'SH'
#!/bin/bash
if [[ $1 == ls-files ]]; then exec /usr/bin/find ios -type f -print0; fi
for name in $changed; do printf 'ios/UITests/%s.swift\0' "$name"; done
SH
cat > "$sandbox/bin/avconvert" <<'SH'
#!/bin/bash
[[ $1 == --source && $5 == --output ]] && cp "$2" "$6"
SH
cat > "$sandbox/bin/find" <<'SH'
#!/bin/bash
if [[ $scenario == draft-count-iPhone && $1 == */iPhone ]]; then exit 19; fi
exec /usr/bin/find "$@"
SH
chmod +x "$sandbox/bin/"*

# Exercise the recorder with real child processes and fake simulator tools.
python3 -B - <<'PYTEST'
import os
from pathlib import Path
import runpy
import signal
import time
from unittest.mock import Mock, patch

def recorder_deadline(*_):
    raise TimeoutError("Recorder tests exceeded 20 seconds")

signal.signal(signal.SIGALRM, recorder_deadline)
signal.alarm(20)

record = runpy.run_path("record-ipad.py")["record"]
record.__globals__["LOOKUP_TIMEOUT"] = 0.5
root = Path(os.environ["TAILTERM_WORK_ROOT"]).parent
os.environ["TAILTERM_CLIPS"] = "add"

def prepare(case):
    work = root / case
    work.mkdir()
    (work / "results").mkdir()
    os.chdir(work)
    os.environ.update(scenario=case, TAILTERM_WORK_ROOT=str(work))

def record_clip(command):
    record(os.environ["phone"], Path("results"), ["add"], command)

def expect_recording_error(command, message=None):
    with patch("builtins.print") as output:
        try:
            record_clip(command)
        except SystemExit as error:
            assert error.code == 1, error.code
        else:
            raise AssertionError("A missing recording must fail the job")
    output.assert_any_call("Missing recordings: ['add']", flush=True)
    if message:
        output.assert_any_call("add: " + message, flush=True)
    assert not Path("results/add.mp4").exists()

def assert_reaped(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return
    raise AssertionError(f"Child process still exists: {pid}")

prepare("recorder-retry")
record_clip(["xcodebuild", "-only-testing:TailtermUITests/MachineUITests", "test"])
assert Path("results/add.mp4").read_text() == "add\n"
assert_reaped(int(Path("lookup.pid").read_text()))

prepare("recorder-late-report")
with patch("builtins.print") as output:
    record_clip(["xcodebuild", "-only-testing:TailtermUITests/MachineUITests", "test"])
output.assert_any_call("\n  synthetic frame", flush=True)
assert Path("results/add.mp4").read_text() == "add\n"
assert not Path("runner-iPhone/tmp/tailterm-failed").exists()
assert_reaped(int(Path("recording-pids").read_text()))

prepare("recorder-build-exit")
try:
    record_clip(["xcodebuild", "-only-testing:TailtermUITests/MachineUITests", "test"])
except SystemExit as error:
    assert error.code == 42, error.code
else:
    raise AssertionError("Expected the xcodebuild exit code")
assert Path("runner-iPhone/tmp/tailterm-add-ready").is_file()
assert_reaped(int(Path("recording-pids").read_text()))

prepare("recorder-exit")
os.mkfifo("lookup")
# The wait must wake on build exit. Replace only the recorder's clock so
# subprocess can still use its own timed waits.
clock = Mock(wraps=time)
clock.sleep.side_effect = AssertionError("Recorder paused instead of waiting for xcodebuild")
with patch.dict(record.__globals__, time=clock):
    try:
        record_clip(["bash", "-c", 'read -r < lookup && exit 42'])
    except SystemExit as error:
        assert error.code == 42, error.code
    else:
        raise AssertionError("Expected the xcodebuild exit code")
assert_reaped(int(Path("lookup.pid").read_text()))

prepare("recorder-missing")
os.mkfifo("lookup")
expect_recording_error(["bash", "-c", 'read -r < lookup'])
assert_reaped(int(Path("lookup.pid").read_text()))

record.__globals__.update(START_TIMEOUT=1, STOP_TIMEOUT=0.5, TERMINATE_TIMEOUT=0.5)
for case, message, ready in [
    ("missed", "Missed the recording window", False),
    ("long", "Recording window exceeded 0 seconds", True),
    ("no-file", "Simulator video recording failed", True),
    ("open", "Simulator video recording did not start", False),
    ("stop-timeout", "Simulator video recording did not stop", True),
]:
    prepare(f"recorder-{case}")
    record.__globals__["LIMIT"] = 0 if case == "long" else 90
    expect_recording_error(["xcodebuild", "-only-testing:TailtermUITests/MachineUITests", "test"], message)
    markers = Path("runner-iPhone/tmp")
    assert Path("build-complete").is_file(), case
    assert (markers / "tailterm-add-ready").is_file() == ready, case
    assert (markers / "tailterm-add-unavailable").is_file(), case
    if case != "missed":
        for pid in Path("recording-pids").read_text().splitlines():
            assert_reaped(int(pid))

signal.alarm(0)
print("Recorder startup, lookup retry, late report, build exit, missing, missed, long and stop timeout passed")
PYTEST

export GITHUB_EVENT_NAME=pull_request UI_BASE UI_HEAD UI_DRAFT
UI_BASE=$(printf '%040d' 1)
UI_HEAD=$(printf '%040d' 2)
hosted=TailtermTests
workspace="$hosted TailtermUITests/WorkspaceUITests"
machine="$hosted TailtermUITests/MachineUITests"
both="$machine TailtermUITests/WorkspaceUITests"
session="$hosted TailtermUITests/ConnectionUITests TailtermUITests/SessionUITests TailtermUITests/WorkspaceWindowUITests"
connection="$hosted TailtermUITests/ConnectionUITests"
windows="$hosted TailtermUITests/WorkspaceWindowUITests"
files="$hosted TailtermUITests/FilesUITests"
protection="$hosted TailtermUITests/ProtectionUITests"
phone_videos="iPhone-connect iPhone-files iPhone-files-retry iPhone-session add remove reset unmark" pad_videos="iPad-connect iPad-files iPad-files-retry iPad-session keys navigation seeds taken windows"
phone_clips=add,connect,files,files-retry,session,reset,unmark,remove
complete="iPhone all | $phone_clips"$'\n'"iPad all | navigation,keys,seeds,connect,files,files-retry,session,windows,taken"
for scenario in testStorage-{TrustMemory,DiskTrustFixture,TailtermAccessDoubles,InMemoryTrustStorage,SimulatorProbe,TAILTERM_PROTECTION_TEST,test.tailterm.fixture.} draft draft-workspace draft-machine draft-both draft-connection draft-windows draft-files draft-session draft-files-session draft-protection draft-shared success prova-failure prova-cleanup unmarked few-iPhone few-iPad terminal-iPhone fails-iPhone fails-iPad lost-iPhone export-iPhone draft-count-iPhone signal-export failure cancelled killed creating retry; do
    UI_DRAFT=false
    if [[ $scenario == draft* ]]; then UI_DRAFT=true; fi
    changed=WorkspaceUITests
    tests=$complete videos="add iPad-connect iPad-files iPad-files-retry iPad-session iPhone-connect iPhone-files iPhone-files-retry iPhone-session keys navigation remove reset seeds taken unmark windows"
    case $scenario in
        draft) changed="" videos=""
            tests="iPhone $hosted | direct"$'\n'"iPad $hosted | direct" ;;
        draft-workspace|draft-count-iPhone) videos=navigation
            tests="iPhone $workspace | direct"$'\n'"iPad $workspace | navigation" ;;
        draft-machine) changed=MachineUITests videos="add keys seeds"
            tests="iPhone $machine | add"$'\n'"iPad $machine | keys,seeds" ;;
        draft-session) changed="ConnectionUITests SessionUITests WorkspaceWindowUITests"
            videos="iPad-connect iPad-session iPhone-connect iPhone-session taken windows"
            tests="iPhone $session | connect,session"$'\n'"iPad $session | connect,session,windows,taken" ;;
        draft-both) changed="WorkspaceUITests MachineUITests" videos="add keys navigation seeds"
            tests="iPhone $both | add"$'\n'"iPad $both | navigation,keys,seeds" ;;
        draft-connection) changed=ConnectionUITests videos="iPad-connect iPhone-connect"
            tests="iPhone $connection | connect"$'\n'"iPad $connection | connect" ;;
        draft-windows) changed=WorkspaceWindowUITests videos="taken windows"
            tests="iPhone $windows | direct"$'\n'"iPad $windows | windows,taken" ;;
        draft-files) changed=FilesUITests videos="iPad-files iPad-files-retry iPhone-files iPhone-files-retry"
            tests="iPhone $files | files,files-retry"$'\n'"iPad $files | files,files-retry" ;;
        draft-files-session) changed="FilesUITests SessionUITests"
            targets="$files TailtermUITests/SessionUITests"
            videos="iPad-files iPad-files-retry iPad-session iPhone-files iPhone-files-retry iPhone-session"
            tests="iPhone $targets | files,files-retry,session"$'\n'"iPad $targets | files,files-retry,session" ;;
        draft-protection) changed=ProtectionUITests videos=reset
            tests="iPhone $protection | reset"$'\n'"iPad $protection | direct" ;;
        draft-shared) changed=ListStateUITests ;;
        fails-iPhone|lost-iPhone) videos=$pad_videos ;;
        fails-iPad) videos=$phone_videos ;;
        terminal-iPhone) tests=${complete#*$'\n'} videos=$pad_videos ;;
        failure|retry|unmarked) videos="" ;;
        signal-export) tests="iPhone all | $phone_clips" videos=$phone_videos ;;
        killed|cancelled) tests="iPhone all | $phone_clips" videos="" ;;
        creating) tests="" videos="" ;;
    esac
    export scenario changed
    rm -rf -- "$TAILTERM_WORK_ROOT"
    mkdir "$TAILTERM_WORK_ROOT"
    if [[ $scenario == prova-* ]]; then export GITHUB_STEP_SUMMARY="$sandbox/$scenario-summary"; fi
    status=0
    ./check.sh "$TAILTERM_WORK_ROOT/results" > "$sandbox/log" 2>&1 || status=$?
    case $scenario in
        testStorage-*)
            [[ $status == 1 ]]
            grep -q 'Unexpected test storage or test runner' "$sandbox/log"
            test ! -e "$TAILTERM_WORK_ROOT/device"
            continue ;;
        draft-count-iPhone) expected=19 ;;
        export-iPhone) expected=17 ;;
        signal-export) expected=143 ;;
        draft*|success) expected=0 ;;
        prova-cleanup)
            expected=1
            grep -q 'Prova falhou · limpeza do simulador · iPhone' "$GITHUB_STEP_SUMMARY"
            test -f "$TAILTERM_WORK_ROOT/results/debug-ok"
            grep -q 'preserving' "$sandbox/log"
            # The job cleanup below would refuse the same reservation.
            rm "$TAILTERM_WORK_ROOT"/tailterm.*/tailterm.*/simulator.name
            unset GITHUB_STEP_SUMMARY ;;
        prova-failure)
            expected=67
            grep -q 'Prova falhou · tela e pacote · iPhone' "$GITHUB_STEP_SUMMARY"
            test -f "$TAILTERM_WORK_ROOT/results/debug-ok"
            printf '%s\n' device-settings iPhone iPad shared-checks | diff -u - "$TAILTERM_WORK_ROOT/prova"
            unset GITHUB_STEP_SUMMARY ;;
        killed|creating) expected=137 ;;
        unmarked|few-*) expected=1 ;;
        fails-*|lost-*|terminal-*) expected=65 ;;
        cancelled) expected=143 ;;
        *) expected=42 ;;
    esac
    if [[ $status != "$expected" ]]; then cat "$sandbox/log"; exit 1; fi
    # No test server outlives the check, not even one that was killed.
    servers=2
    if [[ $scenario == killed || $scenario == cancelled || $scenario == signal-export ]]; then servers=1; fi
    if [[ $scenario == creating ]]; then servers=0; fi
    touch "$TAILTERM_WORK_ROOT/servers"
    [[ $(wc -l < "$TAILTERM_WORK_ROOT/servers") == "$servers" ]]
    while read -r server; do
        # In a container nobody may collect a process that has ended.
        for _ in {1..50}; do grep -qs '^State:.*[^Z] (' "/proc/$server/status" || continue 2; sleep 0.1; done
        echo "The test server outlived $scenario" >&2
        exit 1
    done < "$TAILTERM_WORK_ROOT/servers"
    # Which device failed, and the sheets that exist. A success leaves them to the workflow.
    blamed="iPhone iPad" sheets=partial
    case $scenario in
        *-iPhone) blamed=iPhone ;;
        *-iPad) blamed=iPad ;;
        draft*|success|prova-*|cancelled|killed|creating|signal-export) blamed="" sheets="" ;;
    esac
    diff -u <(if [[ -n $blamed ]]; then echo "::error::Failed on: $blamed"; fi) <(grep '^::error::Failed on' "$sandbox/log" || true)
    diff -u <(if [[ -n $sheets ]]; then echo "$sheets"; fi) <(cat "$TAILTERM_WORK_ROOT/sheets" 2>/dev/null || true)
    case $scenario in
        draft-count-iPhone) grep -q 'iPhone: could not count' "$sandbox/log" ;;
        lost-iPhone|export-iPhone) grep -q 'iPhone: the attachments were not exported' "$sandbox/log" ;;
        terminal-iPhone) test ! -e "$TAILTERM_WORK_ROOT/results/debug-ok" ;;
        unmarked) grep -q "Missing recordings: \['add', 'connect', 'files', 'files-retry', 'remove', 'reset', 'session', 'unmark'\]" "$sandbox/log" ;;
        few-iPhone) grep -q 'Expected at least 33 screenshots for iPhone, exported 32' "$sandbox/log" ;;
        few-iPad) grep -q 'Expected at least 53 screenshots for iPad, exported 52' "$sandbox/log" ;;
    esac
    touch "$TAILTERM_WORK_ROOT/tests"
    diff -u <(if [[ -n $tests ]]; then echo "$tests"; fi) "$TAILTERM_WORK_ROOT/tests"
    diff -u <(for clip in $videos; do echo "$clip.mp4"; done | LC_ALL=C sort) \
        <(find "$TAILTERM_WORK_ROOT/results" -maxdepth 1 -name '*.mp4' -exec basename {} \; | LC_ALL=C sort)
    if [[ $status == 137 ]]; then test -s "$TAILTERM_WORK_ROOT/device"; fi
    if [[ $scenario == retry ]]; then grep -q '::warning::Simulator cleanup failed' "$sandbox/log"; fi
    # Same command as the workflow's always() step, repeated to test idempotence.
    for attempt in 1 2; do
        python3 simulator-owner.py clean-job "$TAILTERM_WORK_ROOT"
    done
    {
        echo "create $phone"
        echo "delete $phone"
        if [[ $scenario == retry ]]; then echo "delete $phone"; fi
        if [[ $servers == 2 ]]; then printf 'create %s\ndelete %s\n' "$pad" "$pad"; fi
    } | diff -u - "$TAILTERM_WORK_ROOT/trace"
    test ! -e "$TAILTERM_WORK_ROOT/device"
    echo "Simulator cleanup passed: $scenario (check.sh status $status)"
done
# The recorder accepts part of one family's list and nothing else.
for list in '' other add,keys keys,keys navigation,; do
    if TAILTERM_CLIPS=$list python3 -B record-ipad.py device "$sandbox" touch "$sandbox/started" 2> "$sandbox/refusal"; then exit 1; fi
    grep -q 'Unexpected recording list' "$sandbox/refusal"
    test ! -e "$sandbox/started"
done
# Even an exact name from a concurrent manual check is only reported.
python3 simulator-owner.py list > "$sandbox/list"
grep -q 'Existing Tailterm simulators: 1' "$sandbox/list"
grep -q 'Preserving unowned Tailterm-a1B2c3D4-iPad' "$sandbox/list"
if python3 simulator-owner.py reserve "$sandbox" Tailterm-a1B2c3D4-iPad 2>/dev/null; then exit 1; fi
# A stale receipt must never authorize deletion of a replacement with the same name.
foreign="$TAILTERM_WORK_ROOT/tailterm.a1B2c3D4"
mkdir "$foreign"
printf %s Tailterm-a1B2c3D4-iPad > "$foreign/simulator.name"
echo "$pad" > "$foreign/simulator.udid"
cp "$TAILTERM_WORK_ROOT/trace" "$sandbox/before"
if python3 simulator-owner.py clean-job "$TAILTERM_WORK_ROOT" 2> "$sandbox/refusal"; then exit 1; fi
grep -q 'Ambiguous ownership' "$sandbox/refusal"
diff -u "$sandbox/before" "$TAILTERM_WORK_ROOT/trace"
echo "Unowned and mismatched simulators preserved"

# Production planner, shell and collector with an exact cache hit except for one iPad class.
# Deliberately leave a passing suite in the log in every failure scenario.
export MAC_RESULTS="$sandbox/receipt.json" GITHUB_REF=refs/pull/42/merge GITHUB_RUN_ID=456
export GITHUB_REPOSITORY=sample/repo GITHUB_SERVER_URL=https://github.com GITHUB_STEP_SUMMARY="$sandbox/summary"
export FULL=false
python3 -B - <<'PYTEST'
import json, os
from pathlib import Path
import mac_results as mac
out = Path("..").resolve().parent
mac.plan(out, mac.inputs(), "Xcode", json.loads(os.environ["inventory"]), {"passes": {}, "failures": []}, False)
plan = json.loads((out / "plan.json").read_text())
if not plan["supported"]:
    assert not plan["reused"]
    assert all(not (out / "rest" / ("arguments-" + f)).read_text() for f in mac.RECORDINGS)
    print("New inventory: unfiltered scheme, no receipts")
    raise SystemExit(0)
for name in ("ManualNoticeUITests", "MachineUITests", "mixed", "recordings", "session-recording"):
    omit = {"iPad/ManualNoticeUITests", "iPad/EndedShellTests"} if name == "mixed" else {"iPad/" + name}
    if name == "recordings":
        omit = {"Debug", "iPad/ManualNoticeUITests", "iPad/MachineUITests"}
    if name == "session-recording":
        omit = {"Debug", "iPad/ManualNoticeUITests", "iPad/SessionUITests"}
    mac.save(out / name, os.environ["GITHUB_REF"], {
        "passes": {n: [key, "123"] for n, key in plan["keys"].items() if n not in omit},
        "skips": {n: mac.declared_skips(n) for n in plan["keys"] if n not in omit and mac.declared_skips(n)},
        "failures": [],
    })
PYTEST
[[ -e $sandbox/ManualNoticeUITests ]] || exit 0
for scenario in ci-class ci-incomplete ci-xcode ci-video ci-recordings ci-session-recording ci-stale-session ci-few ci-export ci-sheets ci-success; do
    suite=ManualNoticeUITests
    recording=direct
    if [[ $scenario == ci-video ]]; then suite=MachineUITests; recording=keys,seeds; fi
    seed=$suite
    extra=""
    if [[ $scenario == ci-class || $scenario == ci-incomplete ]]; then seed=mixed; extra="TailtermTests/EndedShellTests "; fi
    if [[ $scenario == ci-recordings ]]; then
        seed=recordings
        extra="TailtermUITests/MachineUITests "
        recording=keys,seeds
    fi
    if [[ $scenario == ci-session-recording || $scenario == ci-stale-session ]]; then
        seed=session-recording
        extra="TailtermUITests/ManualNoticeUITests "
        suite=SessionUITests
        recording=session
    fi
    cp "$sandbox/$seed" "$MAC_RESULTS"
    rm -rf -- "$TAILTERM_WORK_ROOT"
    mkdir "$TAILTERM_WORK_ROOT"
    results="$TAILTERM_WORK_ROOT/results"
    if [[ $scenario == ci-stale-session ]]; then
        mkdir -p "$results/rest"
        printf 'old session\n' > "$results/rest/iPad-session.mp4"
        printf 'old session\n' > "$results/rest/session.mp4"
    fi
    status=0
    ./check.sh "$results" > "$sandbox/log" 2>&1 || status=$?
    expected=0
    case $scenario in
        ci-xcode|ci-class|ci-incomplete) expected=65 ;;
        ci-few|ci-video|ci-recordings|ci-session-recording|ci-stale-session) expected=1 ;;
        ci-export) expected=17 ;;
    esac
    if [[ $status != "$expected" ]]; then cat "$sandbox/log"; exit 1; fi
    if [[ $scenario == ci-video ]]; then grep -q "Missing recordings" "$sandbox/log"; fi
    [[ $(cat "$TAILTERM_WORK_ROOT/tests") == "iPad ${extra}TailtermUITests/$suite | $recording" ]]
    [[ ! -e $results/release ]]
    if [[ $scenario == ci-xcode || $scenario == ci-incomplete ]]; then
        # A missing sheet must not mask an incorrect acceptance of exit 65.
        test ! -e "$results/rest/partial-iPad"
        test ! -e "$results/rest/ok-iPad"
    fi
    if [[ $scenario == ci-success ]]; then touch "$results/rest/sheets-ok-iPad"; fi
    if [[ $scenario == ci-recordings ]]; then
        grep -Fq "Missing recordings: ['keys']" "$sandbox/log"
        test -f "$TAILTERM_WORK_ROOT/build-complete"
        test -f "$results/rest/iPad/0.png"
        test -s "$results/rest/seeds.mp4"
        test ! -e "$results/rest/keys.mp4"
        test -f "$results/rest/partial-iPad"
        test -f "$results/rest/ok-iPad"
        test -f "$results/debug-ok"
        {
            python3 -B -c 'from mac_results import media_for; print(*media_for("iPad", ["ManualNoticeUITests"]), sep="\n")'
            echo seeds.mp4
        } > "$results/rest/printed-iPad"
    fi
    if [[ $scenario == ci-session-recording || $scenario == ci-stale-session ]]; then
        grep -Fxq '::error::iPad: missing recordings: session' "$sandbox/log"
        test -f "$TAILTERM_WORK_ROOT/build-complete"
        test -f "$results/rest/partial-iPad"
        test -f "$results/rest/ok-iPad"
        test -f "$results/debug-ok"
        test ! -e "$results/rest/iPad-session.mp4"
        test ! -e "$results/rest/session.mp4"
        python3 -B - "$results" <<'PYTEST'
import json
from pathlib import Path
import sys
from mac_results import media_for, outcomes

output = Path(sys.argv[1])
batch = output / "rest"
plan = json.loads((output / "plan.json").read_text())
classes = {"ManualNoticeUITests", "SessionUITests"}
complete, skipped = outcomes((batch / "iPad.log").read_text(), plan["expected"], "iPad")
assert classes <= complete and not skipped
printed = {item for item in media_for("iPad", classes) if not item.endswith(".mp4")}
(batch / "printed-iPad").write_text("\n".join(sorted(printed)) + "\n")
PYTEST
    fi
    if [[ $scenario == ci-class ]]; then
        test -f "$results/rest/partial-iPad"
        python3 -B -c 'from mac_results import media_for; print(*media_for("iPad", ["ManualNoticeUITests"]), sep="\n")' > "$results/rest/printed-iPad"
    fi
    status=0
    python3 -B mac_results.py finish "$results" >> "$sandbox/log" 2>&1 || status=$?
    if [[ $scenario == ci-success ]]; then
        [[ $status == 0 ]]
    else
        [[ $status != 0 ]]
    fi
    mkdir "$sandbox/$scenario"
    python3 -B mac_results.py plan "$sandbox/$scenario" >> "$sandbox/log"
    if [[ $scenario == ci-success ]]; then
        test ! -e "$sandbox/$scenario/first"
        test ! -e "$sandbox/$scenario/rest"
    elif [[ $scenario == ci-recordings ]]; then
        [[ $(cat "$sandbox/$scenario/first/arguments-iPad") == "-only-testing:TailtermUITests/MachineUITests" ]]
        test ! -e "$sandbox/$scenario/rest"
        test ! -e "$sandbox/$scenario/debug"
    elif [[ $scenario == ci-session-recording || $scenario == ci-stale-session ]]; then
        [[ $(cat "$sandbox/$scenario/first/arguments-iPad") == "-only-testing:TailtermUITests/SessionUITests" ]]
        test ! -e "$sandbox/$scenario/rest"
        test ! -e "$sandbox/$scenario/debug"
    elif [[ $scenario == ci-class ]]; then
        [[ $(cat "$sandbox/$scenario/first/arguments-iPad") == "-only-testing:TailtermTests/EndedShellTests" ]]
        test ! -e "$sandbox/$scenario/rest"
    else
        grep -qx -- "-only-testing:TailtermUITests/$suite" "$sandbox/$scenario/"*/arguments-iPad
    fi
    echo "Mac receipts passed: $scenario"
done

# With all class results warm, each part 1 still runs Prova, and part 2 never does.
for family in iPhone iPad; do
    rm -rf -- "$TAILTERM_WORK_ROOT"
    mkdir "$TAILTERM_WORK_ROOT"
    results="$TAILTERM_WORK_ROOT/results"
    MAC_PART=1 MAC_CLASSES=Debug,Prova,Release,Terminal ./check.sh "$results" "$family" > "$sandbox/log" 2>&1 ||
        { cat "$sandbox/log"; exit 1; }
    test -f "$results/prova-ok"
    [[ ! -e $results/first && ! -e $results/rest && ! -e $TAILTERM_WORK_ROOT/tests ]]
    test ! -e "$TAILTERM_WORK_ROOT/terminal"
    if [[ $family == iPhone ]]; then
        printf '%s\n' device-settings iPhone shared-checks | diff -u - "$TAILTERM_WORK_ROOT/prova"
    else
        printf '%s\n' iPad | diff -u - "$TAILTERM_WORK_ROOT/prova"
    fi
    rm -f "$TAILTERM_WORK_ROOT/prova"
    MAC_PART=2 MAC_CLASSES=ManualNoticeUITests ./check.sh "$TAILTERM_WORK_ROOT/part-two" "$family" \
        > "$sandbox/log" 2>&1 || { cat "$sandbox/log"; exit 1; }
    test ! -e "$TAILTERM_WORK_ROOT/prova"
    test ! -e "$TAILTERM_WORK_ROOT/terminal"
done
# Without a receipt, the tests of TerminalInput run in the iPhone job that was given them, and in no other.
for case in iPhone:Terminal iPhone:Debug,Terminal iPhone:Debug iPad:Debug; do
    family=${case%:*} classes=${case#*:}
    rm -rf -- "$TAILTERM_WORK_ROOT"
    mkdir "$TAILTERM_WORK_ROOT"
    results="$TAILTERM_WORK_ROOT/results"
    MAC_RESULTS="$TAILTERM_WORK_ROOT/cold.json" MAC_PART=1 MAC_CLASSES=$classes ./check.sh "$results" "$family" \
        > "$sandbox/log" 2>&1 || { cat "$sandbox/log"; exit 1; }
    if [[ $classes == *Terminal* ]]; then
        [[ $(cat "$TAILTERM_WORK_ROOT/terminal" | wc -l) == 1 ]]
        test -f "$results/terminal-ok"
    else
        test ! -e "$TAILTERM_WORK_ROOT/terminal"
        test ! -e "$results/terminal-ok"
    fi
    # The app is built for Debug only when that check is pending.
    if [[ $classes == *Debug* ]]; then test -f "$results/debug-ok"; else test ! -e "$results/debug-ok"; fi
    echo "Terminal tests passed: $case"
done
# The job tests what was compiled once when the package checks out, compiles by itself when it does not, and
# refuses a package of another commit.
export GITHUB_SHA=head
cat > "$sandbox/bin/du" <<'SH'
#!/bin/bash
echo "1M $2"
SH
chmod +x "$sandbox/bin/du"
package="$sandbox/package" built="$sandbox/built"
mkdir -p "$package" "$built/DerivedData/Build/Products"
printf '#!/bin/bash\necho $$ >> "$TAILTERM_WORK_ROOT/servers"\necho "{}"\nexec cat > /dev/null\n' > "$built/testserver"
chmod +x "$built/testserver"
touch "$built/DerivedData/Build/Products/a.xctestrun"
GITHUB_OUTPUT="$sandbox/hash" GITHUB_STEP_SUMMARY="$sandbox/packed" python3 -B mac_results.py pack "$built" "$package" 1
hash=$(cut -d= -f2 "$sandbox/hash")
for case in good bad foreign; do
    rm -rf -- "$TAILTERM_WORK_ROOT"
    mkdir "$TAILTERM_WORK_ROOT"
    expected=$hash sha=head
    if [[ $case == bad ]]; then expected=0; fi
    if [[ $case == foreign ]]; then sha=another; fi
    status=0
    GITHUB_SHA=$sha PACKAGE_DIR="$package" PACKAGE_HASH=$expected MAC_RESULTS="$TAILTERM_WORK_ROOT/cold.json" \
        MAC_PART=2 MAC_CLASSES=EndedShellTests ./check.sh "$TAILTERM_WORK_ROOT/results" iPhone \
        > "$sandbox/log" 2>&1 || status=$?
    case $case in
        good) [[ $status == 0 ]]
            grep -q -- '-xctestrun .*a.xctestrun .*test-without-building$' "$TAILTERM_WORK_ROOT/invocations"
            test -f "$TAILTERM_WORK_ROOT/results/package.json" ;;
        bad) [[ $status == 0 ]]
            grep -q -- ' test$' "$TAILTERM_WORK_ROOT/invocations"
            test ! -e "$TAILTERM_WORK_ROOT/results/package.json"
            grep -q "Este job compila sozinho" "$sandbox/log" ;;
        foreign) [[ $status == 3 ]]
            test ! -e "$TAILTERM_WORK_ROOT/invocations" ;;
    esac
    echo "Package tests passed: $case"
done
