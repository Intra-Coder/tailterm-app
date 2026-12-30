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
    private(set) var state = BrowserState()
    private(set) var listing = FileListing(nil, zone: .current)
    var rows: [FileRow] { listing.rows }
    var input = ""
    var details: Details?
    private let browser: FileBrowser<Target>
    private var observing: Task<Void, Never>?
    private var revision = 0

    init(target: Target, onChoice: @escaping @MainActor () -> Void = {}, open: @escaping FileBrowser<Target>.Open) {
        self.target = target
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
                state = next
                if next.phase == .closed { break }
            }
        }
    }

    isolated deinit {
        observing?.cancel()
        Task { [browser] in await browser.send(.close) }
    }

    func close() {
        revision += 1
        observing?.cancel()
        observing = nil
        details = nil
        Task { [browser] in await browser.send(.close) }
    }

    func reopen(using open: @escaping FileBrowser<Target>.Open) {
        guard observing != nil else { return }
        Task { [browser] in await browser.reopen(using: open) }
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
            details = Details(intent: intent)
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
