import FileListing

private struct Request {
    enum Mode { case home, navigate, back, refresh, resolve, lookupHome }
    let target: FileTarget
    let mode: Mode
    var showHidden = false

    static let home = Request(target: .folder(.tilde), mode: .home)
    static func folder(_ path: RemotePath, _ mode: Mode = .navigate) -> Request {
        Request(target: .folder(path), mode: mode)
    }

    var path: RemotePath {
        switch target {
        case .file(let p), .link(let p), .path(let p), .folder(let p): p
        }
    }

    var typed: Bool {
        if case .path = target { return true }
        return false
    }
}

/// Keep this actor when the window changes size. A closed browser cannot be restarted.
/// Only the composition supplies an authenticated visit and reports waits for its opening.
public actor FileBrowser<Machine: Sendable> {
    public typealias Open = @Sendable (
        Machine, @escaping @Sendable (VisitWait?) async -> Void
    ) async -> Result<any RemoteFiles, VisitEnd>

    public nonisolated let machine: Machine
    public private(set) var state = BrowserState()
    private let open: Open
    private let changed: @Sendable (BrowserState) -> Void
    private var files: (any RemoteFiles)?
    private var monitor: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var operation: Task<FileIntent?, Never>?
    private var reopeningChoice = false
    private var generation = 0
    private var request: Request?
    private var retry: Request?
    private var home: RemotePath?
    private var homeFailure: (Request, BrowserState.Failure)?
    private var history: [RemotePath] = []
    private var positions: [RemotePath: BrowserState.Position] = [:]

    public init(machine: Machine, changed: @escaping @Sendable (BrowserState) -> Void = { _ in },
                open: @escaping Open) {
        self.machine = machine
        self.changed = changed
        self.open = open
    }

    private enum Back { case leave, cancelWait, dismissPath, retrace(RemotePath), stay }

    private var opening: Bool {
        switch state.phase {
        case .opening, .waiting: true
        default: false
        }
    }

    /// The gesture preview and the actual event use the same decision.
    private var back: Back {
        if opening { return state.folder == nil && !reopeningChoice ? .leave : .cancelWait }
        if state.field != nil { return .dismissPath }
        guard let step = history.last else { return .leave }
        switch state.phase {
        case .ended(.sftpUnavailable), .ended(.machineRemoved), .ended(.chooseMachine): return .leave
        default: break
        }
        return files != nil || state.canReconnect ? .retrace(step) : .stay
    }

    private func publish() {
        state.pending = request?.target
        if case .leave = back { state.backLeavesVisit = true }
        else { state.backLeavesVisit = false }
        changed(state)
    }

    /// The caller that opened a file receives the intent exactly once.
    @discardableResult
    public func send(_ event: BrowserEvent) async -> FileIntent? {
        guard state.phase != .closed else { return nil }
        switch event {
        case .close:
            await leave()
        case .start:
            if state.phase == .initial { return await run(.home) }
        case .reconnect:
            if state.canReconnect { return await run(retry ?? currentFolder, replay: retry != nil) }
        case .cancelWait:
            if opening { await cancelWait() }
        case .back:
            switch back {
            case .leave: await leave()
            case .cancelWait: await cancelWait()
            case .dismissPath: dismissPath()
            case .retrace(let step): return await run(.folder(step, .back))
            case .stay: break
            }
        case .remember(let folder, let index, let offset):
            guard state.phase != .initial, folder.bytes.first == 47 else { return nil }
            let position = BrowserState.Position(index: index, offset: offset)
            positions[folder] = position
            if folder == state.folder {
                state.position = position
                publish()
            }
        case .dismissPath:
            if !opening { dismissPath() }
        default:
            guard !opening, files != nil || state.canReconnect else { return nil }
            return await navigate(event)
        }
        return nil
    }

    private var currentFolder: Request {
        guard let folder = state.folder else { return .home }
        return Request(target: .folder(folder), mode: .navigate, showHidden: state.listedWithHidden)
    }

    private func navigate(_ event: BrowserEvent) async -> FileIntent? {
        switch event {
        case .editPath:
            if state.field == nil, state.folder != nil || state.phase == .ready {
                state.field = .init(text: String(decoding: state.folder?.bytes ?? [], as: UTF8.self))
                publish()
            }
        case .jump(let input):
            guard state.field != nil else { return nil }
            if let folder = state.folder,
               input == folder || input.bytes.elementsEqual(String(decoding: folder.bytes, as: UTF8.self).utf8) {
                dismissPath()
                return nil
            }
            let text = String(decoding: input.bytes, as: UTF8.self)
            // Before the first listing Retry still owns the original home
            // lookup. After an absolute jump only a new tilde can recover it.
            if home == nil, state.folder != nil, text.first(where: { !$0.isWhitespace }) == "~" {
                state.field = .init(text: text)
                return await run(Request(target: .path(input), mode: .lookupHome))
            }
            do {
                guard let path = try input.jump(from: state.folder, home: home) else { return nil }
                state.field = .init(text: text)
                return await run(Request(target: .path(path), mode: .resolve))
            } catch {
                cancel()
                if files != nil { state.phase = .ready }
                state.showHidden = state.listedWithHidden
                state.field = .init(text: text, error: error)
                if retry?.typed == true { retry = nil }
                restoreHomeFailure()
                publish()
            }
        case .open(let entry, let origin):
            guard state.folder != nil, origin.bytes.first == 47,
                  origin.components.allSatisfy(RemotePath.validName), RemotePath.validName(entry.name)
            else { return nil }
            let path = origin.child(entry.name)
            switch entry.kind {
            case .folder: return await run(.folder(path))
            case .file: return await run(Request(target: .file(path), mode: .resolve))
            case .link: return await run(Request(target: .link(path), mode: .resolve))
            }
        case .crumb(let path):
            if state.trail.contains(path) { return await run(.folder(path)) }
        case .retry:
            if files != nil, let retry { return await run(retry, replay: true) }
        case .refresh:
            if files != nil, request == nil, let folder = state.folder {
                return await run(.folder(folder, .refresh))
            }
        case .toggleHidden:
            if files != nil, let folder = state.folder {
                state.showHidden.toggle()
                return await run(.folder(folder))
            }
        default: break
        }
        return nil
    }

    /// Before the first listing, a path jump can temporarily replace the home
    /// error. A file intent or dismissal must still leave a way to retry home.
    private func restoreHomeFailure() {
        guard state.folder == nil, let homeFailure, files != nil else { return }
        (retry, state.failure) = homeFailure
    }

    private func dismissPath() {
        guard state.field != nil else { return }
        if request?.typed == true {
            cancel()
            state.showHidden = state.listedWithHidden
            state.phase = .ready
        }
        if retry?.typed == true { retry = nil }
        if case .path = state.failure?.target { state.failure = nil }
        state.field = nil
        if request == nil { restoreHomeFailure() }
        publish()
    }

    /// Only this attempt has an explicit destination. Further retries use the normal opener.
    public func reopen(using chosen: @escaping Open) async {
        guard state.phase == .ended(.chooseMachine) else { return }
        _ = await run(currentFolder, chosen: chosen)
    }

    private func cancelWait() async {
        if reopeningChoice {
            // Let the opener close its login UI and return to the same notice.
            operation?.cancel()
            return
        }
        if state.folder == nil {
            await leave()
        } else {
            cancel()
            retry = nil
            state.showHidden = state.listedWithHidden
            state.phase = .ended(.cancelled)
            publish()
        }
    }

    private func cancel() {
        reopeningChoice = false
        generation += 1
        operation?.cancel()
        request = nil
    }

    private func disconnect() {
        monitor?.cancel()
        monitor = nil
        if let files {
            self.files = nil
            closing = Task { await files.close() }
        }
    }

    private func leave() async {
        cancel()
        disconnect()
        retry = nil
        home = nil
        homeFailure = nil
        operation = nil
        positions.removeAll()
        history.removeAll()
        state = BrowserState()
        state.phase = .closed
        publish()
        await closing?.value
    }

    /// Invalidate immediately, but drain even a cancelled predecessor before
    /// asking the same transport for more work. This also serializes reconnects.
    private func run(_ proposed: Request, replay: Bool = false, chosen: Open? = nil) async -> FileIntent? {
        let opening = files == nil
        let next = Request(target: proposed.target, mode: proposed.mode,
                           showHidden: replay ? proposed.showHidden : state.showHidden)
        state.showHidden = next.showHidden
        let previous = operation
        cancel()
        reopeningChoice = chosen != nil
        let id = generation
        let keepFailure = next.mode == .lookupHome && retry?.typed == false
        if !keepFailure { retry = nil }
        request = next
        state.phase = opening ? .opening : next.mode == .refresh ? .refreshing : .loading
        if !keepFailure { state.failure = nil }
        state.field?.error = nil
        publish()
        let work = Task<FileIntent?, Never> {
            _ = await previous?.value
            guard id == generation else { return nil }
            if opening {
                await closing?.value
                guard id == generation else { return nil }
                let result = await (chosen ?? open)(machine) { [weak self] wait in
                    await self?.waiting(wait, id: id)
                }
                guard id == generation else {
                    if case .success(let late) = result { await late.close() }
                    return nil
                }
                if chosen != nil && Task.isCancelled {
                    await terminate(.chooseMachine)
                    if case .success(let late) = result { await late.close() }
                    return nil
                }
                reopeningChoice = false
                switch result {
                case .failure(let reason):
                    await terminate(chosen == nil ? reason : .chooseMachine)
                    return nil
                case .success(let remote):
                    files = remote
                    monitor = Task { [weak self] in
                        let reason = await remote.end()
                        await self?.ended(remote, reason)
                    }
                    state.phase = .loading
                    publish()
                }
            }
            return await perform(next, id: id)
        }
        operation = work
        return await work.value
    }

    private func waiting(_ wait: VisitWait?, id: Int) {
        guard id == generation, files == nil, request != nil else { return }
        state.phase = wait.map(BrowserState.Phase.waiting) ?? .opening
        publish()
    }

    private func ended(_ source: any RemoteFiles, _ reason: VisitEnd) async {
        if files === source { await terminate(reason) }
    }

    private func terminate(_ reason: VisitEnd) async {
        let interrupted = request ?? retry ?? currentFolder
        cancel()
        disconnect()
        state.showHidden = state.listedWithHidden
        state.phase = .ended(reason)
        retry = state.canReconnect ? interrupted : nil
        state.failure = .init(target: interrupted.target, error: .ended(reason))
        if [.identityMismatch, .machineRemoved, .chooseMachine].contains(reason) { state.field = nil }
        publish()
        await closing?.value
    }

    private func perform(_ next: Request, id: Int) async -> FileIntent? {
        guard let files else { return nil }
        var target = next
        do throws(FileError) {
            var directory = next.path
            if next.mode == .home || next.mode == .lookupHome {
                directory = try await files.realpath(.dot)
                guard id == generation else { return nil }
                guard directory.bytes.first == 47, directory.components.allSatisfy(RemotePath.validName)
                else { throw FileError.failed }
                home = directory
                if next.mode == .lookupHome {
                    guard let path = try next.path.jump(from: state.folder, home: home) else { throw FileError.failed }
                    target = Request(target: .path(path), mode: .resolve, showHidden: next.showHidden)
                    retry = nil
                    state.failure = nil
                } else {
                    target = .folder(directory)
                }
                request = target
                publish()
            }
            if target.mode == .resolve {
                let (destination, metadata) = try await files.destination(target.path)
                guard id == generation else { return nil }
                if metadata.kind != .folder {
                    let intent = try FileIntent(entry: target.path, destination: destination, metadata: metadata)
                    if next.typed { state.field = nil }
                    restoreHomeFailure()
                    complete()
                    return intent
                }
                directory = destination
            }
            let listing = try await files.listing(directory, hidden: next.showHidden)
            guard id == generation else { return nil }
            if next.mode == .back {
                history.removeLast()
            } else if let previous = state.folder, directory != previous {
                history.append(previous)
            }
            if next.typed || directory != state.folder { state.field = nil }
            state.folder = directory
            homeFailure = nil
            state.entries = listing.entries
            state.listedWithHidden = next.showHidden
            state.hasOmittedHidden = listing.omitted
            state.position = positions[directory]
            complete()
        } catch {
            if case .ended(let reason) = error {
                await ended(files, reason)
            } else if id == generation {
                if target.mode == .lookupHome {
                    state.field?.error = .failed
                    complete()
                    return nil
                }
                retry = target
                if target.typed { state.field?.error = error }
                else {
                    let failure = BrowserState.Failure(target: target.target, error: error)
                    state.failure = failure
                    if state.folder == nil { homeFailure = (target, failure) }
                }
                complete()
            }
        }
        return nil
    }

    private func complete() {
        state.showHidden = state.listedWithHidden
        request = nil
        state.phase = .ready
        publish()
    }
}
