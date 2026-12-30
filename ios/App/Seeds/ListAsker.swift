import Access
import Foundation
import Machines
import Observation
import Synchronization

/// One per process. MachineList keeps the chosen SearchWindow for the whole search.
@MainActor
final class ListAsker {
    private var windows: [Window] = []
    private var waiting: [UUID: CheckedContinuation<any SearchWindow, Never>] = [:]
    private let trust: TrustStore

    init(trust: TrustStore) { self.trust = trust }

    func register() -> Window {
        let window = Window()
        windows.insert(window, at: 0)
        return window
    }

    /// Report foreground-active and list visibility independently. A window may stay active
    /// while a sheet covers the list, or become inactive while its Approval page is open.
    func update(_ window: Window, active: Bool, showsList: Bool) {
        guard windows.contains(where: { $0 === window }) else { return }
        if active && !window.active { used(window) }
        window.update(active: active, showsList: showsList)
        resumeSearches()
    }

    func used(_ window: Window) {
        guard let index = windows.firstIndex(where: { $0 === window }) else { return }
        windows.remove(at: index)
        windows.append(window)
    }

    enum TouchResult: Sendable, Equatable {
        case started(UUID)
        case stopped(SearchStop)
        case alreadySearching
        case windowUnavailable
    }

    @discardableResult
    func touch(in window: Window, list: MachineList) async -> TouchResult {
        guard windows.contains(where: { $0 === window }), window.eligible else { return .windowUnavailable }
        used(window)
        return await Self.touch(Search(window), in: list)
    }

    /// Classify the result before the list actor can publish a different search.
    private static func touch(_ window: Search, in list: isolated MachineList) -> TouchResult {
        guard let id = list.touch(in: window) else { return .alreadySearching }
        if let stop = list.state.stopped, stop.context.id == id { return .stopped(stop) }
        return .started(id)
    }

