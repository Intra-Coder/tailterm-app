import FileBrowser
import FileListing
import Foundation

/// Scoped to a single authenticated Machine and editor. The adapter owns
/// partials and completed local files. Cancellation interrupts pending reads.
/// Call accept before writing EACH block, including the last, and stop on false.
/// Return only at confirmed EOF. Clear joins all cleanup and reports any failure.
public protocol PreviewDownloads: Sendable {
    /// Follow symlinks on the same Machine, returning the resolved file metadata.
    /// nil means a special file outside Entry.Kind. A missing path throws .missing.
    /// Distinguish missing, permission, ended visits and transient I/O failure.
    func stat(_ path: RemotePath) async throws(FileError) -> Entry?
    func preview(_ path: RemotePath, limit: UInt64,
                 accept: @escaping @Sendable (UInt64) async -> Bool) async throws(ImageFailure) -> URL
    /// Wait for removal of all copies. Return true if any cleanup failed.
    func clear() async -> Bool
}

public enum ImageFailure: Error, Sendable, Equatable {
    case missing, refused, tooLarge, dropped, failed, undecodable
    /// This device ran out of space. The Machine is fine, so it is never `.failed`.
    case noSpace

    var retryOnEdit: Bool {
        switch self {
        case .missing, .dropped, .failed, .undecodable: true
        case .refused, .tooLarge, .noSpace: false
        }
    }
}

public enum ImageState: Sendable, Equatable {
    case idle, queued, starting, loading(received: UInt64, total: UInt64?), ready(URL), unavailable(ImageFailure)
}

public struct PreviewState: Sendable {
    public enum Phase: Sendable { case preparing, ready, empty, overLimit, hidden, closed }

    public internal(set) var phase: Phase = .hidden
    public internal(set) var document: PreviewDocument?
    public var outdated: Bool { phase == .preparing && document != nil }
    public internal(set) var review: LinkReview?
    public internal(set) var cleanupWarning = false
    public internal(set) var ranOutOfSpace = false
    public internal(set) var connection = 0
    var images: [RemotePath: ImageState] = [:]
    var documentPaths: Set<RemotePath> = []
    /// The failure an edit released for another check. It shows until bytes or a result arrive.
    var rechecks: [RemotePath: ImageFailure] = [:]

    public func image(_ occurrence: PreviewImage) -> ImageState {
        guard let path = occurrence.path else { return .unavailable(.refused) }
        guard documentPaths.contains(path) else { return .idle }
        if let failure = rechecks[path] {
            switch images[path] {
            case nil, .queued, .loading(received: 0, _): return .unavailable(failure)
            default: break
            }
        }
        if images[path] == .loading(received: 0, total: nil) { return .starting }
        return images[path] ?? .idle
    }

    /// An edit, not the person, last moved this image between unavailable and loading.
    /// VoiceOver must not announce that change.
    public func recheckedByEdit(_ occurrence: PreviewImage) -> Bool {
        occurrence.path.map { rechecks[$0] != nil } ?? false
    }

    /// Release a failure so that the next request checks it again, still showing it.
    mutating func recheck(_ path: RemotePath) {
        guard case .unavailable(let failure) = images[path] else { return }
        images[path] = nil
        rechecks[path] = failure
    }
}

package struct RetryClock: Sendable {
    package var now: @Sendable () -> ContinuousClock.Instant = { .now }
    package var sleep: @Sendable (ContinuousClock.Instant) async -> Void = {
        try? await Task.sleep(until: $0, clock: .continuous)
    }
    package init() {}
}

