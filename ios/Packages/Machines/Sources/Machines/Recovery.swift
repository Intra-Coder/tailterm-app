import Foundation

public enum ResetScope: Equatable, Sendable { case trust, trustAndRegistrations }

public enum RecoveryProblem: Equatable, Sendable {
    case unavailableNow, damaged(ResetScope), synchronizationPending, orphanKey
}

public struct RecoveryStatus: Equatable, Sendable {
    public let problem: RecoveryProblem?
    /// Compare with the revision captured by an open visit. A trust-only
    /// reset never prevents that visit from saving.
    public let revision: UUID
}

package enum ResetCheckpoint: Int, CaseIterable, Sendable {
    case beforeInvalidation, afterInvalidation, beforeCopy, afterCopy
    case beforeTrust, afterTrust, beforeSwap, afterSwap
}

extension TrustStore {
    struct Inspection: Equatable {
        let trust: TrustContainer
        let damage: MachineRegistrations.Damage?
        let question: ResetQuestion?

        var scope: ResetScope? {
            if damage != nil { return .trustAndRegistrations }
            return trust.state == .corrupt ? .trust : nil
        }
    }

    private func inspect(_ ledger: MachineRegistrations.Reading) throws(TrustError) -> Inspection {
        do {
            let trust = try readAfterBarrier()
            if trust.state == .absent && trust.integrityKey {
                do { try storage.discardOrphan() }
                catch { orphanFailure = true; throw TrustError.unavailableNow }
            }
            let scope: ResetScope? = ledger.damage != nil ? .trustAndRegistrations : (trust.state == .corrupt ? .trust : nil)
            let question = scope.map {
                ResetQuestion(scope: $0, manual: manual.condition,
                              drafts: (storage as? any DraftStatusProviding)?.draftStatus ?? .intact)
            }
            return Inspection(trust: trust, damage: ledger.damage, question: question)
        } catch TrustError.orphanKey { orphanFailure = true; throw .unavailableNow }
        catch { throw .unavailableNow }
    }

    private func inspect(retry: Bool = false) throws(TrustError) -> Inspection {
        orphanFailure = false
        registrationBarrier = false
        do {
            return try registrations.locked(retry: retry) { (ledger, _) throws(TrustError) in try inspect(ledger) }
        } catch .orphanKey { orphanFailure = true; throw .unavailableNow }
        catch .published { registrationBarrier = true; throw .published }
    }

    private var readProblem: RecoveryProblem {
        if pendingWrite != nil || registrationBarrier { return .synchronizationPending }
        return orphanFailure ? .orphanKey : .unavailableNow
    }

    func announce(_ problem: RecoveryProblem?) -> RecoveryStatus {
        let status = RecoveryStatus(problem: problem, revision: registrationRevision)
        if lastStatus != status {
            lastStatus = status
            for observer in recoveryObservers.values { observer.yield(status) }
        }
        return status
    }

    public func recoveryStatus() -> RecoveryStatus {
        do { return announce(try inspect().scope.map(RecoveryProblem.damaged)) }
        catch { return announce(readProblem) }
    }

    /// The composition forwards protected-data and storage change events.
    @discardableResult
    public func protectedDataDidChange(retry: Bool = false) -> RecoveryStatus {
        do { return announce(try inspect(retry: retry).scope.map(RecoveryProblem.damaged)) }
        catch { return announce(readProblem) }
    }

    public func recoveryStates() -> AsyncStream<RecoveryStatus> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<RecoveryStatus>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.yield(recoveryStatus())
        recoveryObservers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribeRecovery(id) } }
        return stream
    }

    private func unsubscribeRecovery(_ id: UUID) { recoveryObservers[id] = nil }

    /// nil means unknown. Only a successfully read ledger may report no registrations.
    public func currentEpochs() -> [MachineID: MachineEpoch]? {
        guard (try? settlement.finish()) != nil else { return nil }
        return try? registrations.read().epochs
    }

    public func isCurrent(_ epoch: MachineEpoch, for machine: MachineID) -> Bool? {
        currentEpochs().map { $0[machine] == epoch }
    }

    public func state() -> TrustState {
        do {
            let inspection = try inspect()
            if let scope = inspection.scope {
                _ = announce(.damaged(scope))
                return .corrupt
            }
            var value = inspection.trust.state
            if case .present(var snapshot) = value {
                snapshot.needsRefresh = needsRefresh
                value = .present(snapshot)
            }
            _ = announce(nil)
            return value
        } catch {
            _ = announce(readProblem)
            return .unavailableNow
        }
    }

    public func requestReset(
        scene: UUID, ask: @Sendable (ResetQuestion) async -> Bool
    ) async throws(TrustError) -> ResetConsent {
        try active(scene)
        defer { _ = recoveryStatus() }
        let before = try inspect()
        guard let question = before.question else { throw .stale }
        let revision = generation
        guard await ask(question) else { throw .declined }
        try active(scene)
        guard generation == revision, try inspect() == before else { throw .stale }
        return ResetConsent(id: issue(.reset(revision, before), scene: scene))
    }

    /// No suspension from comparing the confirmed evidence to the final swap.
    /// After the swap there is no fallible step that can roll back the commit.
    @discardableResult
    public func reset(_ consent: ResetConsent) throws(TrustError) -> ResetScope {
        guard case .reset(let revision, let approved) = try consume(consent.id), revision == generation,
              let scope = approved.scope else { throw .stale }
        // The new epochs would hide a replacement whose Options still have to start over.
        if scope == .trustAndRegistrations { try settlement.finishOptions() }
        defer { if pendingWrite == nil && !registrationBarrier { _ = recoveryStatus() } }
        try registrations.locked { (ledger, file) throws(TrustError) in
            guard try inspect(ledger) == approved else { throw .stale }
            do {
                try checkpoint(.beforeInvalidation)
                invalidateOpenings()
                try checkpoint(.afterInvalidation)
                if let damage = approved.damage {
                    try checkpoint(.beforeCopy)
                    if let folder = file as? RegistrationFolder {
                        if case .bytes(let data) = damage { try folder.archive(data) }
                        else if case .unreadable = damage { /* Move only at final swap. */ }
                        else { try folder.archive(nil) }
                    }
                    try checkpoint(.afterCopy)
                }
                try cache.clear()
                if scope == .trust, case .valid(var kept) = ledger, kept.machines.values.contains(where: { $0.node != nil }) {
                    kept.forgetNodes(Array(kept.machines.keys))
                    try file.save(JSONEncoder().encode(kept))
                }
                try checkpoint(.beforeTrust)
                try save(TrustSnapshot(), changed: [], release: needsRefresh, clearAutomatic: Set(failedAutomatic.keys))
                needsRefresh.removeAll()
                failedAutomatic.removeAll()
                try checkpoint(.afterTrust)
                if scope == .trustAndRegistrations {
                    try checkpoint(.beforeSwap)
                    registrations.turn(nil)
                    do {
                        if case .unreadable = approved.damage, let folder = file as? RegistrationFolder {
                            try folder.recoverUnreadable()
                        } else { try file.save(Data("{}".utf8)) }
                    } catch DurableFile.Failure.published {
                        // The new epochs are already visible, even if directory sync failed.
                        registrationRevision = UUID()
                        registrationBarrier = true
                        _ = announce(.synchronizationPending)
                        throw TrustError.published
                    }
                    registrationRevision = UUID()
                    try? checkpoint(.afterSwap)
                }
            } catch TrustError.published { throw .published }
            catch TrustError.stale { throw .stale }
            catch { throw .writeFailed }
        }
        return scope
    }
}
