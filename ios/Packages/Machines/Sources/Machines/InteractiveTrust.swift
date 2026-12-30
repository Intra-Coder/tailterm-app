import Foundation

extension TrustStore {
    struct QuestionKey: Hashable {
        let machine: MachineID
        let blob: HostKeyBlob
    }

    struct Question {
        let owner: TrustAttempt
        var waiting: [UUID: (scene: UUID, continuation: CheckedContinuation<TrustError?, Never>)] = [:]
    }

    /// The owner said yes to this key in Access, which asks once for all windows. The first key
    /// accepted for a Machine wins. `over` says whether the login ended meanwhile: nothing suspends
    /// between it and the write.
    public func accept(_ key: HostKeyBlob, for attempt: TrustAttempt, unless over: @Sendable () -> Bool) throws(TrustError) {
        guard try origin(of: key, for: attempt) == nil else { return }
        var record = try current(attempt)
        record.pins[attempt.machine] = [key: TrustOrigin(touched: true)]
        guard !over() else { throw .cancelled }
        try save(record, changed: [attempt.machine])
        registrations.accepted([attempt.machine])
    }

    /// Session and File browser share the question, never a connection. A waiter
    /// may leave without dismissing or answering the owner's question.
    public func acceptIfUnpinned(
        _ key: HostKeyBlob, for attempt: TrustAttempt, waiting: @Sendable (UUID) -> Void = { _ in },
        ask: @Sendable (SeedPrompt) async -> Bool
    ) async throws(TrustError) {
        guard try origin(of: key, for: attempt) == nil else { return }
        let id = QuestionKey(machine: attempt.machine, blob: key)
        if let question = questions[id] {
            waiting(question.owner.scene)
            let waiter = UUID()
            let error: TrustError? = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    questions[id]?.waiting[waiter] = (attempt.scene, continuation)
                }
            } onCancel: {
                Task { await self.leave(id, waiter: waiter, error: .cancelled) }
            }
            if let error { throw error }
            guard try origin(of: key, for: attempt) != nil else { throw .stale }
            return
        }

        questions[id] = Question(owner: attempt)
        let approved = await ask(SeedPrompt(machine: attempt.machine, key: key.display, scene: attempt.scene))
        guard questions[id]?.owner == attempt else { throw .stale }
        let question = questions.removeValue(forKey: id)
        var failure: TrustError?
        defer {
            for waiter in question?.waiting.values ?? [:].values { waiter.continuation.resume(returning: failure) }
        }
        do throws(TrustError) {
            guard approved else { throw .declined }
            try accept(key, for: attempt, unless: { false })
        } catch {
            failure = error == .cancelled ? .stale : error
            throw error
        }
    }

    private func leave(_ id: QuestionKey, waiter: UUID, error: TrustError) {
        questions[id]?.waiting.removeValue(forKey: waiter)?.continuation.resume(returning: error)
    }

    func cancelQuestions(scene: UUID? = nil, machine: MachineID? = nil) {
        for (id, question) in questions where machine == nil || machine == id.machine {
            if scene == nil || question.owner.scene == scene {
                questions[id] = nil
                for waiter in question.waiting.values { waiter.continuation.resume(returning: .stale) }
            } else {
                for (waiter, value) in question.waiting where value.scene == scene {
                    leave(id, waiter: waiter, error: .stale)
                }
            }
        }
    }

    /// Outside a remote visit. Confirm only the displayed blob, without giving
    /// this Machine authority to publish other Machines' identities.
    public func requestIdentityConfirmation(
        _ attempt: TrustAttempt, key: HostKeyBlob, ask: @Sendable (SeedPrompt) async -> Bool
    ) async throws(TrustError) -> IdentityConsent {
        guard try origin(of: key, for: attempt)?.allowsRemoteScreen == false else { throw .stale }
        let binding = Binding(attempt: attempt, version: versions[attempt.machine], key: key)
        guard await ask(SeedPrompt(machine: attempt.machine, key: key.display, scene: attempt.scene)) else {
            throw .declined
        }
        _ = try recheck(binding)
        return IdentityConsent(id: issue(.identity(binding), scene: attempt.scene))
    }

    public func confirmIdentity(_ consent: IdentityConsent) throws(TrustError) {
        guard case .identity(let binding) = try consume(consent.id) else { throw .stale }
        var record = try recheck(binding)
        let id = binding.attempt.machine
        guard record.pins[id]?[binding.key]?.allowsRemoteScreen == false else { throw .stale }
        record.pins[id]?[binding.key]?.touched = true
        try save(record, changed: [id])
        registrations.accepted([id])
    }
}
