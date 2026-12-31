import Access
import FileBrowser
import FileListing
import Foundation
import Observation

/// Owned by the window, outside the two possible arrangements of the panels.
@MainActor @Observable
final class FilesModel: Identifiable {
    struct Details: Identifiable, Equatable {
        let id = UUID()
        let intent: FileIntent
    }

    let id = UUID()
    let target: Target
    let content: FilesContent?
    private(set) var state = BrowserState()
    private(set) var listing = FileListing(nil, zone: .current)
    var rows: [FileRow] { listing.rows }
    var input = ""
    var details: Details?
    private let browser: FileBrowser<Target>
    private var observing: Task<Void, Never>?
    private var revision = 0
    @ObservationIgnored private var reconnecting: (@Sendable (VisitWait?) async -> Void)?
    @ObservationIgnored private var reconnectPhases: AsyncStream<BrowserState>.Continuation?

    init(target: Target, content: FilesContent? = nil, onChoice: @escaping @MainActor () -> Void = {}, open: @escaping FileBrowser<Target>.Open) {
        self.target = target
        self.content = content
        let (updates, sink) = AsyncStream<BrowserState>.makeStream()
        browser = FileBrowser(machine: target, changed: { sink.yield($0) }, open: open)
        observing = Task { [weak self] in
            for await next in updates {
                guard let self, !Task.isCancelled else { break }
                if next.field != nil && state.field == nil { input = next.field?.text ?? "" }
                if next.field == nil { input = "" }
                if next.folder != state.folder || next.entries != state.entries ||
                    next.listedWithHidden != state.listedWithHidden || next.hasOmittedHidden != state.hasOmittedHidden {
                    listing = FileListing(next.folder == nil ? nil : next.entries,
                                          showHidden: next.listedWithHidden,
                                          omittedHidden: next.hasOmittedHidden, zone: .current)
                }
                if case .ended = next.phase { details = nil }
                if next.phase == .ended(.chooseMachine) { onChoice() }
                let previous = state.phase
                state = next
                reconnectPhases?.yield(next)
                if previous != next.phase, let reconnecting {
                    if case .waiting(let wait) = next.phase { await reconnecting(wait) }
                    else if case .waiting = previous { await reconnecting(nil) }
                }
                if next.phase == .closed { break }
            }
        }
        content?.reconnect = { [weak self] report in
            guard let self else { return .failure(.cancelled) }
            return await self.reconnect(report)
        }
    }

    isolated deinit {
        observing?.cancel()
        reconnectPhases?.finish()
        content?.close()
        Task { [browser] in await browser.send(.close) }
    }

    func close() {
        revision += 1
        observing?.cancel()
        observing = nil
        details = nil
        reconnectPhases?.finish()
        content?.close()
        Task { [browser] in await browser.send(.close) }
    }

    func reopen(using open: @escaping FileBrowser<Target>.Open) {
        guard observing != nil else { return }
        Task { [browser] in await browser.reopen(using: open) }
    }

    @discardableResult
    func backFromFile() -> Bool { content?.back() == true }

    private func reconnect(_ report: @escaping @Sendable (VisitWait?) async -> Void) async -> Result<Void, VisitEnd> {
        guard observing != nil, !Task.isCancelled else { return .failure(.cancelled) }
        if content?.linked == true { return .success(()) }
        guard reconnecting == nil else { return .failure(.dropped) }
        let (phases, changes) = AsyncStream<BrowserState>.makeStream()
        reconnecting = report
        reconnectPhases = changes
        defer {
            changes.finish()
            reconnectPhases = nil
            reconnecting = nil
        }
        // A transfer can already show a dropped read while FileBrowser is
        // still receiving the same link's end. Wait for that publication.
        changes.yield(await browser.state)
        for await update in phases {
            if content?.linked == true { return .success(()) }
            if update.phase == .closed { return .failure(.cancelled) }
            if case .ended(let reason) = update.phase {
                guard update.canReconnect else { return .failure(reason) }
                break
            }
        }
        guard !Task.isCancelled, observing != nil else { return .failure(.cancelled) }
        await withTaskCancellationHandler {
            _ = await browser.send(.reconnect)
        } onCancel: { [browser] in
            Task { _ = await browser.send(.cancelWait) }
        }
        if Task.isCancelled { return .failure(.cancelled) }
        if content?.linked == true { return .success(()) }
        if case .ended(let reason) = await browser.state.phase { return .failure(reason) }
        return .failure(.dropped)
    }

    func send(_ event: BrowserEvent) { _ = submit(event) }

    func perform(_ event: BrowserEvent) async { await submit(event)?.value }

    // A login can wait for Approval for half an hour. Its suspension must
    // never keep a discarded window (and therefore the visit itself) alive.
    private func submit(_ event: BrowserEvent) -> Task<Void, Never>? {
        guard observing != nil else { return nil }
        if case .remember = event {
            return Task { [browser] in _ = await browser.send(event) }
        }
        revision += 1
        let current = revision
        return Task { [weak self, browser] in
            guard let intent = await browser.send(event), await browser.state.phase == .ready,
                  let self, current == revision else { return }
            if let content { content.open(intent, machine: target.machine.label) }
            else { details = Details(intent: intent) }
        }
    }

    var busyOpening: Bool {
        switch state.phase {
        case .initial, .opening, .waiting: true
        default: false
        }
    }

    var canNavigate: Bool {
        switch state.phase {
        case .ready, .loading, .refreshing: true
        default: state.canReconnect
        }
    }
}
