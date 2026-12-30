import Foundation

extension TrustStore {
    /// The cache retains the warning, never the authority to open a replacement sheet.
    struct Publication {
        let id = UUID()
        let source: Binding
        var proposals: [MachineID: Proposal] = [:]
    }

    struct Proposal {
        let keys: Set<HostKeyBlob>
        let node: NodeWitness?
    }

    enum AutomaticFailure: Equatable {
        case conflict(MachineID)
        case initial(MachineID, Set<HostKeyBlob>)
    }

    /// `over` says whether the query ended meanwhile. Nothing suspends between it and what follows,
    /// which is one publication.
    public func commit(_ answer: DiscoveryCandidate, ticket: SeedTicket,
                       unless over: @Sendable () -> Bool = { false }) throws(TrustError) {
        guard case .query(let source, let sequence) = try consume(ticket.id), sequence > latestAnswer,
              answer.ticketID == ticket.id, answer.seed == source.attempt.machine else { throw .stale }
        var record = try recheck(source)
        guard let authority = record.pins[answer.seed]?[source.key] else { throw .stale }
        guard !over() else { throw .cancelled }
        // Advance before writing: an older answer cannot undo a failed rotation's block either.
        latestAnswer = sequence
        let previous = record
        record.machines = answer.machines.map(\.machine)
        record.source = MachineSource(seed: answer.seed.name, answeredAt: storage.now)
        record.note(answer, established: authority.established)
        if authority.established { record.link(answer) }
        let published = record.published(by: answer, established: authority.established)
        let removed = try registrations.read().removed
        var incoming = Publication(source: source)
        var changed = Set<MachineID>()
        var witnesses: [MachineID: NodeWitness] = [:]
        for row in published {
            let id = row.id
            // Its key was removed on purpose. Only a touch or an established Seed brings one back.
            if !authority.established, record.pins[id] == nil, removed.contains(id.name) { continue }
            // A different automatic answer must not occupy the name while
            // the first insertion still awaits its exact retry.
            if !authority.established, case .initial(let seed, let keys) = failedAutomatic[id],
               seed != answer.seed || keys != row.keys { continue }
            let old = record.pins[id]
            let alert = record.alerts[id]
            let malformed = record.malformed.contains(id)
            if let proposal = record.apply(row, from: answer.seed, established: authority.established) {
                incoming.proposals[id] = Proposal(keys: proposal, node: row.node)
            } else if authority.established, !row.keys.isEmpty, !row.malformed, let node = row.node {
                witnesses[id] = node
            }
            if old != record.pins[id] || alert != record.alerts[id] || malformed != record.malformed.contains(id) {
                changed.insert(id)
            }
        }
        if authority.established { publication = nil }
        noteSightings(from: previous, to: record)
        var release = Set<MachineID>()
        var clearAutomatic = Set<MachineID>()
        for row in published {
            // Even an unreadable established warning supersedes a previous
            // automatic conflict. It cannot release the name for access.
            guard !row.keys.isEmpty else {
                if authority.established { clearAutomatic.insert(row.id) }
                continue
            }
            // Only a first insertion with no prior pins can be retried automatically.
            let retry = previous.pins[row.id] == nil &&
                failedAutomatic[row.id] == .initial(answer.seed, row.keys)
            if authority.established || retry || (previous.pins[row.id] == nil && !needsRefresh.contains(row.id)) {
                release.insert(row.id)
                clearAutomatic.insert(row.id)
            }
        }
        do {
            try registrations.record(answer, witnesses: witnesses)
            try save(record, changed: changed, release: release, clearAutomatic: clearAutomatic)
        } catch .published {
            if pendingWrite == nil { invalidateOpenings() }
            throw .published
        }
        catch {
            for id in changed {
                if authority.established {
                    failedAutomatic[id] = nil
                } else if !needsRefresh.contains(id) {
                    if let keys = record.pins[id], previous.pins[id] == nil {
                        failedAutomatic[id] = .initial(answer.seed, Set(keys.keys))
                    } else if previous.pins[id] != nil {
                        failedAutomatic[id] = .conflict(answer.seed)
                    }
                }
                needsRefresh.insert(id)
            }
            throw error
        }
        needsRefresh.subtract(release)
        for id in clearAutomatic { failedAutomatic[id] = nil }
        if authority.established {
            publication = incoming
            registrations.accepted(Set(published.filter { !$0.keys.isEmpty }.map(\.id)), witnesses: witnesses)
        }
        if record.links != previous.links {
            supersedeQueries()
            cache.renew()
        }
    }

