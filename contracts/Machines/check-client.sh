#!/usr/bin/env bash
# Run from the repository root after swift build. No package access, no @testable.
set -eu
package=ios/Packages/Machines
modules=${1:-"$(swift build -j 2 --package-path "$package" --show-bin-path)/Modules"}
check() {
    swiftc -swift-version 6 -I "$modules" -I "$package/Sources/COpenSSL" -typecheck - <<SWIFT
import Machines
import Foundation
func client(_ store: TrustStore, _ attempt: TrustAttempt, _ blob: HostKeyBlob,
            _ answer: DiscoveryCandidate, _ adapter: any TrustStorage, _ manual: any MachineStore<[String]>, _ cache: any MachineCacheStorage) async throws {
    $1
}
SWIFT
}
check 'let _ = TrustStore.shared(storage: adapter, manual: manual, cache: cache, unlocked: { true }, hasDrafts: { false })
       let _: UUID = attempt.epoch.persistentID
       let ticket = try await store.verifySeed(attempt, key: blob) { _ in false }
       try await store.commit(answer, ticket: ticket)'
reject() {
    if output=$(check "$1" 2>&1) || ! grep -Fq "$2" <<< "$output"; then
        printf 'Unexpected result for %s\n%s\n' "$1" "$output" >&2
        exit 1
    fi
    echo "Rejected $1"
}
for type in MachineEpoch TrustAttempt TrustOrigin HostKey SeedTicket SeedConsent IdentityConsent ReplacementConsent ResetConsent; do
    case "$type" in
        MachineEpoch) args='persistentID: UUID()' ;;
        TrustOrigin) args='' ;;
        TrustAttempt) args='machine: attempt.machine, epoch: attempt.epoch, scene: attempt.scene, generation: UUID()' ;;
        HostKey) args='algorithm: "ssh-rsa", fingerprint: "forged"' ;;
        *) args='id: UUID()' ;;
    esac
    reject "_ = $type($args)" 'inaccessible'
    reject "_ = try JSONDecoder().decode($type.self, from: Data())" 'Decodable'
done
reject '_ = MachineStanding(machine: attempt.machine, epoch: attempt.epoch, node: nil, keys: [blob])' 'inaccessible'
reject '_ = MachineRoster(standings: [:], listed: nil)' 'inaccessible'
reject 'let removal = try await store.removal(of: attempt.machine)
        try await store.remove(removal) { _, _ in }' 'inaccessible'
reject '_ = HostKeyBlob(bytes: [], algorithm: "ssh-rsa")' 'extra argument'
reject '_ = try JSONDecoder().decode(HostKeyBlob.self, from: Data())' 'Decodable'
reject 'var origin = try await store.origin(of: blob, for: attempt)
        origin?.touched = true' 'inaccessible'
reject 'blob.bytes = []' 'let'
reject 'try await store.commit(answer)' "missing argument for parameter 'ticket'"

reject '_ = TrustStore.shared(manual: manual, cache: cache, unlocked: { true }, hasDrafts: { false })' "missing argument for parameter 'storage'"
reject '_ = TrustStore.shared(storage: adapter, manual: manual, cache: cache, unlocked: { true })' "missing argument for parameter 'hasDrafts'"
reject '_ = InMemoryTrustStorage()' "cannot find 'InMemoryTrustStorage'"
reject '_ = try JSONDecoder().decode(TrustSnapshot.self, from: Data())' 'Decodable'
reject '_ = try TrustWire(TrustSnapshot()).restore()' 'TrustWire'
reject '_ = try adapter.read().state' 'inaccessible'
reject 'try adapter.replace(TrustSnapshot())' 'inaccessible'
