#!/bin/bash
# test-code.sh APP absent|present [release]: scan the app and require its production components.
# Reads every file of the bundle. Function names of Go and type names of Swift survive stripping.
# check.sh asks for "absent" in Release and Prova and for "present" in Debug, with one list of
# names, so a name that no longer finds anything fails the check.
set -euo pipefail
export LC_ALL=C
app=$1
wanted=$2
names=(-sample-machines protectionRequest NewTestConnection TestDialer TestServer TestComposition TestTrustStorage TestWindows TestApprovalPage TAILTERM_TEST_PORTS TAILTERM_STILLNESS)
found() { grep -rqaF -- "$1" "$app"; }
status=0
# Every build has these. Without them the app holds no transport and proves nothing.
for name in tailterm.local/transport.NewConnection TransportDialer; do
    if ! found "$name"; then echo "$name is missing from $app" >&2; status=1; fi
done
for name in "${names[@]}"; do
    if found "$name"; then state=present; else state=absent; fi
    echo "$name is $state"
    if [[ $state != "$wanted" ]]; then status=1; fi
done
# No link opens the app, and it runs from iOS 26 on iPhone and iPad.
python3 -I - "$app/Info.plist" <<'PY' || status=1
import plistlib
import sys

with open(sys.argv[1], "rb") as file:
    info = plistlib.load(file)
wrong = [key for key, ok in [
    ("CFBundleURLTypes", "CFBundleURLTypes" not in info),
    ("MinimumOSVersion", info.get("MinimumOSVersion") == "26.0"),
    ("UIDeviceFamily", sorted(info.get("UIDeviceFamily", [])) == [1, 2]),
    ("CFBundleLocalizations", info.get("CFBundleLocalizations") == ["pt-BR"]),
] if not ok]
if wrong:
    sys.exit("Unexpected in Info.plist: " + ", ".join(wrong))
PY
# The app speaks only Portuguese: a folder of another language at its root is one more.
for folder in "$app"/*.lproj; do
    [[ -e $folder ]] || continue
    case ${folder##*/} in
    pt-BR.lproj | Base.lproj) ;;
    *) echo "Unexpected localization in the app: ${folder##*/}" >&2; status=1 ;;
    esac
done
if found com.apple.developer.associated-domains; then echo "Associated domain in $app" >&2; status=1; fi
if [[ $wanted == absent ]]; then
    if ! grep -qaF -- tech.intrador.tailterm.device "$app/Tailterm"; then
        echo "Device Keychain service missing" >&2
        status=1
    fi
    for name in TrustMemory InMemoryTrustStorage TailtermAccessDoubles SimulatorProbe DiskTrustFixture TAILTERM_PROTECTION_TEST test.tailterm. TailtermUITests XCTestCase; do
        if found "$name"; then echo "Unexpected test storage or test runner: $name" >&2; status=1; fi
    done
    if [[ -n $(find "$app" -name '*TailtermUITests*' -print -quit) ]]; then
        echo "Unexpected test runner in app bundle" >&2
        status=1
    fi
fi
if [[ ${3:-} == release ]]; then
    for name in TailtermProva "Tailterm Prova" tech.intrador.tailterm.prova ProvaUITests; do
        if found "$name"; then echo "Unexpected Prova name in Release: $name" >&2; status=1; fi
    done
fi
exit "$status"
