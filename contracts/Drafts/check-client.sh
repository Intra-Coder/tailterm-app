#!/usr/bin/env bash
# Run after swift test from the repository root, as a normal client of Drafts.
set -eu
package=ios/Packages/Drafts
modules="$(swift build -j 2 --package-path "$package" --show-bin-path)/Modules"
check_client() {
    swiftc -swift-version 6 -I "$modules" -I "$package/Sources/CDraftCrypto" \
        -I ios/Packages/Machines/Sources/COpenSSL -typecheck - <<SWIFT
import Drafts
import Foundation
func client(_ store: DraftStore, _ scope: DraftScope, _ path: Data,
            _ edit: Edit, _ pending: PendingRef) async throws {
    $1
}
SWIFT
}
check_client 'let opened = try await store.load(scope, path: path)
              try await store.store(edit, generation: opened.generation)
              _ = try await store.pending(scope, destination: path)
              let copies = try await store.copies(scope, path: path)
              if let selected = copies.first {
                  _ = try await store.reconcile(scope, path: path, seen: copies.map(\.reference),
                                                keeping: selected.reference, continuation: edit.text)
                  _ = try await store.reconcile(scope, path: path, seen: copies.map(\.reference), using: edit)
              }'
reject_client() {
    if output=$(check_client "$1" 2>&1) || ! grep -Fq "$2" <<< "$output"; then
        printf 'Unexpected result for %s\n%s\n' "$1" "$output" >&2
        exit 1
    fi
    echo "Rejected $1"
}
reject_client '_ = DraftGeneration(scope: scope, path: path)' 'inaccessible'
reject_client '_ = DiscardConsent(id: UUID())' 'inaccessible'
reject_client 'try await store.finishSave(pending.id)' 'inaccessible'
reject_client '_ = SaveEvidence(attempt: pending, result: .rejected)' "cannot find 'SaveEvidence'"
reject_client 'try await store.removeAll(scope) { _ in nil }' 'cannot convert'
reject_client '_ = DraftInventory(machine: scope.machine, scope: scope, records: [], texts: 0, uncertain: [], unreadable: 0, unattributed: 0)' 'inaccessible'
reject_client 'var ref = pending; ref.original = path' 'inaccessible'
reject_client '_ = RecordedChoice(verification: pending)' "cannot find 'RecordedChoice'"
reject_client '_ = DraftCopyRef(record: UUID(), fingerprint: Data())' 'inaccessible'
for type in DraftScope DraftGeneration DiscardConsent PendingRef DraftCopyRef; do
    reject_client "_ = try JSONDecoder().decode($type.self, from: path)" 'Decodable'
done
