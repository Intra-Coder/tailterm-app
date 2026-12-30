import Foundation

extension TrustStore {
    /// Access calls this before login. A refusal stops automatic fallback until
    /// the owner explicitly requests another attempt in the originating UI.
    public func verifySeed(
        _ attempt: TrustAttempt, key: HostKeyBlob, retry: Bool = false,
        ask: @Sendable (SeedPrompt) async -> Bool
    ) async throws(TrustError) -> SeedTicket {
        let id = attempt.machine
        try validate(attempt)
        // This name needs a fresh publication from another Seed. No write was attempted here.
        guard !needsRefresh.contains(id) else { throw .refreshRequired }
        var record = try current(attempt)
        let saved = try origin(of: key, for: attempt)
        if !record.hasEstablishedSeed {
            guard firstQuestion == nil else { throw .waitingForDecision }
            guard !retryRequired || retry else { throw .retryRequired }
            firstQuestion = attempt
            defer { if firstQuestion == attempt { firstQuestion = nil } }
            retryRequired = true
            let consent = try await seedDecision(attempt, key: key, ask: ask)
            try confirmSeed(consent)
            retryRequired = false
        } else if saved == nil {
            record.pins[id] = [key: TrustOrigin(automaticSource: id)]
            try save(record, changed: [id])
        }
        let binding = Binding(attempt: attempt, version: versions[id], key: key)
        nextQuery += 1
        return SeedTicket(id: issue(.query(binding, nextQuery), scene: attempt.scene))
    }

    /// A hint for a configured Seed, never an authorization. The owner must
    /// independently check the saved key and explicitly confirm it.
    public func canRecoverSeed(_ attempt: TrustAttempt, key: HostKeyBlob) throws(TrustError) -> MachineID? {
        try validate(attempt)
        return canRecoverSeed(attempt.machine, key: key, in: try read())
    }

    private func canRecoverSeed(_ id: MachineID, key: HostKeyBlob, in record: TrustSnapshot) -> MachineID? {
        guard record.pins[id]?[key] != nil, record.hasEstablishedSeed else { return nil }
        if record.needsRefresh.contains(id) {
            if case .conflict(let source) = failedAutomatic[id] { return source }
        } else if case .conflict(let source) = record.alerts[id] { return source }
        return nil
    }

    public func requestSeedConfirmation(
        _ attempt: TrustAttempt, key: HostKeyBlob, ask: @Sendable (SeedPrompt) async -> Bool
    ) async throws(TrustError) -> SeedConsent {
        try validate(attempt)
        let record = try read()
        guard record.hasEstablishedSeed, let origin = record.pins[attempt.machine]?[key],
              !origin.established || canRecoverSeed(attempt.machine, key: key, in: record) != nil else { throw .stale }
        return try await seedDecision(attempt, key: key, ask: ask)
    }

    private func seedDecision(
        _ attempt: TrustAttempt, key: HostKeyBlob, ask: @Sendable (SeedPrompt) async -> Bool
    ) async throws(TrustError) -> SeedConsent {
        let binding = Binding(attempt: attempt, version: versions[attempt.machine], key: key)
        _ = try seedRecord(binding)
        guard await ask(SeedPrompt(machine: attempt.machine, key: key.display, scene: attempt.scene)) else {
            throw .declined
        }
        _ = try seedRecord(binding)
        return SeedConsent(id: issue(.seed(binding), scene: attempt.scene))
    }

    // An automatic publication cannot permanently lock the only established
    // Seed. Independent confirmation is restricted to the already pinned blob.
    private func seedRecord(_ binding: Binding) throws(TrustError) -> TrustSnapshot {
        try validate(binding.attempt)
        let id = binding.attempt.machine
        guard versions[id] == binding.version else { throw .stale }
        let record = try read()
        guard !record.blocked(id) || canRecoverSeed(id, key: binding.key, in: record) != nil else {
            throw .blocked
        }
        if let pins = record.pins[id], pins[binding.key] == nil { throw .mismatch(binding.key.display) }
        return record
    }

    public func confirmSeed(_ consent: SeedConsent) throws(TrustError) {
        guard case .seed(let binding) = try consume(consent.id) else { throw .stale }
        var record = try seedRecord(binding)
        let id = binding.attempt.machine
        var origin = record.pins[id]?[binding.key] ?? TrustOrigin()
        origin.touched = true
        origin.confirmedSeed = true
        record.pins[id, default: [:]][binding.key] = origin
        record.alerts[id] = nil
        try save(record, changed: [id], release: [id])
        failedAutomatic[id] = nil
        needsRefresh.remove(id)
    }
}
