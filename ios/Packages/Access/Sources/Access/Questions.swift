import Foundation
import Machines
import Synchronization

/// One question per Machine and key, whoever waits for it. A waiter may leave without answering for
/// the others: if the window that asked leaves, the next one asks.
actor Questions {
    struct ID: Hashable {
        let machine: MachineID
        let epoch: MachineEpoch
        let key: HostKeyBlob
    }

    struct Waiter {
        let ui: any AccessUI
        let attempt: AttemptID
        /// Whether something already ended this attempt. Never waits.
        let over: @Sendable () -> Bool
        /// Told which window asks. Returns at once, whatever its own window does.
        let elsewhere: @Sendable (UUID) -> Void
        /// nil when the attempt was over before its answer.
        let answer = Promise<Bool?>()
    }

    private struct Question {
        var waiters: [Waiter]
        var asking: Task<Void, Never>?
    }

    private var questions: [ID: Question] = [:]
    nonisolated let seeds = SeedQuestions()

    /// nil if this caller was cancelled or is over.
    func ask(_ id: ID, ui: any AccessUI, attempt: AttemptID, over: @escaping @Sendable () -> Bool,
             elsewhere: @escaping @Sendable (UUID) -> Void) async -> Bool? {
        let waiter = Waiter(ui: ui, attempt: attempt, over: over, elsewhere: elsewhere)
        questions[id, default: Question(waiters: [])].waiters.append(waiter)
        if let asked = questions[id]?.waiters.first, asked.attempt != attempt {
            elsewhere(asked.ui.scene)
        } else {
            present(id)
        }
        let answer = await waiter.answer.value() ?? nil
        if answer == nil { leave(id, attempt) }
        return answer
    }

    private func present(_ id: ID) {
        guard let waiters = questions[id]?.waiters, let first = waiters.first else { return }
        for waiter in waiters.dropFirst() { waiter.elsewhere(first.ui.scene) }
        questions[id]?.asking = Task {
            // Nobody is asked for an attempt that is over: it leaves, and the next window is asked.
            guard !first.over() else { return _ = first.answer.resolve(nil) }
            let trusted = await first.ui.confirm(id.key.display, for: id.machine, attempt: first.attempt)
            self.decide(id, trusted, by: first.attempt)
        }
    }

    func decide(_ id: ID, _ trusted: Bool, by attempt: AttemptID) {
        // The answer of a window that already left belongs to nobody.
        guard let first = questions[id]?.waiters.first, first.attempt == attempt else { return }
        // Nor does the one of an attempt that ended meanwhile.
        if first.over() { return _ = first.answer.resolve(nil) }
        for waiter in questions.removeValue(forKey: id)?.waiters ?? [] { waiter.answer.resolve(trusted) }
    }

    private func leave(_ id: ID, _ attempt: AttemptID) {
        guard var question = questions[id] else { return }
        let asked = question.waiters.first?.attempt == attempt
        question.waiters.removeAll { $0.attempt == attempt }
        if asked { question.asking?.cancel() }
        questions[id] = question.waiters.isEmpty ? nil : question
        if asked { present(id) }
    }
}

/// The first Seed's question lives in Machines, which takes every end without a tap for a refusal.
/// A drop is not one, nor is any end before the window was asked: this remembers it, so that the next
/// question needs no new request.
final class SeedQuestions: Sendable {
    private let last = Mutex<(attempt: AttemptID?, dropped: Bool)>((nil, false))

    func asking(_ attempt: AttemptID) { last.withLock { $0 = (attempt, false) } }
    /// Without effect once another question was asked.
    func dropped(_ attempt: AttemptID) { last.withLock { if $0.attempt == attempt { $0.dropped = true } } }
    var lastWasDropped: Bool { last.withLock { $0.dropped } }
}
