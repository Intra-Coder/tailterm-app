#!/usr/bin/env bash
# Run from the repository root after swift build. No package access, no @testable.
set -eu
package=ios/Packages/Access
modules=${1:-"$(swift build -j 2 --package-path "$package" --show-bin-path)/Modules"}
check() {
    swiftc -swift-version 6 -I "$modules" -I ios/Packages/Machines/Sources/COpenSSL -typecheck - <<SWIFT
import Access
import Foundation
import Machines
func client(_ trust: TrustStore, _ resolver: any AddressResolver, _ dialer: any SSHDialer, _ machine: Machine,
            _ ui: any AccessUI, _ link: AuthenticatedLink, _ epoch: MachineEpoch) async throws {
    $1
}
SWIFT
}
check 'let access = SSHAccess(trust: trust, resolver: resolver, dialer: dialer, networks: { nil })
       guard let target = Target(machine) else { return }
       let link = try await access.connect(target, purpose: .session, ui: ui)
       _ = try await link.openPTY()
       _ = await link.end()
       let _: MachineList.Query = access.listQuery { (ui, false) }'
reject() {
    if output=$(check "$1" 2>&1) || ! grep -Eq "$2" <<< "$output"; then
        printf 'Unexpected result for %s\n%s\n' "$1" "$output" >&2
        return 1
    fi
    echo "Rejected $1"
}
hidden='inaccessible|cannot be constructed|no accessible initializers|no exact matches'
jobs=()
# Nobody outside builds an authenticated link, a peer to dial or a page to approve, runs the Seed's
# command, or builds Access without the trust.
reject '_ = AuthenticatedLink(link, machine: link.machine, epoch: epoch, key: link.key)' "$hidden" & jobs+=($!)
reject '_ = TailnetPeer([], machine: link.machine, epoch: epoch)' "$hidden" & jobs+=($!)
reject '_ = ApprovalURL("https://login.tailscale.com/a/1".utf8)' "$hidden" & jobs+=($!)
reject '_ = LoginPurpose.seed' "$hidden" & jobs+=($!)
reject '_ = try await link.run([])' "$hidden" & jobs+=($!)
reject '_ = SSHAccess(resolver: resolver, dialer: dialer, networks: { nil })' "missing argument for parameter 'trust'" & jobs+=($!)
failed=0
for job in "${jobs[@]}"; do wait "$job" || failed=1; done
exit "$failed"
