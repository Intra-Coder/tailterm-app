import Foundation

extension TrustStore {
    /// The cache retains the warning, never the authority to open a replacement sheet.
    struct Publication {
        let id = UUID()
        let source: Binding
        var proposals: [MachineID: Set<HostKeyBlob>] = [:]
    }

    enum AutomaticFailure: Equatable {
        case conflict(MachineID)
        case initial(MachineID, Set<HostKeyBlob>)
    }

    public func commit(_ answer: DiscoveryCandidate, ticket: SeedTicket) throws(TrustError) {
        guard case .query(let source, let sequence) = try consume(ticket.id), sequence > latestAnswer,
              answer.ticketID == ticket.id, answer.seed == source.attempt.machine else { throw .stale }
        var record = try recheck(source)
        guard let authority = record.pins[answer.seed]?[source.key] else { throw .stale }
        // Advance before writing: an older answer cannot undo a failed rotation's block either.
        latestAnswer = sequence
        let previous = record
        record.machines = answer.machines.map(\.machine)
        record.source = MachineSource(seed: answer.seed.name, answeredAt: storage.now)
        var incoming = Publication(source: source)
        var changed = Set<MachineID>()
        for row in answer.machines where !row.keys.isEmpty || row.malformed {
            let id = row.id
            // A different automatic answer must not occupy the name while
            // the first insertion still awaits its exact retry.
            if !authority.established, case .initial(let seed, let keys) = failedAutomatic[id],
               seed != answer.seed || keys != row.keys { continue }
            let old = record.pins[id]
            let alert = record.alerts[id]
            let malformed = record.malformed.contains(id)
            if let proposal = record.apply(row, from: answer.seed, established: authority.established) {
                incoming.proposals[id] = proposal
            }
            if old != record.pins[id] || alert != record.alerts[id] || malformed != record.malformed.contains(id) {
                changed.insert(id)
            }
        }
        if authority.established { publication = nil }
        var release = Set<MachineID>()
        var clearAutomatic = Set<MachineID>()
        for row in answer.machines where !row.keys.isEmpty || row.malformed {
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
            try registrations.register(answer.machines.map(\.id))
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
        if authority.established { publication = incoming }
    }

    private func replacement(
        _ attempt: TrustAttempt, revision: UUID?, version: UUID?
    ) throws(TrustError) -> (TrustSnapshot, ReplacementPrompt, Set<HostKeyBlob>) {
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
              proposed.isDisjoint(with: old.keys), !proposed.isEmpty else { throw .stale }
        let prompt = ReplacementPrompt(machine: id, seed: seed, scene: attempt.scene,
                                       saved: Set(old.keys.map(\.display)), proposed: Set(proposed.map(\.display)))
        return (record, prompt, proposed)
    }

    public func requestReplacement(
        _ attempt: TrustAttempt, ask: @Sendable (ReplacementPrompt) async -> Bool
    ) async throws(TrustError) -> ReplacementConsent {
        let id = attempt.machine
        guard let live = publication, live.proposals[id] != nil else { throw .refreshRequired }
        let version = versions[id]
        let (_, prompt, _) = try replacement(attempt, revision: live.id, version: version)
        guard await ask(prompt) else { throw .declined }
        _ = try replacement(attempt, revision: live.id, version: version)
        return ReplacementConsent(id: issue(.replace(attempt, live.id, version), scene: attempt.scene))
    }

    public func replaceIdentity(_ consent: ReplacementConsent) throws(TrustError) {
        guard case .replace(let attempt, let revision, let version) = try consume(consent.id) else { throw .stale }
        let (snapshot, prompt, keys) = try replacement(attempt, revision: revision, version: version)
        var record = snapshot
        let id = attempt.machine
        record.pins[id] = Dictionary(uniqueKeysWithValues: keys.map {
            ($0, TrustOrigin(touched: true, publishedBy: prompt.seed))
        })
        record.alerts[id] = nil
        record.malformed.remove(id)
        try save(record, changed: [id])
        publication?.proposals[id] = nil
        emit(.replaced(id, confirmed: keys))
    }
}

private extension TrustSnapshot {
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
