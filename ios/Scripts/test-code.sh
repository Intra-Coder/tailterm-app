#!/bin/bash
# test-code.sh APP absent|present: whether an app has the way to the test server.
# Reads every file of the bundle. Function names of Go and type names of Swift survive stripping.
# check.sh asks for "absent" in Release and for "present" in the test build, with one list of
# names, so a name that no longer finds anything fails the check.
set -euo pipefail
export LC_ALL=C
app=$1
wanted=$2
names=(-sample-query -login-off -product-network QueryResolver -sample-machines protectionRequest NewTestConnection TestDialer TestServer TestComposition TestTrustStorage TestWindows TestApprovalPage TAILTERM_TEST_PORTS TAILTERM_STILLNESS)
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
exit "$status"
