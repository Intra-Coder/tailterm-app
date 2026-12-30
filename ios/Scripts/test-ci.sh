#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
# A mark that the doubles no longer carry would find nothing in Release.
grep -qx 'public enum TailtermAccessDoubles {}' ../Packages/Access/Sources/AccessTesting/FakeFiles.swift
python3 -B ../../contracts/App/estados.py --check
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
        ui_selection.TEXT[path] = original[path].replace('"tailterm-navigation-"', "computed")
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

# Run the real check and EXIT trap in isolation. No Apple tools, network or signing.
if [[ $(uname) != Linux ]]; then
    # Linux runs this script without AppKit, see test_sheets.py.
    xcrun swiftc -typecheck contact-sheets.swift
    exit 0
fi
sandbox=$(mktemp -d "${TMPDIR:-/tmp}/tailterm-test.XXXXXXXX")
trap 'rm -rf -- "$sandbox"' EXIT
mkdir -p "$sandbox/bin" "$sandbox/ios/Scripts"
cp ./*.sh ./*.py "$sandbox/ios/Scripts/"
cp -R ../{UITests,AppTests,App} "$sandbox/ios/"
for manifest in ../Packages/*/Package.swift ../Packages/Drafts/Tests/DraftsTests/PlatformTests.swift; do
    mkdir -p "$sandbox/ios/$(dirname "${manifest#../}")"
    cp "$manifest" "$sandbox/ios/${manifest#../}"
done
cd "$sandbox/ios/Scripts"
for script in test-ci.sh test-code.sh; do printf '#!/bin/bash\nexit 0\n' > "$script"; done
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
    build=(xcodebuild)
}
SH
export PATH="$sandbox/bin:$PATH" TAILTERM_WORK_ROOT="$sandbox/job"
export phone=11111111-1111-4111-8111-111111111111 pad=22222222-2222-4222-8222-222222222222
export inventory
unset GITHUB_STEP_SUMMARY UI_DRAFT MAC_RESULTS
cat > "$sandbox/bin/xcodebuild" <<'SH'
#!/bin/bash
if [[ $1 == -version ]]; then echo Xcode; exit 0; fi
if [[ ${!#} != test ]]; then
    app="$work/DerivedData/Build/Products/Release-iphoneos/Tailterm.app"
    mkdir -p "$app"
    printf %s tech.intrador.tailterm.device > "$app/Tailterm"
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
case "$scenario" in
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
    if [[ -z ${TAILTERM_CLIPS:-} ]]; then echo "No recorder for $clip" >&2; exit 3; fi
    touch "$runner/tailterm-$clip-start"
    for _ in {1..100}; do [[ -e $runner/$clip.recording ]] && break; sleep 0.05; done
    [[ -e $runner/$clip.recording ]] || { echo "$clip was not recorded" >&2; exit 3; }
    touch "$runner/tailterm-$clip-stop"
    for _ in {1..100}; do [[ -e $runner/$clip.done ]] && break; sleep 0.05; done
done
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
        runner="$PWD/runner-iPhone"
        if [[ $3 == "$pad" ]]; then runner="$PWD/runner-iPad"; fi
        echo "$runner" ;;
    'simctl io')
        runner="$PWD/runner-iPhone/tmp"
        if [[ $3 == "$pad" ]]; then runner="$PWD/runner-iPad/tmp"; fi
        # Like simctl without --force. The first family leaves its raw clips behind.
        if [[ -e ${!#} ]]; then echo "Recording already exists" >&2; exit 1; fi
        clip=$(basename "${!#}" .mp4)
        trap 'echo "$clip" > "${!#}"; touch "$runner/$clip.done"; exit 0' INT
        touch "$runner/$clip.recording"
        for _ in {1..200}; do sleep 0.05; done
        exit 1 ;;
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
for scenario in testStorage-{TrustMemory,DiskTrustFixture,TailtermAccessDoubles,SimulatorProbe,TAILTERM_PROTECTION_TEST,test.tailterm.fixture.} draft draft-workspace draft-machine draft-both draft-connection draft-windows draft-files draft-session draft-files-session draft-protection draft-shared success unmarked few-iPhone few-iPad terminal-iPhone fails-iPhone fails-iPad lost-iPhone export-iPhone draft-count-iPhone signal-export failure cancelled killed creating retry; do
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
    status=0
    ./check.sh "$TAILTERM_WORK_ROOT/results" > "$sandbox/log" 2>&1 || status=$?
    case $scenario in
        testStorage-*)
            [[ $status == 1 ]]
            grep -q 'Unexpected test storage in Release' "$sandbox/log"
            test ! -e "$TAILTERM_WORK_ROOT/device"
            continue ;;
        draft-count-iPhone) expected=19 ;;
        export-iPhone) expected=17 ;;
        signal-export) expected=143 ;;
        draft*|success) expected=0 ;;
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
        draft*|success|cancelled|killed|creating|signal-export) blamed="" sheets="" ;;
    esac
    diff -u <(if [[ -n $blamed ]]; then echo "::error::Failed on: $blamed"; fi) <(grep '^::error::Failed on' "$sandbox/log" || true)
    diff -u <(if [[ -n $sheets ]]; then echo "$sheets"; fi) <(cat "$TAILTERM_WORK_ROOT/sheets" 2>/dev/null || true)
    case $scenario in
        draft-count-iPhone) grep -q 'iPhone: could not count' "$sandbox/log" ;;
        lost-iPhone|export-iPhone) grep -q 'iPhone: the attachments were not exported' "$sandbox/log" ;;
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
for name in ("ManualNoticeUITests", "MachineUITests", "mixed"):
    omit = {"iPad/ManualNoticeUITests", "iPad/EndedShellTests"} if name == "mixed" else {"iPad/" + name}
    mac.save(out / name, os.environ["GITHUB_REF"], {
        "passes": {n: [key, "123"] for n, key in plan["keys"].items() if n not in omit},
        "failures": [],
    })
PYTEST
[[ -e $sandbox/ManualNoticeUITests ]] || exit 0
for scenario in ci-class ci-incomplete ci-xcode ci-video ci-few ci-export ci-sheets ci-success; do
    suite=ManualNoticeUITests
    recording=direct
    if [[ $scenario == ci-video ]]; then suite=MachineUITests; recording=keys,seeds; fi
    seed=$suite
    extra=""
    if [[ $scenario == ci-class || $scenario == ci-incomplete ]]; then seed=mixed; extra="TailtermTests/EndedShellTests "; fi
    cp "$sandbox/$seed" "$MAC_RESULTS"
    rm -rf -- "$TAILTERM_WORK_ROOT"
    mkdir "$TAILTERM_WORK_ROOT"
    results="$TAILTERM_WORK_ROOT/results"
    status=0
    ./check.sh "$results" > "$sandbox/log" 2>&1 || status=$?
    expected=0
    case $scenario in
        ci-xcode|ci-class|ci-incomplete) expected=65 ;;
        ci-few|ci-video) expected=1 ;;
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
    elif [[ $scenario == ci-class ]]; then
        [[ $(cat "$sandbox/$scenario/first/arguments-iPad") == "-only-testing:TailtermTests/EndedShellTests" ]]
        test ! -e "$sandbox/$scenario/rest"
    else
        grep -qx -- "-only-testing:TailtermUITests/$suite" "$sandbox/$scenario/"*/arguments-iPad
    fi
    echo "Mac receipts passed: $scenario"
done
