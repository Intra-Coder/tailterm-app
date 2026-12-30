import Foundation
import Machines
import Observation

/// One question for the alert of its window. Only a button answers, and leaving answers no.
@Observable @MainActor
final class Confirmation<Subject: Sendable> {
    var asking = false
    private(set) var subject: Subject?
    private var answer: CheckedContinuation<Bool, Never>?
    /// The screens that can show the question. Turning an iPad exchanges one for another, in either order.
    private var screens = 0
    /// No screen is left. A question that is born later has nobody to answer it.
    private var gone = false
    /// Counts the arrivals and departures. A deadline is worth nothing after the next one.
    private var moves = 0
    /// A screen left, and the alert of the open question may have gone with it.
    private var left = false
    private let later: @MainActor (Duration, @escaping @MainActor () -> Void) -> Void

    init(later: @escaping @MainActor (Duration, @escaping @MainActor () -> Void) -> Void = { time, action in
        Task {
            try? await Task.sleep(for: time)
            action()
        }
    }) { self.later = later }

    func ask(_ value: Subject) async -> Bool {
        reply(false)
        guard !gone else { return false }
        return await withCheckedContinuation {
            answer = $0
            subject = value
            asking = true
        }
    }

    func reply(_ yes: Bool) {
        asking = false
        answer?.resume(returning: yes)
        answer = nil
    }

    func enter() {
        screens += 1
        gone = false
        settle()
    }

    /// The screen that takes the place of this one may appear only after it.
    func leave() {
        screens = max(0, screens - 1)
        left = true
        settle()
    }

    /// Answers no only after half a second in a row without a screen.
    private func settle() {
        moves += 1
        let move = moves
        later(.milliseconds(500)) { [self] in
            guard move == moves else { return }
            guard screens > 0 else {
                gone = true
                reply(false)
                return
            }
            guard left else { return }
            left = false
            guard answer != nil else { return }
            // The new screen shows the alert only when this changes, and it may have been true all along.
            asking = false
            later(.milliseconds(100)) { [self] in if answer != nil { asking = true } }
        }
    }
}

/// The only way to forget the identities, and only while they cannot be verified.
@Observable @MainActor
final class TrustReset {
    enum Phase { case idle, running, failed }
    private(set) var phase = Phase.idle
    let question = Confirmation<ResetQuestion>()
    private let scene = UUID()
    private var started = false

    func start(_ trust: TrustStore, finished: @MainActor () async -> Void) async {
        guard !started else { return }
        started = true
        defer { started = false }
        phase = .idle
        repeat {
            do {
                let question = question
                let consent = try await trust.requestReset(scene: scene) { await question.ask($0) }
                phase = .running
                do { try await trust.reset(consent) }
                // Done, and the barrier has its own notice.
                catch .published {}
                await finished()
                phase = .idle
                return
            } catch TrustError.declined { return }
            catch TrustError.stale {
                // The damage changed since the question. Ask again about what there is now.
                phase = .idle
            } catch { phase = .failed; return }
        } while await damaged(trust)
    }

    func close() { if phase == .failed { phase = .idle } }

    /// A reset that another window finished leaves nothing to say about the failure of this one.
    func shown(below notice: ProtectionNotice?) -> Phase {
        phase == .failed && notice?.resets != true ? .idle : phase
    }

    private func damaged(_ trust: TrustStore) async -> Bool {
        if case .damaged = await trust.recoveryStatus().problem { return true }
        return false
    }
}