    private func replacement(
        _ attempt: TrustAttempt, revision: UUID?, version: UUID?, hasDrafts: Bool
    ) throws(TrustError) -> (TrustSnapshot, ReplacementPrompt, Proposal) {
        try validate(attempt)
        let id = attempt.machine
        guard let live = publication, live.id == revision, versions[id] == version,
              let proposed = live.proposals[id], !needsRefresh.contains(id) else { throw .stale }
        // The source window owned the query, not this already committed publication.
        try validateRegistration(live.source.attempt)
        guard versions[live.source.attempt.machine] == live.source.version else { throw .stale }
        let record = try read()
        let seed = live.source.attempt.machine
        guard !record.blocked(seed), record.pins[seed]?[live.source.key]?.established == true,
              record.alerts[id] == .replacement(seed), let old = record.pins[id],
              proposed.keys.isDisjoint(with: old.keys), !proposed.keys.isEmpty else { throw .stale }
        let node = try registrations.read().machines[id.name]?.node
        let hasOptions: Bool
        do { hasOptions = try settlement.with { stores throws(StorageFailure) in try stores.options.read()?[id] != nil } }
        catch { throw .unavailableNow }
        let prompt = ReplacementPrompt(machine: id, seed: seed, scene: attempt.scene,
                                       saved: Set(old.keys.map(\.display)), proposed: Set(proposed.keys.map(\.display)),
                                       keepsEpoch: node != nil && node == proposed.node,
                                       hasOptions: hasOptions, hasDrafts: hasDrafts)
        return (record, prompt, proposed)
    }

    /// Says whether this identity has drafts, saved or not. nil when it cannot be known now.
    public typealias DraftsQuestion = @Sendable (MachineID, MachineEpoch) async -> Bool?

    private func answered(_ drafts: DraftsQuestion, for attempt: TrustAttempt) async throws(TrustError) -> Bool {
        guard let value = await drafts(attempt.machine, attempt.epoch) else { throw .unavailableNow }
        return value
    }

    public func requestReplacement(
        _ attempt: TrustAttempt, drafts: DraftsQuestion, ask: @Sendable (ReplacementPrompt) async -> Bool
    ) async throws(TrustError) -> ReplacementConsent {
        let id = attempt.machine
        guard let live = publication, live.proposals[id] != nil else { throw .refreshRequired }
        let version = versions[id]
        let (_, prompt, _) = try await replacement(attempt, revision: live.id, version: version,
                                                   hasDrafts: answered(drafts, for: attempt))
        guard await ask(prompt) else { throw .declined }
        let (_, again, _) = try await replacement(attempt, revision: live.id, version: version,
                                                  hasDrafts: answered(drafts, for: attempt))
        guard again == prompt else { throw .stale }
        return ReplacementConsent(id: issue(.replace(attempt, live.id, version, prompt), scene: attempt.scene))
    }