/// One editor, one session. The screen requests only nearby images.
public actor MarkdownPreview {
    public internal(set) var state = PreviewState()
    let path: RemotePath
    let downloads: any PreviewDownloads
    let changed: @Sendable (PreviewState) -> Void
    private let clock: RetryClock
    private var deadline: ContinuousClock.Instant?
    private(set) var delay: Task<Void, Never>?
    var delayed = Set<RemotePath>()
    var demanded = Set<RemotePath>()
    private var parsing: Task<Void, Never>?
    private var pending: String?
    private var generation = 0
    private var closing: Task<Bool, Never>?
    var running: [RemotePath: Task<Void, Never>] = [:]
    var queue: ArraySlice<RemotePath> = []
    var oversized = Set<RemotePath>()
    /// Metadata read just before each ready copy was downloaded.
    var sources: [RemotePath: Entry] = [:]
    private let analyze: @Sendable (String, RemotePath) async -> PreviewDocument.Result
    var attempts: [RemotePath: UUID] = [:]

    public init(at path: RemotePath, downloads: any PreviewDownloads,
                changed: @escaping @Sendable (PreviewState) -> Void = { _ in }) {
        self.init(at: path, downloads: downloads, clock: RetryClock(), changed: changed)
    }

    package init(at path: RemotePath, downloads: any PreviewDownloads,
                 clock: RetryClock = RetryClock(),
                 analyze: @escaping @Sendable (String, RemotePath) async -> PreviewDocument.Result = { PreviewDocument.parse($0, at: $1) },
                 changed: @escaping @Sendable (PreviewState) -> Void = { _ in }) {
        self.clock = clock
        self.analyze = analyze
        self.path = path
        self.downloads = downloads
        self.changed = changed
    }

    public func edit(_ text: String) {
        guard state.phase != .closed else { return }
        delay?.cancel()
        delay = nil
        deadline = clock.now() + .milliseconds(300)
        let previous = parsing
        previous?.cancel()
        generation += 1
        let current = generation
        pending = text
        state.phase = .preparing
        // A failure nobody asked for again waits for the new deadline like the others.
        for (path, failure) in state.rechecks where state.images[path] == nil {
            state.images[path] = .unavailable(failure)
        }
        state.review = nil
        changed(state)
        parsing = Task.detached(priority: .userInitiated) { [path, analyze, weak self] in
            await previous?.value
            guard !Task.isCancelled, let latest = await self?.takeDraft(current) else { return }
            let result = await analyze(latest, path)
            await self?.publish(result, generation: current)
        }
    }

    private func takeDraft(_ current: Int) -> String? {
        guard generation == current else { return nil }
        defer { pending = nil }
        return pending
    }

    public func settled() async { await parsing?.value }

    private func publish(_ result: PreviewDocument.Result, generation: Int) {
        guard self.generation == generation else { return }
        state.document = result.document
        switch result {
        case .ready: state.phase = .ready
        case .empty: state.phase = .empty
        case .overLimit: state.phase = .overLimit
        }
        let visible = Set(state.document?.images.compactMap(\.path) ?? [])
        state.documentPaths = visible
        cancel(except: visible)
        delayed.removeAll()
        let wait = deadline.map { $0 > clock.now() } ?? false
        state.images = state.images.filter { path, image in
            if case .ready = image { return true }
            return visible.contains(path)
        }
        state.rechecks = state.rechecks.filter { visible.contains($0.key) }
        for (path, image) in state.images {
            guard case .unavailable(let failure) = image, failure.retryOnEdit else { continue }
            if wait { delayed.insert(path) } else { state.recheck(path) }
        }
        forgetSources(except: visible)
        if !delayed.isEmpty, let deadline {
            delay = Task { [clock, weak self] in
                await clock.sleep(deadline)
                await self?.releaseDelayed()
            }
        }
        demanded.formIntersection(visible)
        resumeDemand()
        parsing = nil
        changed(state)
        pump()
    }

    func cancelDelay() {
        delay?.cancel()
        delay = nil
        deadline = nil
        delayed.removeAll()
        demanded.removeAll()
    }

    private func releaseDelayed() {
        guard !Task.isCancelled else { return }
        delay = nil
        for path in delayed { state.recheck(path) }
        delayed.removeAll()
        resumeDemand()
        changed(state)
        pump()
    }

    private func resumeDemand() {
        for path in demanded.subtracting(delayed) {
            if state.images[path] == nil {
                state.images[path] = .queued
                queue.append(path)
            }
            demanded.remove(path)
        }
    }

    public func tap(_ link: PreviewLink) {
        guard state.phase == .ready, state.review == nil, case .review(let target) = link,
              state.document?.revision === target.revision else { return }
        state.review = LinkReview(target)
        changed(state)
    }

    /// The screen checks the request identity on confirmation. A second
    /// confirmation, an old sheet or a cancelled sheet cannot deliver an address.
    public func dismiss(_ id: UUID, confirmed: Bool = false) -> String? {
        guard let review = state.review, review.id == id else { return nil }
        state.review = nil
        changed(state)
        return confirmed ? review.exact : nil
    }

    public func leave() {
        guard state.phase != .closed else { return }
        generation += 1
        parsing?.cancel()
        pending = nil
        state.phase = .hidden
        state.review = nil
        cancel(except: [])
        reconnect()
    }

    public func close() async {
        if let closing { _ = await closing.value; return }
        leave()
        sources.removeAll()
        state = PreviewState()
        state.phase = .closed
        let work = Array(running.values)
        let cleanup = Task { [downloads] in
            for job in work { await job.value }
            return await downloads.clear()
        }
        closing = cleanup
        state.cleanupWarning = await cleanup.value
        changed(state)
    }
}
