#!/usr/bin/env bash
# From the repository root, after building RemoteScreen.
set -eu
modules=${1:-"$(swift build --package-path ios/Packages/RemoteScreen --show-bin-path)/Modules"}
typecheck() {
    swiftc -swift-version 6 -I "$modules" -I ios/Packages/Machines/Sources/COpenSSL \
        -I "${modules%/Modules}/CVNC.build" -typecheck - <<SWIFT
import Access
import Machines
import PrivateRoute
import RemoteScreen
func client(_ access: SSHAccess, _ machine: Machine, _ ui: any AccessUI,
            _ attempt: RouteAttempt, _ bytes: LoopbackChannel, _ verified: VerifiedLink) async throws {
    $1
}
SWIFT
}
typecheck 'let route = PrivateRoute(access: access)
           let link = try await route.connect(RouteAttempt(machine), ui: ui)
           _ = await RemoteScreen.open(link)'
reject() {
    if output=$(typecheck "$1" 2>&1) || ! grep -Eq "$2" <<< "$output"; then
        printf 'Unexpected result for %s\n%s\n' "$1" "$output" >&2
        return 1
    fi
    echo "Rejected $1"
}
hidden='inaccessible|cannot be constructed|no accessible initializers|no exact matches|protected by .*SPI'
reject '_ = VerifiedLink()' "$hidden"
reject '_ = verified.consume()' "$hidden|has no member"
reject '_ = LoopbackChannel()' "$hidden"
reject '_ = RouteAttempt(machine, host: "other")' 'extra argument'
reject '_ = RemoteScreen(link: bytes)' "$hidden"
reject '_ = await RemoteScreen.open(bytes)' 'cannot convert'
# The graph of the app stays disconnected until T41/T42.
paths=()
if [[ -f ios/project.yml ]]; then
    paths+=(ios/project.yml)
else
    echo "ios/project.yml does not exist. No app project graph to inspect."
fi
if [[ -d ios/App ]]; then paths+=(ios/App); fi
if (( ${#paths[@]} )); then
    if grep -REn 'PrivateRoute|RemoteScreen|AccessTesting' "${paths[@]}"; then
        exit 1
    else
        [[ $? == 1 ]] || exit 1
    fi
fi
