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
    /// Without the last pair the saved texts still open, and none is written.
    public static func open(
        directory: URL, installation: UUID,
        generations: @escaping @Sendable () throws -> [(index: Data?, content: Data?)]
    ) throws -> DraftStore {
        DraftStore(disk: LateFolder(directory), installation: installation) { try ring(generations) }
    }

    /// Whether every saved text can be opened now. Changes nothing, and needs no store.
    public static func allReadable(
        directory: URL, installation: UUID, generations: () throws -> [(index: Data?, content: Data?)]
    ) throws -> Bool {
        let codec = try Records(installation: installation, keys: ring(generations))
        try codec.keys.validate()
        return try codec.inventory(DraftFolder.snapshot(of: directory)).failures.isEmpty
    }

    private static func ring(_ generations: () throws -> [(index: Data?, content: Data?)]) throws -> KeyRing {
        let pairs: [(index: Data?, content: Data?)]
        do { pairs = try generations() } catch { throw DraftError.unavailableNow }
        guard !pairs.isEmpty else { throw DraftError.unavailableNow }
        let active = UInt64(pairs.count)
        var ring = KeyRing(index: [:], content: [:], activeIndex: active, activeContent: active)
        for (offset, pair) in pairs.enumerated() {
            let generation = UInt64(offset + 1)
            ring.index[generation] = pair.index.map(KeyState.available) ?? .lost
            ring.content[generation] = pair.content.map(KeyState.available) ?? .lost
        }
        return ring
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
        catch DraftError.unavailableNow { throw .unavailableNow }
        catch { throw .storage }
    }

    /// Every uncertain save that keeps this file of the visited Machine from being saved.
    public func blocking(_ visitor: MachineStanding, path: Data, destination: Data) throws(DraftError) -> [BlockingSave] {
        guard Identity.absolute(path), Identity.absolute(destination) else { throw .invalid }
        return try scan().blocking(visitor, path: path, destination: destination).compactMap(\.shown)
    }

    /// nil means unknown: the trust or the registrations could not be read.
    public func uncertainSaves(_ roster: MachineRoster?) throws(DraftError) -> [UncertainSave] {
        guard let roster else { throw .unavailableNow }
        return try scan().uncertainSaves(roster)
    }

    /// For the question of a replacement. nil when it cannot be known now.
    public func hasDrafts(_ machine: MachineID, _ epoch: MachineEpoch) -> Bool? {
        guard let snapshot = try? scan() else { return nil }
        return try? !snapshot.owned(by: DraftScope(machine: machine, epoch: epoch)).isEmpty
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

    /// What the removal of a Machine will erase and keep. The set shown is the only one it erases.
    public func inventory(_ removal: Removal, roster: MachineRoster?) throws(DraftError) -> DraftInventory {
        guard let roster else { throw .unavailableNow }
        let machine = removal.machine
        // Read before or after another machine took the name: what one of them counts is not of the other.
        guard roster.standings[machine]?.epoch == removal.epoch else { throw .stale }
        let snapshot = try scan()
        // Without an epoch there are no current drafts, as when an interrupted removal is finished.
        let scope = roster.standings[machine].map { DraftScope(machine: machine, epoch: $0.epoch) }
        let owned = try scope.map { scope throws(DraftError) in try snapshot.owned(by: scope) } ?? []
        return DraftInventory(machine: machine, scope: scope, records: Set(owned.map(\.reference)),
                              texts: owned.filter { $0.payload?.edit != nil }.count,
                              uncertain: snapshot.uncertainSaves(roster).filter { $0.machine == machine },
                              unreadable: owned.filter { $0.failure != nil }.count,
                              unattributed: snapshot.unattributed(besides: owned))
    }

    /// Runs inside the removal in Machines, after the last touch. Erases the text of the current
    /// drafts. A save that may have happened stays without it, and so does what cannot be read and
    /// may hold one: both keep blocking the same file. Interrupted, it is asked and done again.
    /// `.stale` says that nothing was erased. After the first change the only failure is `.storage`.
    /// `epoch` is `TrustStore.currentEpoch`, asked here and before each record because a replacement may have come in the
    /// wait before this turn: what it leaves behind is a saved draft, and keeps its text.
    @discardableResult
    public func removeAll(_ shown: DraftInventory,
                          epoch: @Sendable (MachineID) throws -> MachineEpoch?) throws(DraftError) -> RemovalRemainder {
        func check(_ failure: DraftError) throws(DraftError) {
            let now: MachineEpoch?
            do { now = try epoch(shown.machine) } catch { throw failure == .stale ? .unavailableNow : failure }
            guard now == shown.scope?.epoch else { throw failure }
        }
        let snapshot = try scan()
        // Only after the reading: a replacement during it leaves saved drafts, which keep their text.
        try check(.stale)
        let owned = try shown.scope.map { scope throws(DraftError) in try snapshot.owned(by: scope) } ?? []
        guard Set(owned.map(\.reference)) == shown.records else { throw .stale }
        openings = openings.filter { $0.value.generation.scope != shown.scope }
        let earlier = snapshot.entries.filter {
            $0.identity?.machine == shown.machine.name && $0.identity?.epoch != shown.scope?.persistentID
        }
        var uncertain = Set(earlier.filter { $0.payload?.edit == nil }.compactMap { $0.payload?.pending?.id })
        var unreadable = 0
        for (index, item) in owned.enumerated() {
            if index > 0 { try check(.storage) }
            if let value = item.payload, let identity = item.identity, let attempt = value.pending, attempt.publishing {
                uncertain.insert(attempt.id)
                guard value.edit != nil else { continue }
                do { _ = try eraseText(of: value, attempt, at: identity, replacing: item, in: snapshot) }
                catch { throw .storage }
            } else if let reason = item.failure?.reason,
                      ![.lost, .damaged].contains(reason) || item.header?.destination != nil {
                unreadable += 1
            } else { try delete(item.id) }
        }
        return RemovalRemainder(
            uncertain: uncertain.count, unreadable: unreadable,
            unattributed: snapshot.unattributed(besides: owned),
            otherEpochs: earlier.filter { $0.payload?.edit != nil }.count)
    }

    private func eraseText(of value: Payload, _ attempt: Attempt, at identity: Identity, replacing record: Entry,
                           in snapshot: Inventory) throws(DraftError) -> UUID {
        guard attempt.binding < .max else { throw .invalid }
        var kept = attempt
        kept.choice = attempt.binding + 1
        return try commit(Payload(edit: nil, pending: kept, erasedRevision: value.revision),
                          at: identity, replacing: record, in: snapshot)
    }

    /// nil means the trust or the registrations could not be read, never that there are none.
    public func savedDrafts(_ roster: MachineRoster?) throws(DraftError) -> [SavedDraft] {
        guard let roster else { throw .unavailableNow }
        return try scan().entries.compactMap { $0.saved(outside: roster) }
    }

    /// The caller supplies the live registrations again after the confirmation.
    public func discardSaved(_ shown: SavedDraft, roster: @Sendable () async -> MachineRoster?,
                             confirm: @Sendable (SavedDraft) async -> Bool) async throws(DraftError) {
        guard shown.text != nil,
              try await savedDrafts(roster()).contains(where: { $0.reference == shown.reference })
        else { throw .stale }
        guard await confirm(shown) else { throw .declined }
        guard let latest = await roster() else { throw .unavailableNow }
        let snapshot = try scan()
        guard !Task.isCancelled,
              let record = snapshot.entries.first(where: { $0.reference == shown.reference }),
              record.saved(outside: latest) != nil, let identity = record.identity
        else { throw .stale }
        if let value = record.payload, let attempt = value.pending, attempt.publishing {
            _ = try eraseText(of: value, attempt, at: identity, replacing: record, in: snapshot)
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

    /// Whether this record still keeps a text, even hidden by a missing key.
    /// Throws when nobody can tell.
    public func holds(_ origin: DraftOrigin) throws(DraftError) -> Bool {
        try scan().entries.contains { entry in
            guard entry.id == origin.record else { return false }
            guard let failure = entry.failure else { return entry.payload?.edit != nil }
            return failure.reason != .lost && failure.reason != .damaged
        }
    }

    /// Called only after Editor confirms the exact set shown. A continuation
    /// belongs to the selected copy and can change only its text.
    public func reconcile(_ scope: DraftScope, path: Data, seen: [DraftCopyRef],
                          keeping selected: DraftCopyRef, continuation: String? = nil) throws(DraftError) -> DraftOpen {
        try choose(scope, path: path, seen: seen, keeping: selected, continuation: continuation).complete()
    }

    /// Like reconcile, but tells how far a failed choice went.
    public func choose(_ scope: DraftScope, path: Data, seen: [DraftCopyRef],
                       keeping selected: DraftCopyRef, continuation: String? = nil) throws(DraftError) -> DraftChoice {
        try resolve(scope, path: path, seen: seen, selected: selected, continuation: continuation, memory: nil)
    }

    /// Independent text, including its own base and line endings. There is no
    /// source record to overwrite, so publish a fresh record before any unlink.
    public func reconcile(_ scope: DraftScope, path: Data, seen: [DraftCopyRef],
                          using memory: Edit) throws(DraftError) -> DraftOpen {
        try choose(scope, path: path, seen: seen, using: memory).complete()
    }

    public func choose(_ scope: DraftScope, path: Data, seen: [DraftCopyRef],
                       using memory: Edit) throws(DraftError) -> DraftChoice {
        try resolve(scope, path: path, seen: seen, selected: nil, continuation: nil, memory: memory)
    }

    private func resolve(_ scope: DraftScope, path: Data, seen: [DraftCopyRef], selected: DraftCopyRef?,
                         continuation: String?, memory: Edit?) throws(DraftError) -> DraftChoice {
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
        let id = winner?.id ?? UUID()
        let chosen = ChosenCopy(origin: DraftOrigin(record: id), edit: edit, pending: pending.map {
            PendingRef(scope: scope, original: path, record: id, attempt: $0)
        })
        do {
            _ = try commit(resolved, at: identity, replacing: winner, in: snapshot, creating: id)
            openings[identity] = nil
            for copy in copies where copy.id != winner?.id { try delete(copy.id) }
        } catch {
            // Sealing fails before the disk is touched, with its own reason.
            guard error == .storage else { throw error }
            // The write may have landed with only its confirmation missing. A key
            // lost meanwhile may hide a record, so compare with the files too.
            guard let found = try? scan().readable(identity), let files = try? disk.snapshot(),
                  (copies.map(\.id) + [id]).allSatisfy({ item in
                      files[item] == nil || found.contains { $0.id == item }
                  }) else {
                openings[identity] = nil
                return .unknown(chosen, error)
            }
            guard found.contains(where: { $0.id == id && $0.reference != winner?.reference }) else {
                guard Set(found.map(\.reference)) == Set(seen) else {
                    openings[identity] = nil
                    return .unknown(chosen, error)
                }
                throw error
            }
            openings[identity] = nil
            if found.count > 1 {
                return .leftovers(chosen, found.compactMap {
                    $0.payload?.draft(for: scope, path: path, reference: $0.reference)
                }, error)
            }
        }
        do {
            let opening = try load(scope, path: path)
            // Without its index key the record is hidden, not gone. Another copy
            // may have come into reach instead, and nobody chose that one.
            guard let draft = opening.draft, opening.origin == chosen.origin, draft.edit == edit else {
                openings[identity] = nil
                return .unread(chosen, .unavailableNow)
            }
            return .done(opening)
        } catch { return .unread(chosen, error) }
    }

    /// Whether there is a record, without taking it from the window that opened it.
    public func hasDraft(_ scope: DraftScope, path: Data) throws(DraftError) -> Bool {
        guard Identity.absolute(path) else { throw .invalid }
        return try scan().single(Identity(scope, path)) != nil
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
        var pending = old?.payload?.pending
        // Its text was erased, so what is typed now never continues what was sent.
        if old?.payload?.erasedRevision != nil { pending?.detached = true }
        let next = Payload(edit: latest, pending: pending)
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
                   to visitor: MachineStanding, generation: DraftGeneration) throws(DraftError) -> PendingRef {
        let identity = try current(generation)
        guard Identity.absolute(destination) else { throw .invalid }
        guard identity.belongs(to: visitor), visitor.keys.contains(host) else { throw .stale }
        guard let reserved = openings[identity]?.reserved else { throw .stale }
        let snapshot = try scan()
        let old = try existing(identity, in: snapshot)
        try snapshot.allow(identity, destination: destination, by: visitor)
        if let prior = old?.payload?.edit, prior != edit && prior.revision >= edit.revision { throw .stale }
        if let confirmed = openings[identity]?.publishedBase, confirmed != edit.base { throw .stale }
        let attempt = Attempt(destination: destination, host: Data(host.bytes), base: edit.base,
                              sentHash: sentHash, revision: edit.revision, node: visitor.node)
        let record = try commit(Payload(edit: edit, pending: attempt), at: identity, replacing: old, in: snapshot,
                                creating: reserved)
        return PendingRef(scope: generation.scope, original: identity.path, record: record, attempt: attempt)
    }

    func markPublishing(_ ref: PendingRef, to visitor: MachineStanding, generation: DraftGeneration) throws(DraftError) {
        let identity = try current(generation)
        guard ref.scope == generation.scope, ref.original == generation.path, !ref.publishing,
              identity.belongs(to: visitor), visitor.keys.contains(ref.host) else { throw .stale }
        let snapshot = try scan()
        guard try existing(identity, in: snapshot)?.id == ref.record else { throw .stale }
        let (old, value) = try snapshot.pendingRecord(ref)
        try snapshot.allow(identity, destination: ref.destination, by: visitor, excluding: old.id)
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

    /// Another machine under this name, another name of the Machine or only the same key: nobody can
    /// say whether that was saved. The choice frees this file, in this Machine and epoch, from this
    /// one attempt. The attempt stays, and keeps blocking everybody else that it recognizes.
    func finishPrevious(_ proof: PreviousVerification, choice: RecordedChoice) throws(DraftError) {
        guard proof == choice.verification else { throw .stale }
        let visitor = proof.visitor
        let snapshot = try scan()
        let blocked = snapshot.blocking(visitor, path: proof.path, destination: proof.destination)
        guard let live = blocked.first(where: { $0.entry.reference == proof.copy }), live.attempt.id == proof.attempt,
              !live.concludes, let value = live.entry.payload else { throw .stale }
        let copies = try snapshot.readable(live.source)
        guard !copies.contains(where: {
            guard let other = $0.payload?.pending else { return false }
            return other.id == live.attempt.id && other.binding > live.attempt.binding
        }) else { throw .stale }
        var kept = live.attempt
        kept.choices = Array(snapshot.choices(for: kept.id).union([
            Attempt.Choice(machine: visitor.machine.name, epoch: visitor.epoch.persistentID, destination: proof.destination)
        ])).sorted { $0.machine < $1.machine }
        guard live.source.belongs(to: visitor) else {
            var next = value
            next.pending = kept
            _ = try commit(next, at: live.source, replacing: live.entry, in: snapshot)
            return
        }
        // The attempt is in the way of this very file, so it goes apart, without the text, before it
        // leaves here. Interrupted in between, the same choice finishes.
        if !snapshot.entries.contains(where: { $0.payload?.pending?.id == kept.id && $0.identity?.belongs(to: visitor) == false }) {
            kept.shadows = nil
            _ = try commit(Payload(edit: nil, pending: kept, erasedRevision: value.revision),
                           at: live.source.apart, replacing: nil, in: snapshot)
        }
        try clearShadows(of: live.attempt, keeping: live.entry, identity: live.source, copies: copies, in: snapshot)
        if let edit = value.edit {
            _ = try commit(Payload(edit: edit), at: live.source, replacing: live.entry, in: snapshot)
        } else {
            try delete(live.entry.id)
            if openings[live.source]?.record == live.entry.id { openings[live.source]?.record = nil }
        }
    }

    func finishSave(_ ref: PendingRef, evidence: SaveEvidence) throws(DraftError) {
        guard evidence.attempt == ref, ref.publishing else { throw .stale }
        let snapshot = try scan()
        let (old, value) = try snapshot.pendingRecord(ref)
        let identity = Identity(ref.scope, ref.original)
        let copies = try snapshot.readable(identity)
        if case .published(let version) = evidence.result, version.sha256 != ref.sentHash { throw .stale }
        // Another machine under the same name says nothing about what the first one received.
        if let visitor = evidence.visitor, !identity.concludes(ref.attempt, by: visitor) { throw .stale }
        try clearShadows(of: ref.attempt, keeping: old, identity: identity, copies: copies, in: snapshot, result: evidence.result)
        guard var edit = value.edit else {
            try delete(old.id)
            if openings[identity]?.record == old.id { openings[identity]?.record = nil }
            return
        }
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

/// The publication adapter can use the staging path, but cannot construct a
/// reservation or change the file, opening or attempt it authorizes.
@_spi(RemotePublication)
public struct DraftPublication: Sendable, PrivateValue {
    fileprivate var reference: PendingRef
    fileprivate let generation: DraftGeneration
    fileprivate let checking: Bool
    fileprivate let sentSize: UInt64?
    public var temporary: Data { reference.temporary }
}

@_spi(RemotePublication)
public enum DraftPublicationResult: Sendable {
    case notSent
    case rejected
    case published(Version)
    case verified(Version)
}

extension DraftStore {
    /// Durably retain the exact formatted edit before the transport opens a staging file.
    @_spi(RemotePublication)
    public func reservePublication(_ edit: Edit, path: Data, destination: Data, host: HostKeyBlob,
                                   visitor: MachineStanding, generation: DraftGeneration) throws(DraftError) -> DraftPublication {
        guard generation.path == path, !visitor.isDisputed, let version = edit.contentVersion else { throw .stale }
        let reference = try beginSave(edit, destination: destination, host: host, sentHash: version.sha256,
                                      to: visitor, generation: generation)
        return DraftPublication(reference: reference, generation: generation, checking: false, sentSize: version.size)
    }

    /// The editor claims the file before asking to verify. Tie the check to
    /// that current opening, even when the record came from an earlier process.
    @_spi(RemotePublication)
    public func reservePublication(checking reference: PendingRef, scope: DraftScope, path: Data, destination: Data, host: HostKeyBlob,
                                   visitor: MachineStanding) throws(DraftError) -> DraftPublication {
        let identity = Identity(reference.scope, path)
        guard reference.original == path, reference.destination == destination, reference.host == host,
              visitor.keys.contains(host), identity.concludes(reference.attempt, by: visitor),
              scope == reference.scope, let holder = scope.opening,
              let opening = openings[identity], opening.generation.scope.opening == holder,
              opening.record == reference.record else { throw .stale }
        _ = try scan().pendingRecord(reference)
        return DraftPublication(reference: reference, generation: opening.generation, checking: true, sentSize: nil)
    }

    /// The returned ticket names the marked record. An old reservation cannot
    /// conclude it as unsent, even after the process has restarted.
    @_spi(RemotePublication)
    public func markPublication(_ reservation: DraftPublication, host: HostKeyBlob,
                                visitor: MachineStanding) throws(DraftError) -> DraftPublication {
        let reference = reservation.reference
        guard !reservation.checking, reference.host == host, !visitor.isDisputed else { throw .stale }
        try markPublishing(reference, to: visitor, generation: reservation.generation)
        var marked = reservation
        marked.reference.attempt.publishing = true
        return marked
    }

    /// Only a definitive answer on the sending link, a local proof of no
    /// publication, or an authenticated read of the sent bytes can settle it.
    @_spi(RemotePublication)
    public func confirmPublication(_ publication: DraftPublication, result: DraftPublicationResult, path: Data,
                                   destination: Data, host: HostKeyBlob, visitor: MachineStanding) throws(DraftError) {
        let reference = publication.reference
        let identity = try current(publication.generation)
        guard reference.original == path, reference.destination == destination, reference.host == host,
              visitor.keys.contains(host), identity.concludes(reference.attempt, by: visitor),
              openings[identity]?.record == reference.record else { throw .stale }
        let disposition: SaveEvidence.Result
        switch result {
        case .notSent:
            try finishNotSent(reference)
            return
        case .rejected:
            guard !publication.checking else { throw .stale }
            disposition = .rejected
        case .published(let version):
            guard !publication.checking, version.size == publication.sentSize else { throw .stale }
            disposition = .published(version)
        case .verified(let version):
            guard publication.checking else { throw .stale }
            disposition = .published(version)
        }
        try finishSave(reference, evidence: SaveEvidence(attempt: reference, result: disposition, visitor: visitor))
    }
}
