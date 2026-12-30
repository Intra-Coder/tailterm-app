#!/bin/bash
# test-code.sh APP absent|present [release]: scan the app and require its production components.
# Reads every file of the bundle. Function names of Go and type names of Swift survive stripping.
# check.sh asks for "absent" in Release and Prova and for "present" in Debug, with one list of
# names, so a name that no longer finds anything fails the check.
set -euo pipefail
export LC_ALL=C
app=$1
wanted=$2
names=(-sample-fail-first-activation -sample-approvals -sample-held-query query-again seed-question-queued approval-search approval-session search-waiting search-deferred -sample-query -login-off -product-network QueryResolver -sample-machines protectionRequest NewTestConnection TestDialer TestServer TestComposition TestTrustStorage TestWindows TestApprovalPage TAILTERM_TEST_PORTS TAILTERM_STILLNESS)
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
