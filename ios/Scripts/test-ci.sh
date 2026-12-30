#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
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
import ui_selection
from ui_selection import select, clips, owners, ALL, RECORDINGS, arguments, summary

files = ["ios/UITests/WorkspaceUITests.swift"]
draft = ("pull_request", "true")
def check(expected, event, flag, paths):
    assert select(event, flag, lambda: paths) == expected

check(["WorkspaceUITests"], *draft, files)
check(ALL, "pull_request", "false", [])
check(ALL, "push", "true", [])
check([], *draft, [])
check(ALL, *draft, files + ["ios/UITests/TestSignal.swift"])
check(ALL, *draft, ["ios/UITests/DeletedUITests.swift"])
check(["MachineUITests"], *draft, ["ios/UITests/MachineUITests.swift"])
check(["MachineUITests", "WorkspaceUITests"], *draft, files + ["ios/UITests/MachineUITests.swift"])
# MachineUITests calls the extension declared next to ListStateUITests.
check(ALL, *draft, ["ios/UITests/ListStateUITests.swift"])
check(ALL, *draft, files + ["ios/UITests/RenderedContrast.swift"])
def broken():
    raise subprocess.CalledProcessError(1, ["git", "diff"])
assert select(*draft, broken) == ALL
assert arguments([]) == ["-only-testing:TailtermTests"]
assert arguments(ALL) == []
assert "seleção parcial" in summary([])
assert "seleção parcial" not in summary(ALL)

recorded = {
    "iPhone": ["add", "connect"],
    "iPad": ["navigation", "keys", "seeds", "connect", "windows"],
}
by_class = {
    "MachineUITests": {"iPhone": ["add"], "iPad": ["keys", "seeds"]},
    "WorkspaceUITests": {"iPhone": [], "iPad": ["navigation"]},
    "ListStateUITests": {"iPhone": [], "iPad": []},
    "ManualNoticeUITests": {"iPhone": [], "iPad": []},
    "PreferenceFailureUITests": {"iPhone": [], "iPad": []},
    "ConnectionUITests": {"iPhone": ["connect"], "iPad": ["connect"]},
    "WorkspaceWindowUITests": {"iPhone": [], "iPad": ["windows"]},
}
media = runpy.run_path("extract-sheets.py")
assert set(ALL) == set(by_class) == set(media["BY_CLASS"]), "Register the new UI class and its media"
for family, names in recorded.items():
    assert clips(ALL, family) == names
    assert clips([], family) == []
    for name in ALL:
        assert clips([name], family) == by_class[name][family], (name, family)
# A clip that both families record carries the family in its file name.
for name in ALL:
    movies = {(family + "-" if all(clip in names for names in RECORDINGS.values()) else "") + clip + ".mp4"
              for family in RECORDINGS for clip in clips([name], family)}
    assert movies == {item for item in media["BY_CLASS"][name] if item.endswith(".mp4")}, name
