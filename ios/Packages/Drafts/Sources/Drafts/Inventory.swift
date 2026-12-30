import Foundation

struct Inventory: PrivateValue {
    let codec: Records
    let entries: [Entry]
    let receipts: [UUID: ShadowReceipt]

    var failures: [UnreadableRef] {
        entries.compactMap(\.failure).sorted { $0.id.uuidString < $1.id.uuidString }
    }

    func readable(_ identity: Identity) throws(DraftError) -> [Entry] {
        var result: [Entry] = []
        for entry in entries {
            guard let header = entry.header else { continue }
            do { guard try codec.matches(header, identity) else { continue } }
            catch { throw .storage }
            if let failure = entry.failure { throw failure.reason }
            result.append(entry)
        }
        return result
    }

    func single(_ identity: Identity) throws(DraftError) -> Entry? {
        let copies = try readable(identity)
        guard copies.count <= 1 else { throw .reconciliationRequired }
        return copies.first
    }

    func pendingRecord(_ ref: PendingRef) throws(DraftError) -> (Entry, Payload) {
        let copies = try readable(Identity(ref.scope, ref.original))
        guard let old = copies.first(where: { $0.id == ref.record }),
              let value = old.payload, value.pending == ref.attempt,
              !copies.contains(where: {
                  guard let other = $0.payload?.pending else { return false }
                  return other.id == ref.id && other.binding > ref.attempt.binding
              })
        else { throw .stale }
        return (old, value)
    }

    func notSent(_ ref: PendingRef) throws(DraftError) -> (Entry, Payload) {
        let record = try pendingRecord(ref)
        guard !ref.publishing else { throw .pending }
        return record
    }

    func pending(_ scope: DraftScope, destination: Data?) throws -> PendingInventory {
        var result = PendingInventory()
        for entry in entries {
            guard let header = entry.header else {
                if let failure = entry.failure { result.unattributed.append(failure) }
                continue
            }
            guard try codec.belongs(header, to: scope) else { continue }
            if let destination, try !codec.matches(header, Identity(scope, destination), aliases: true) { continue }
            if let failure = entry.failure { result.unreadable.append(failure) }
            if let attempt = entry.payload?.pending, let path = entry.path {
                let ref = PendingRef(scope: scope, original: path, record: entry.id, attempt: attempt)
                // Interruption after committing the choice can leave the same
                // publication in two envelopes. Only the renewed binding is live.
                if let i = result.pending.firstIndex(where: { $0.id == ref.id && $0.original == path }) {
                    if result.pending[i].attempt.binding < attempt.binding { result.pending[i] = ref }
                } else {
                    result.pending.append(ref)
                }
            }
        }
        return result
    }

    func previousPublication(_ identity: Identity, destination: Data) -> Bool {
        entries.contains { entry in
            guard let source = entry.identity, source.machine == identity.machine,
                  source.epoch != identity.epoch, let attempt = entry.payload?.pending,
                  attempt.publishing else { return false }
            return source.path == identity.path || source.path == destination
                || attempt.destination == identity.path || attempt.destination == destination
        }
    }

    func allow(_ identity: Identity, destination: Data, excluding id: UUID? = nil) throws(DraftError) {
        if previousPublication(identity, destination: destination) { throw .pending }
        let resolved = identity.at(destination)
        for entry in entries where entry.id != id {
            guard let header = entry.header else { continue }
            do {
                guard try codec.matches(header, identity, aliases: true)
                    || codec.matches(header, resolved, aliases: true) else { continue }
            } catch { throw .storage }
            if let failure = entry.failure { throw failure.reason }
            if entry.payload?.pending != nil { throw .pending }
        }
    }
}

extension Inventory {
    /// Carry one distinct possible publication, or require verification first.
    /// Reservations use the same local proof as finishNotSent. Their consumption
    /// is folded into the choice, so validation never writes to the original set.
    func publication(in copies: [Entry], scope: DraftScope, path: Data) throws(DraftError) -> Attempt? {
        var publishing: Attempt?
        for copy in copies {
            guard let attempt = copy.payload?.pending else { continue }
            if !attempt.publishing {
                let ref = PendingRef(scope: scope, original: path, record: copy.id, attempt: attempt)
                _ = try notSent(ref)
            } else if let current = publishing {
                guard current.id == attempt.id else { throw .pending }
                if attempt.binding > current.binding { publishing = attempt }
            } else {
                publishing = attempt
            }
        }
        guard var renewed = publishing else { return nil }
        guard renewed.binding < .max else { throw .invalid }
        // Preserve the ability to retire an exact shadow even if its key
        // disappears between the interrupted choice and verification.
        var shadows = renewed.shadows ?? []
        for copy in copies where copy.payload?.pending?.id == renewed.id {
            shadows.removeAll { $0.record == copy.id }
            do { shadows.append(try ShadowReceipt(copy, codec: codec)) }
            catch { throw .storage }
        }
        renewed.shadows = shadows
        renewed.choice = renewed.binding + 1
        return renewed
    }
}
