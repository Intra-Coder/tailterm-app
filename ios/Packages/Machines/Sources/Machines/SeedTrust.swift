import Foundation

extension TrustStore {
    /// Access calls this before login. A refusal stops automatic fallback until
    /// the owner explicitly requests another attempt in the originating UI. `over` says whether the
    /// login ended meanwhile: nothing suspends between it and the question or a write.
    public func verifySeed(
        _ attempt: TrustAttempt, key: HostKeyBlob, retry: Bool = false,
        request: SeedRequest? = nil, delivered: (@Sendable () -> Bool)? = nil,
        unless over: @Sendable () -> Bool = { false },
        ask: @Sendable (SeedPrompt) async -> Bool
    ) async throws(TrustError) -> SeedTicket {
        let configured = request != nil
        let seedRevision = settlement.seedRevision
        let id = attempt.machine
        try validate(attempt)
        // Another answer ended this search during the login. It asks and keeps nothing.
        guard attempt.search == searches else { throw .stale }
        // This name needs a fresh publication from another Seed. No write was attempted here.
        guard !needsRefresh.contains(id) else { throw .refreshRequired }
        var record = try current(attempt)
        let saved = try origin(of: key, for: attempt)
        // After a full removal nothing but a touch brings the key of this name back.
        let removed = saved == nil ? try registrations.read().removed.contains(id.name) : false
        if !record.hasEstablishedSeed || removed {
            guard firstQuestion == nil else { throw .waitingForDecision }
            guard !retryRequired || retry else { throw .retryRequired }
            firstQuestion = attempt
            defer { if firstQuestion == attempt { firstQuestion = nil } }
            let previous = retryRequired
            // Only Access knows whether its window received the question. A yes that
            // could not be saved does not authorize another automatic delivery.
            var savedConfirmation = false
            defer {
                if firstQuestion == attempt, let delivered, !savedConfirmation { retryRequired = delivered() || previous }
            }
            let consent = try await seedDecision(attempt, key: key, first: true, unless: over, ask: ask)
            func stillListed() throws(TrustError) {
                if configured || settlement.hasSeedStore {
                    guard settlement.containsSeed(id.name) else { throw .stale }
                } else {
                    guard settlement.seedRevision == seedRevision else { throw .stale }
                }
            }
            if configured { try stillListed() }
            try confirmSeed(consent) { () throws(TrustError) in
                do throws(TrustError) {
                    if configured || settlement.seedRevision != seedRevision { try stillListed() }
                    try active(attempt.scene)
                    guard !over() else { throw .cancelled }
                    try request?.beginConfirmation()
                } catch {
                    retryRequired = false
                    throw error
                }
            }
            savedConfirmation = true
            request?.answered(confirmed: true)
            retryRequired = false
        } else if saved == nil {
            record.pins[id] = [key: TrustOrigin(automaticSource: id)]
            guard !over() else { throw .cancelled }
            try save(record, changed: [id])
        }
        // The question took its time too.
        guard attempt.search == searches else { throw .stale }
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
        _ attempt: TrustAttempt, key: HostKeyBlob, first: Bool = false,
        unless over: @Sendable () -> Bool = { false }, ask: @Sendable (SeedPrompt) async -> Bool
    ) async throws(TrustError) -> SeedConsent {
        let binding = Binding(attempt: attempt, version: versions[attempt.machine], key: key)
        _ = try seedRecord(binding)
        guard !over() else { throw .cancelled }
        // From here on, an end without a yes counts as a refusal.
        if first { retryRequired = true }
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
        try confirmSeed(consent, beforeWrite: {})
    }

    private func confirmSeed(
        _ consent: SeedConsent, beforeWrite: () throws(TrustError) -> Void
    ) throws(TrustError) {
        guard case .seed(let binding) = try consume(consent.id) else { throw .stale }
        var record = try seedRecord(binding)
        let id = binding.attempt.machine
        var origin = record.pins[id]?[binding.key] ?? TrustOrigin()
        origin.touched = true
        origin.confirmedSeed = true
        record.pins[id, default: [:]][binding.key] = origin
        record.alerts[id] = nil
        try save(record, changed: [id], release: [id], beforeWrite: beforeWrite)
        failedAutomatic[id] = nil
        needsRefresh.remove(id)
        registrations.accepted([id])
    }
}