    /// Supply to MachineList as `window`. Cancellation must also release this provider,
    /// even though its return type requires a window. The sentinel cannot start a login.
    func automaticWindow() async -> any SearchWindow {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: CancelledWindow()) }
                else if let window = windows.last(where: \.eligible) { continuation.resume(returning: Search(window)) }
                else { waiting[id] = continuation }
            }
        } onCancel: {
            Task { @MainActor in self.waiting.removeValue(forKey: id)?.resume(returning: CancelledWindow()) }
        }
    }

    private func resumeSearches() {
        guard let window = windows.last(where: \.eligible) else { return }
        let pending = waiting
        waiting.removeAll()
        for continuation in pending.values { continuation.resume(returning: Search(window)) }
    }

    /// Wrap SSHAccess.listQuery() so each Seed's presentation ends with its query.
    func query(_ run: @escaping MachineList.Query) -> MachineList.Query {
        { request in
            guard let search = request.window as? Search, search.scene == request.context.scene else {
                throw SearchFailure.interrupted
            }
            return try await search.run(request, query: run)
        }
    }

    func close(_ window: Window, list: MachineList) async {
        guard let index = windows.firstIndex(where: { $0 === window }) else { return }
        windows.remove(at: index)
        window.closed = true
        // Cancel the search generation before resolving its sheet as unanswered.
        if let search = await list.state.search, search.scene == window.scene {
            await list.cancel(search.id, scene: window.scene)
        }
        window.removeAll()
        await trust.close(scene: window.scene)
    }

    private struct CancelledWindow: SearchWindow { let scene = UUID() }

    struct Presentation: Identifiable, Sendable {
        enum Content: Sendable {
            case question(SeedPrompt, AttemptID)
            case approval(ApprovalURL, AttemptID, String)
            case other
        }
        let id = UUID()
        let content: Content
    }

    /// The window uses this queue for its sheets, regardless of the visible destination.
    /// Other sheets reserve a place with enqueuePresentation and release it on dismissal.
    @Observable @MainActor
    final class Window {
        let scene = UUID()
        private(set) var presentation: Presentation?
        fileprivate private(set) var active = false
        fileprivate var closed = false
        private var showsList = false
        fileprivate var eligible: Bool { active && showsList && !closed }
        private struct Entry {
            let item: Presentation
            let valid: @MainActor () -> Bool
        }

        private final class Cancellation: Sendable { let flag = Mutex(false) }

        private struct Answer: Sendable {
            let continuation: CheckedContinuation<Bool, Never>
            let cancellation: Cancellation

            init(_ continuation: CheckedContinuation<Bool, Never>, cancellation: Cancellation) {
                self.continuation = continuation
                self.cancellation = cancellation
            }

            func resume(_ accepted: Bool) {
                continuation.resume(returning: accepted && !cancellation.flag.withLock { $0 })
            }
        }

        private var queue: [Entry] = []
        private var answers: [UUID: Answer] = [:]
        fileprivate weak var search: Search?

        fileprivate(set) var failedApproval: String?

        func closeApproval(_ id: UUID, failed: Bool) {
            guard presentation?.id == id, case .approval(let address, _, _) = presentation?.content else { return }
            failedApproval = failed ? address.text : nil
            dismiss(id)
        }

        func reopenApproval() { search?.reopenApproval() }

        fileprivate func update(active: Bool, showsList: Bool) {
            self.active = active
            self.showsList = showsList
            presentNext()
        }

        @discardableResult
        func enqueuePresentation() -> UUID {
            enqueue(Presentation(content: .other))
        }

        fileprivate func enqueue(_ item: Presentation, while valid: @escaping @MainActor () -> Bool = { true }) -> UUID {
            if !closed {
                queue.append(Entry(item: item, valid: valid))
                presentNext()
            }
            return item.id
        }

        private func presentNext() {
            guard !closed, active, presentation == nil else { return }
            while !queue.isEmpty {
                let next = queue.removeFirst()
                if next.valid() {
                    presentation = next.item
                    return
                }
                answers.removeValue(forKey: next.item.id)?.resume(false)
            }
        }

        func dismiss(_ id: UUID) { finish(id, answer: false) }

        /// Called only by the sheet's explicit decision callback, with its presentation identity.
        func answer(_ id: UUID, trust: Bool) {
            guard !closed, presentation?.id == id, answers[id] != nil else { return }
            finish(id, answer: trust && active)
        }

        private func finish(_ id: UUID, answer: Bool) {
            let pending = answers.removeValue(forKey: id)
            if presentation?.id == id { presentation = nil }
            else { queue.removeAll { $0.item.id == id } }
            pending?.resume(answer)
            presentNext()
        }

        fileprivate func ask(_ item: Presentation) async -> Bool {
            let cancellation = Cancellation()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    guard !closed, !Task.isCancelled else { return continuation.resume(returning: false) }
                    answers[item.id] = Answer(continuation, cancellation: cancellation)
                    _ = enqueue(item, while: { !cancellation.flag.withLock { $0 } })
                    #if DEBUG && TAILTERMTEST && targetEnvironment(simulator)
                    if case .other = presentation?.content { TestEvents.reportQueuedQuestion() }
                    #endif
                }
            } onCancel: {
                cancellation.flag.withLock { $0 = true }
                Task { @MainActor in self.dismiss(item.id) }
            }
        }

        fileprivate func removeAll() {
            queue.removeAll()
            presentation = nil
            let pending = answers
            answers.removeAll()
            for answer in pending.values { answer.resume(false) }
        }

        fileprivate func contains(_ id: UUID) -> Bool {
            presentation?.id == id || queue.contains { $0.item.id == id }
        }
    }

    @MainActor
    fileprivate final class Search: AccessUI {
        nonisolated let scene: UUID
        private final class PendingQuery: Sendable {
            private let request: SeedRequest
            private let ended = Mutex(false)

            init(_ request: SeedRequest) { self.request = request }

            var waiting: SearchWait? { ended.withLock { $0 ? nil : request.waiting } }

            var waitsForApproval: Bool {
                guard let scene = request.context.scene else { return false }
                return waiting == .approval(request.name, scene)
            }

            func end() { ended.withLock { $0 = true } }
        }

        private weak var window: Window?
        private var pending: PendingQuery?
        private var question: UUID?
        private var approval: (url: ApprovalURL, attempt: AttemptID, presentation: UUID?)?

        fileprivate init(_ window: Window) {
            self.scene = window.scene
            self.window = window
        }

        fileprivate func run(_ request: SeedRequest, query: MachineList.Query) async throws -> String? {
            guard let window, !window.closed, !Task.isCancelled else { throw SearchFailure.interrupted }
            let pending = PendingQuery(request)
            self.pending = pending
            window.search = self
            defer {
                pending.end()
                if window.search === self { window.search = nil }
                self.pending = nil
                if let question { window.dismiss(question) }
                withdrawApproval()
            }
            return try await withTaskCancellationHandler {
                try await query(request)
            } onCancel: { [weak self] in
                // Invalidate queued or late delivery before the query closes its connection.
                pending.end()
                Task { @MainActor in
                    guard let self, self.pending === pending else { return }
                    self.withdrawApproval()
                }
            }
        }

        nonisolated func confirm(_ key: HostKey, for machine: MachineID, attempt: AttemptID) async -> Bool { false }

        func confirmSeed(_ prompt: SeedPrompt, attempt: AttemptID) async -> Bool {
            guard prompt.scene == scene, pending?.waiting == .asking(prompt.machine.name, scene),
                  question == nil, let window else { return false }
            let item = Presentation(content: .question(prompt, attempt))
            question = item.id
            defer { question = nil }
            return await window.ask(item)
        }

        nonisolated func approval(_ url: ApprovalURL, attempt: AttemptID) {
            Task { @MainActor in self.receiveApproval(url, attempt: attempt) }
        }

        private func receiveApproval(_ url: ApprovalURL, attempt: AttemptID) {
            guard pending?.waitsForApproval == true,
                  let window, !window.closed else { return }
            if let approval {
                guard approval.attempt == attempt, approval.url != url else { return }
                if let id = approval.presentation { window.dismiss(id) }
            }
            approval = (url, attempt, nil)
            reopenApproval()
        }

        func reopenApproval() {
            guard let approval, let pending, pending.waitsForApproval,
                  case .approval(let name, _) = pending.waiting,
                  let window, !window.closed,
                  approval.presentation.map(window.contains) != true else { return }
            window.failedApproval = nil
            let id = window.enqueue(Presentation(content: .approval(approval.url, approval.attempt, name))) {
                pending.waitsForApproval
            }
            self.approval?.presentation = id
        }

        private func withdrawApproval() {
            let id = approval?.presentation
            approval = nil
            window?.failedApproval = nil
            if let id { window?.dismiss(id) }
        }

        nonisolated func progress(_ stage: AccessStage, attempt: AttemptID) {}
    }
}
