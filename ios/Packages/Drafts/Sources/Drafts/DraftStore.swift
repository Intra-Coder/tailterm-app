import Foundation
import Machines

/// One actor per installation. Disk and key adapters are synchronous. Nothing can
/// suspend between validating the inventory and replacing a complete record.
public actor DraftStore {
    private let queue = DiskQueue("tailterm.drafts")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let disk: any DraftDisk
    private let installation: UUID
    private let keys: @Sendable () throws -> KeyRing
    private struct Opening {
        let generation: DraftGeneration
        var record: UUID?
        /// The first write of an opening without a copy creates this record.
        let reserved: UUID
        var publishedBase: Version?
    }
    private var openings: [Identity: Opening] = [:]
    private struct Grant {
        let id: UUID
        let inventory: [UnreadableRef]
        let shown: [UnreadableRef]
    }
    private var consent: Grant?

    init(disk: any DraftDisk, installation: UUID, keys: @escaping @Sendable () throws -> KeyRing) {
        self.disk = disk
        self.installation = installation
        self.keys = keys
    }

    /// One reserved pair per generation, oldest first. nil is a proved
    /// loss of that individual key. Throw on a transient or unknown status.
    public static func open(
        directory: URL, installation: UUID,
        generations: @escaping @Sendable () throws -> [(index: Data?, content: Data?)]
    ) throws -> DraftStore {
        DraftStore(disk: LateFolder(directory), installation: installation) {
            let pairs: [(index: Data?, content: Data?)]
            do { pairs = try generations() } catch { throw DraftError.unavailableNow }
            guard !pairs.isEmpty, pairs.last?.index != nil, pairs.last?.content != nil else {
                throw DraftError.unavailableNow
            }
            let active = UInt64(pairs.count)
            var ring = KeyRing(index: [:], content: [:], activeIndex: active, activeContent: active)
            for (offset, pair) in pairs.enumerated() {
                let generation = UInt64(offset + 1)
                ring.index[generation] = pair.index.map(KeyState.available) ?? .lost
                ring.content[generation] = pair.content.map(KeyState.available) ?? .lost
            }
            return ring
        }
    }

    private func scan() throws(DraftError) -> Inventory {
        do {
            let codec = try Records(installation: installation, keys: keys())
            try codec.keys.validate()
            return try codec.inventory(disk.snapshot())
        } catch DraftError.unavailableNow { throw .unavailableNow }
        catch { throw .storage }
    }

    public func pending(_ scope: DraftScope, destination: Data? = nil) throws(DraftError) -> PendingInventory {
        do { return try scan().pending(scope, destination: destination) }
        catch { throw .storage }
    }

    public func hasPreviousPublication(_ scope: DraftScope, path: Data, destination: Data) throws(DraftError) -> Bool {
        guard Identity.absolute(path), Identity.absolute(destination) else { throw .invalid }
        return try scan().previousPublication(Identity(scope, path), destination: destination)
    }

    public func unreadableCopies() throws(DraftError) -> [UnreadableRef] {
        try scan().failures
    }

    public func requestDiscard(ask: @Sendable ([UnreadableRef]) async -> Bool) async throws(DraftError) -> DiscardConsent {
        let inventory = try unreadableCopies()
        guard !inventory.isEmpty else { throw .stale }
        let shown = inventory.filter { $0.reason == .lost || $0.reason == .damaged }
        guard !shown.isEmpty else {
            throw inventory.contains { $0.reason == .newerFormat } ? .newerFormat : .unavailableNow
        }
        guard await ask(shown) else { throw .declined }
        guard !Task.isCancelled, try unreadableCopies() == inventory else { throw .stale }
        let grant = DiscardConsent(id: UUID())
        consent = Grant(id: grant.id, inventory: inventory, shown: shown)
        return grant
    }

    public func discardUnreadable(_ grant: DiscardConsent) throws(DraftError) {
        guard let approved = consent, grant.id == approved.id else { throw .stale }
        consent = nil
        guard try unreadableCopies() == approved.inventory else { throw .stale }
        for item in approved.shown {
            openings = openings.filter { $0.value.record != item.id }
            try delete(item.id)
        }
    }

    /// Internal until Machines can authorize the exact inventory under a removal reservation.
    @discardableResult
    func removeAll(_ scope: DraftScope) throws(DraftError) -> RemovalRemainder {
        let snapshot = try scan()
        do {
            let owned = try snapshot.entries.filter {
                guard let header = $0.header else { return false }
                return try snapshot.codec.belongs(header, to: scope)
            }
            openings = openings.filter { $0.value.generation.scope != scope }
            for item in owned { try delete(item.id) }
            let removed = Set(owned.map(\.id))
            return RemovalRemainder(unattributed: snapshot.entries.filter {
                                        $0.identity == nil && !removed.contains($0.id)
                                    }.count,
                                    otherEpochs: snapshot.entries.filter {
                                        $0.identity?.machine == scope.machine.name && $0.identity?.epoch != scope.persistentID
                                    }.count)
        } catch { throw .storage }
    }


    /// nil means the registration ledger could not be read, never an empty ledger.
    public func savedDrafts(current: [MachineID: MachineEpoch]?) throws(DraftError) -> [SavedDraft] {
        guard let current else { throw .unavailableNow }
        return try scan().entries.compactMap { $0.saved(excluding: current) }
    }

    /// The caller supplies the live registrations again after the confirmation.
    public func discardSaved(_ shown: SavedDraft, current: @Sendable () -> [MachineID: MachineEpoch]?,
                             confirm: @Sendable (SavedDraft) async -> Bool) async throws(DraftError) {
        guard let registrations = current() else { throw .unavailableNow }
        guard shown.text != nil,
              try savedDrafts(current: registrations).contains(where: { $0.reference == shown.reference })
        else { throw .stale }
        guard await confirm(shown) else { throw .declined }
        guard let latest = current() else { throw .unavailableNow }
        let snapshot = try scan()
        guard !Task.isCancelled,
              let record = snapshot.entries.first(where: { $0.reference == shown.reference }),
              record.saved(excluding: latest) != nil, let identity = record.identity
        else { throw .stale }
        if let value = record.payload, var attempt = value.pending, attempt.publishing {
            guard attempt.binding < .max else { throw .invalid }
            attempt.choice = attempt.binding + 1
            let erased = Payload(edit: nil, pending: attempt, erasedRevision: value.revision)
            _ = try commit(erased, at: identity, replacing: record, in: snapshot)
        } else {
            try delete(record.id)
        }
        openings[identity] = nil
    }

    public func copies(_ scope: DraftScope, path: Data) throws(DraftError) -> [Draft] {
        let identity = Identity(scope, path)
        return try scan().readable(identity).compactMap { entry in
            entry.payload?.draft(for: scope, path: path, reference: entry.reference)
        }
    }

    /// Called only after Editor confirms the exact set shown. A continuation
    /// belongs to the selected copy and can change only its text.
    public func reconcile(_ scope: DraftScope, path: Data, seen: [DraftCopyRef],
                          keeping selected: DraftCopyRef, continuation: String? = nil) throws(DraftError) -> DraftOpen {
        try resolve(scope, path: path, seen: seen, selected: selected, continuation: continuation, memory: nil)
    }

    /// Independent text, including its own base and line endings. There is no
    /// source record to overwrite, so publish a fresh record before any unlink.
    public func reconcile(_ scope: DraftScope, path: Data, seen: [DraftCopyRef],
                          using memory: Edit) throws(DraftError) -> DraftOpen {
        try resolve(scope, path: path, seen: seen, selected: nil, continuation: nil, memory: memory)
    }

    private func resolve(_ scope: DraftScope, path: Data, seen: [DraftCopyRef], selected: DraftCopyRef?,
                         continuation: String?, memory: Edit?) throws(DraftError) -> DraftOpen {
        let identity = Identity(scope, path)
        let snapshot = try scan()
        let copies = try snapshot.readable(identity)
        guard !copies.isEmpty, seen.count == copies.count,
              Set(seen) == Set(copies.map(\.reference)) else { throw .stale }
        let winner = copies.first(where: { $0.reference == selected })
        guard let source = memory ?? winner?.payload?.edit else { throw .stale }
        var pending = try snapshot.publication(in: copies, scope: scope, path: path)
        if let attempt = pending {
            let original = winner?.payload?.pending
            pending?.detached = original?.id != attempt.id || original?.detached == true
        }
        let revision = max(source.revision, copies.compactMap { $0.payload?.revision }.max() ?? 0)
        guard revision < .max else { throw .invalid }
        let edit = Edit(text: continuation ?? source.text, crlf: source.crlf, finalNewline: source.finalNewline,
                        base: source.base, revision: revision + 1)
        let resolved = Payload(edit: edit, pending: pending)
        // The atomic replacement is the first destructive step. A crash or
        // unlink failure may leave extra readable copies for a fresh choice.
        _ = try commit(resolved, at: identity, replacing: winner, in: snapshot)
        openings[identity] = nil
        for copy in copies where copy.id != winner?.id { try delete(copy.id) }
        return try load(scope, path: path)
    }

    public func load(_ scope: DraftScope, path: Data) throws(DraftError) -> DraftOpen {
        guard Identity.absolute(path) else { throw .invalid }
        let identity = Identity(scope, path)
        openings[identity] = nil
        let stored = try scan().single(identity)
        let generation = DraftGeneration(scope: scope, path: path)
        let record = stored?.id ?? UUID()
        openings[identity] = Opening(generation: generation, record: stored?.id, reserved: record)
        let draft = stored.flatMap { $0.payload?.draft(for: scope, path: path, reference: $0.reference) }
        return DraftOpen(draft: draft, origin: DraftOrigin(record: record), generation: generation)
    }

    private func current(_ generation: DraftGeneration) throws(DraftError) -> Identity {
        let identity = Identity(generation.scope, generation.path)
        guard openings[identity]?.generation == generation else { throw .stale }
        return identity
    }

    private func existing(_ identity: Identity, in snapshot: Inventory) throws(DraftError) -> Entry? {
        let entry = try snapshot.single(identity)
        guard entry?.id == openings[identity]?.record else { throw .stale }
        return entry
    }

    private func commit(_ payload: Payload, at identity: Identity, replacing entry: Entry?,
                        in snapshot: Inventory, creating fresh: UUID = UUID()) throws(DraftError) -> UUID {
        let id = entry?.id ?? fresh
        let bytes: Data
        do { bytes = try snapshot.codec.seal(payload, identity: identity, id: id) }
        catch let error as DraftError { throw error }
        catch { throw .storage }
        do { try disk.write(bytes, id: id, new: entry == nil) }
        catch { throw .storage }
        if entry == nil { openings[identity]?.record = id }
        return id
    }

    private func delete(_ id: UUID) throws(DraftError) {
        do { try disk.remove(id) } catch { throw .storage }
    }

    @discardableResult
    public func store(_ edit: Edit, generation: DraftGeneration) throws(DraftError) -> DraftOrigin {
        let identity = try current(generation)
        let snapshot = try scan()
        guard let reserved = openings[identity]?.reserved else { throw .stale }
        let old = try existing(identity, in: snapshot)
        if let prior = old?.payload?.edit, edit.revision <= prior.revision { throw .stale }
        var latest = edit
        // Keystrokes queued before the acknowledgement still belong to this
        // opening. Keep them, but never undo the acknowledged remote version.
        if let confirmed = openings[identity]?.publishedBase { latest.base = confirmed }
        let next = Payload(edit: latest, pending: old?.payload?.pending)
        return try DraftOrigin(record: commit(next, at: identity, replacing: old, in: snapshot, creating: reserved))
    }

    /// The caller names the copy it wrote or showed. An opening alone, which
    /// may have just found an unknown copy, is not enough to delete one.
    public func discard(_ origin: DraftOrigin, revision: UInt64, generation: DraftGeneration) throws(DraftError) {
        let identity = try current(generation)
        guard let old = try existing(identity, in: scan()), let payload = old.payload,
              old.id == origin.record, payload.revision == revision else { throw .stale }
        guard payload.pending == nil else { throw .pending }
        try delete(old.id)
        openings[identity] = nil
    }

    func beginSave(_ edit: Edit, destination: Data, host: HostKeyBlob, sentHash: Data,
                   generation: DraftGeneration) throws(DraftError) -> PendingRef {
        let identity = try current(generation)
        guard Identity.absolute(destination) else { throw .invalid }
        guard let reserved = openings[identity]?.reserved else { throw .stale }
        let snapshot = try scan()
        let old = try existing(identity, in: snapshot)
        try snapshot.allow(identity, destination: destination)
        if let prior = old?.payload?.edit, prior != edit && prior.revision >= edit.revision { throw .stale }
        if let confirmed = openings[identity]?.publishedBase, confirmed != edit.base { throw .stale }
        let attempt = Attempt(destination: destination, host: Data(host.bytes), base: edit.base,
                              sentHash: sentHash, revision: edit.revision)
        let record = try commit(Payload(edit: edit, pending: attempt), at: identity, replacing: old, in: snapshot,
                                creating: reserved)
        return PendingRef(scope: generation.scope, original: identity.path, record: record, attempt: attempt)
    }

    func markPublishing(_ ref: PendingRef, generation: DraftGeneration) throws(DraftError) {
        let identity = try current(generation)
        guard ref.scope == generation.scope, ref.original == generation.path, !ref.publishing else { throw .stale }
        let snapshot = try scan()
        guard try existing(identity, in: snapshot)?.id == ref.record else { throw .stale }
        let (old, value) = try snapshot.pendingRecord(ref)
        try snapshot.allow(identity, destination: ref.destination, excluding: old.id)
        var next = value
        next.pending?.publishing = true
        _ = try commit(next, at: identity, replacing: old, in: snapshot)
    }

    /// Prove the absence of the durable publishing mark and consume the reservation
    /// in the same actor turn. A late mark can no longer find this attempt.
    func finishNotSent(_ ref: PendingRef) throws(DraftError) {
        let snapshot = try scan()
        let (old, value) = try snapshot.notSent(ref)
        _ = try commit(Payload(edit: value.edit), at: Identity(ref.scope, ref.original),
                       replacing: old, in: snapshot)
    }

    private func retireHiddenShadows(_ attempt: Attempt, in snapshot: Inventory) throws(DraftError) {
        for receipt in attempt.shadows ?? [] {
            guard snapshot.entries.contains(where: {
                $0.failure != nil && $0.id == receipt.record && $0.reference.fingerprint == receipt.fingerprint
            }) else { continue }
            if snapshot.receipts[receipt.marker] == receipt { continue }
            do { try disk.write(JSONEncoder().encode(receipt), id: receipt.marker, new: true) }
            catch { throw .storage }
        }
    }

    private func clearShadows(of attempt: Attempt, keeping old: Entry, identity: Identity,
                              copies: [Entry], in snapshot: Inventory, result: SaveEvidence.Result? = nil) throws(DraftError) {
        // Clear shadows first. On interruption the authoritative attempt still
        // exists and can be verified again. Never redirect another editor.
        for copy in copies where copy.id != old.id && copy.payload?.pending?.id == attempt.id {
            if var edit = copy.payload?.edit {
                if case .published(let version) = result, copy.payload?.pending?.detached != true {
                    edit.base = version
                }
                _ = try commit(Payload(edit: edit), at: identity, replacing: copy, in: snapshot)
            } else {
                try delete(copy.id)
            }
        }
        try retireHiddenShadows(attempt, in: snapshot)
    }

    func finishPrevious(_ proof: PreviousVerification, choice: RecordedChoice) throws(DraftError) {
        guard proof == choice.verification else { throw .stale }
        let snapshot = try scan()
        guard let old = snapshot.entries.first(where: { $0.reference == proof.copy }),
              let identity = old.identity, identity.machine == proof.current.machine.name,
              identity.epoch != proof.current.persistentID,
              let value = old.payload, let attempt = value.pending, attempt.publishing, attempt.id == proof.attempt
        else { throw .stale }
        let copies = try snapshot.readable(identity)
        guard !copies.contains(where: {
            guard let other = $0.payload?.pending else { return false }
            return other.id == attempt.id && other.binding > attempt.binding
        }) else { throw .stale }
        try clearShadows(of: attempt, keeping: old, identity: identity, copies: copies, in: snapshot)
        if let edit = value.edit {
            _ = try commit(Payload(edit: edit), at: identity, replacing: old, in: snapshot)
        } else {
            try delete(old.id)
        }
    }

    func finishSave(_ ref: PendingRef, evidence: SaveEvidence) throws(DraftError) {
        guard evidence.attempt == ref, ref.publishing else { throw .stale }
        let snapshot = try scan()
        let (old, value) = try snapshot.pendingRecord(ref)
        let identity = Identity(ref.scope, ref.original)
        let copies = try snapshot.readable(identity)
        if case .published(let version) = evidence.result, version.sha256 != ref.sentHash { throw .stale }
        try clearShadows(of: ref.attempt, keeping: old, identity: identity, copies: copies, in: snapshot, result: evidence.result)
        guard var edit = value.edit else { throw .stale }
        if case .published(let version) = evidence.result, ref.attempt.detached != true {
            if copies.count == 1 && edit.revision == ref.revision {
                try delete(old.id)
                openings[identity] = nil
                return
            }
            edit.base = version
        }
        _ = try commit(Payload(edit: edit), at: identity, replacing: old, in: snapshot)
        if case .published = evidence.result, ref.attempt.detached != true, openings[identity]?.record == old.id {
            openings[identity]?.publishedBase = edit.base
        }
    }
}