known = {clip for names in RECORDINGS.values() for clip in names}
found = set().union(*(ui_selection.marked(text) for text in ui_selection.TEXT.values()))
assert found == known, f"RECORDINGS and the literal markers differ, see marked() in ui_selection.py: {sorted(found ^ known)}"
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
for name in ALL:
    try:
        media["extract"](["log TAILTERM-UI " + name])
    except ValueError as error:
        assert str(error) == f"Missing sheets: {sorted(media['BY_CLASS'][name])}"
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
cp -R ../UITests "$sandbox/ios/"
cd "$sandbox/ios/Scripts"
printf '#!/bin/bash\nexit 0\n' > test-ci.sh
printf '#!/bin/bash\nexit 0\n' > test-code.sh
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
unset GITHUB_STEP_SUMMARY UI_DRAFT
cat > "$sandbox/bin/xcodebuild" <<'SH'
#!/bin/bash
if [[ ${!#} != test ]]; then
    app="$work/DerivedData/Build/Products/Release-iphoneos/Tailterm.app"
    mkdir -p "$app"
    printf %s tech.intrador.tailterm.device > "$app/Tailterm"
    if [[ $scenario == testStorage ]]; then printf %s TrustMemory >> "$app/Tailterm"; fi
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
    killed) kill -KILL "$check_pid"; exit ;;
    failure|retry) exit 42 ;;
esac
# Mark the clips like the UI tests that really run here, whatever was requested.
marks=""
if [[ -z $runs || $runs == */MachineUITests* ]]; then
    if [[ $family == iPad ]]; then marks+=" seeds keys"; else marks+=" add"; fi
fi
if [[ $family == iPad && ( -z $runs || $runs == */WorkspaceUITests* ) ]]; then marks+=" navigation"; fi
if [[ $family == iPad && ( -z $runs || $runs == */WorkspaceWindowUITests* ) ]]; then marks+=" windows"; fi
if [[ -z $runs || $runs == */ConnectionUITests* ]]; then marks+=" connect"; fi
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
        rm device ;;
    'simctl bootstatus'|'simctl status_bar') ;;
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
    'xcresulttool export')
        mkdir -p "${!#}"
        count=51
        if [[ $scenario == few-iPad ]]; then count=50; fi
        if [[ ${!#} == *iPhone ]]; then count=29; fi
        if [[ $scenario == few-iPhone && ${!#} == *iPhone ]]; then count=28; fi
        for ((i = 0; i < count; i++)); do touch "${!#}/$i.png"; done ;;
    *) exit 2 ;;
esac
SH
cat > "$sandbox/bin/git" <<'SH'
#!/bin/bash
for name in $changed; do printf 'ios/UITests/%s.swift\0' "$name"; done
SH
cat > "$sandbox/bin/avconvert" <<'SH'
#!/bin/bash
[[ $1 == --source && $5 == --output ]] && cp "$2" "$6"
SH
chmod +x "$sandbox/bin/"*
export GITHUB_EVENT_NAME=pull_request UI_BASE UI_HEAD UI_DRAFT
UI_BASE=$(printf '%040d' 1)
UI_HEAD=$(printf '%040d' 2)
hosted=TailtermTests
workspace="$hosted TailtermUITests/WorkspaceUITests"
machine="$hosted TailtermUITests/MachineUITests"
both="$machine TailtermUITests/WorkspaceUITests"
connection="$hosted TailtermUITests/ConnectionUITests"
windows="$hosted TailtermUITests/WorkspaceWindowUITests"
phone_clips=add,connect
complete="iPhone all | $phone_clips"$'\n'"iPad all | navigation,keys,seeds,connect,windows"
for scenario in testStorage draft draft-workspace draft-machine draft-both draft-connection draft-windows draft-shared success unmarked few-iPhone few-iPad failure killed creating retry; do
    UI_DRAFT=false
    if [[ $scenario == draft* ]]; then UI_DRAFT=true; fi
    changed=WorkspaceUITests
    tests=$complete videos="add iPad-connect iPhone-connect keys navigation seeds windows"
    case $scenario in
        draft) changed="" videos=""
            tests="iPhone $hosted | direct"$'\n'"iPad $hosted | direct" ;;
        draft-workspace) videos=navigation
            tests="iPhone $workspace | direct"$'\n'"iPad $workspace | navigation" ;;
        draft-machine) changed=MachineUITests videos="add keys seeds"
            tests="iPhone $machine | add"$'\n'"iPad $machine | keys,seeds" ;;
        draft-both) changed="WorkspaceUITests MachineUITests" videos="add keys navigation seeds"
            tests="iPhone $both | add"$'\n'"iPad $both | navigation,keys,seeds" ;;
        draft-connection) changed=ConnectionUITests videos="iPad-connect iPhone-connect"
            tests="iPhone $connection | connect"$'\n'"iPad $connection | connect" ;;
        draft-windows) changed=WorkspaceWindowUITests videos=windows
            tests="iPhone $windows | direct"$'\n'"iPad $windows | windows" ;;
        draft-shared) changed=ListStateUITests ;;
        few-iPhone) tests="iPhone all | $phone_clips" videos="iPhone-connect add" ;;
        failure|killed|retry|unmarked) tests="iPhone all | $phone_clips" videos="" ;;
        creating) tests="" videos="" ;;
    esac
    export scenario changed
    rm -rf -- "$TAILTERM_WORK_ROOT"
    mkdir "$TAILTERM_WORK_ROOT"
    status=0
    ./check.sh "$TAILTERM_WORK_ROOT/results" > "$sandbox/log" 2>&1 || status=$?
    case $scenario in
        testStorage)
            [[ $status == 1 ]]
            grep -q 'Unexpected test storage in Release' "$sandbox/log"
            test ! -e "$TAILTERM_WORK_ROOT/device"
            continue ;;
        draft*|success) expected=0 ;;
        killed|creating) expected=137 ;;
        unmarked|few-*) expected=1 ;;
        *) expected=42 ;;
    esac
    if [[ $status != "$expected" ]]; then cat "$sandbox/log"; exit 1; fi
    # No test server outlives the check, not even one that was killed.
    servers=1
    if [[ $scenario == success || $scenario == draft* || $scenario == few-iPad ]]; then servers=2; fi
    if [[ $scenario == creating ]]; then servers=0; fi
    touch "$TAILTERM_WORK_ROOT/servers"
    [[ $(wc -l < "$TAILTERM_WORK_ROOT/servers") == "$servers" ]]
    while read -r server; do
        # In a container nobody may collect a process that has ended.
        for _ in {1..50}; do grep -qs '^State:.*[^Z] (' "/proc/$server/status" || continue 2; sleep 0.1; done
        echo "The test server outlived $scenario" >&2
        exit 1
    done < "$TAILTERM_WORK_ROOT/servers"
    case $scenario in
        unmarked) grep -q "Missing recordings: \['add', 'connect'\]" "$sandbox/log" ;;
        few-iPhone) grep -q 'Expected at least 29 screenshots for iPhone, exported 28' "$sandbox/log" ;;
        few-iPad) grep -q 'Expected at least 51 screenshots for iPad, exported 50' "$sandbox/log" ;;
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
        if [[ $scenario == success || $scenario == draft* || $scenario == few-iPad ]]; then printf 'create %s\ndelete %s\n' "$pad" "$pad"; fi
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