    /// One write decides. What another machine leaves behind is in the same record as its keys,
    /// and `Settlement` finishes it now or, after an interruption, before the next reading.
    public func replaceIdentity(_ consent: ReplacementConsent, drafts: DraftsQuestion) async throws(TrustError) {
        guard case .replace(let attempt, let revision, let version, let shown) = try consume(consent.id) else { throw .stale }
        let hasDrafts = try await answered(drafts, for: attempt)
        // No suspension from here on.
        let (snapshot, prompt, proposal) = try replacement(attempt, revision: revision, version: version, hasDrafts: hasDrafts)
        guard prompt == shown else { throw .stale }
        var record = snapshot
        let id = attempt.machine
        record.pins[id] = Dictionary(uniqueKeysWithValues: proposal.keys.map {
            ($0, TrustOrigin(touched: true, publishedBy: prompt.seed))
        })
        record.alerts[id] = nil
        record.malformed.remove(id)
        if !prompt.keepsEpoch {
            record.successions = [id: Succession(from: attempt.epoch.persistentID, to: UUID(), node: proposal.node)]
        }
        try settlement.replacing { () throws(TrustError) in try save(record, changed: [id]) }
        // It is decided. If this fails, whoever reads next finishes it or finds nothing readable.
        try? settlement.finish()
        publication?.proposals[id] = nil
        emit(.replaced(id, confirmed: proposal.keys))
    }
}

private extension TrustSnapshot {
    /// What the answer said, to know later which Machines it left out or named without a key.
    mutating func note(_ answer: DiscoveryCandidate, established: Bool) {
        cited.formUnion(answer.reported)
        if established && answer.complete, let source {
            confirmed = ConfirmedAnswer(source: source, reported: answer.reported, informed: answer.informed)
        } else { confirmed?.informed.formUnion(answer.informed) }
    }

    /// Another Seed published, for exactly one row of that name, the key that the person confirmed
    /// for a Seed typed by its short name. What a Seed says about itself is never enough.
    mutating func link(_ answer: DiscoveryCandidate) {
        for (seed, keys) in pins where seed.isShortName && seed != answer.seed {
            let confirmed = Set(keys.filter(\.value.confirmedSeed).keys)
            let same = answer.machines.filter {
                $0.id.label == seed.name && !$0.malformed && !$0.keys.isDisjoint(with: confirmed)
            }
            if same.count == 1 { links[seed] = same[0].id }
        }
    }

    /// The rows that speak of keys, and again for each Seed linked to one of them. A Seed never
    /// publishes its own row, under any of its names.
    func published(by answer: DiscoveryCandidate, established: Bool) -> [DiscoveryCandidate.Row] {
        let rows = answer.machines.filter { $0.hasKeyLines && $0.id != links[answer.seed] }
        guard established else { return rows }
        return rows + links.sorted { $0.key.name < $1.key.name }.compactMap { seed, full in
            rows.first { $0.id == full }?.linked(to: seed)
        }
    }

    /// A valid overlap authorizes replacement of the *whole* set. An automatic
    /// source cannot change an existing set, even by omitting or adding one key.
    mutating func apply(_ row: DiscoveryCandidate.Row, from seed: MachineID,
                        established: Bool) -> Set<HostKeyBlob>? {
        let id = row.id
        if !established {
            switch alerts[id] {
            case .replacement, .unreadable: return nil
            default: break
            }
        }
        if let old = pins[id] {
            if !row.keys.isDisjoint(with: old.keys) {
                guard established else { return nil }
                alerts[id] = nil
            } else if established, !old.isEmpty, !malformed.contains(id), !row.keys.isEmpty,
                      old.values.allSatisfy({ !$0.allowsRemoteScreen }) {
                alerts[id] = .corrected(seed)
            } else {
                let canReplace = established && !row.malformed && !row.keys.isEmpty
                alerts[id] = canReplace ? .replacement(seed) : established ? .unreadable(seed) : .conflict(seed)
                return canReplace ? row.keys : nil
            }
        }
        let previous = pins[id] ?? [:]
        pins[id] = Dictionary(uniqueKeysWithValues: row.keys.map { key in
            var origin = previous[key] ?? TrustOrigin()
            if established { origin.publishedBy = seed } else { origin.automaticSource = seed }
            return (key, origin)
        })
        if row.malformed { malformed.insert(id) } else { malformed.remove(id) }
        return nil
    }
}
