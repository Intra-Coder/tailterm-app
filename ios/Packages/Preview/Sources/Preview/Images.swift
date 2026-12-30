import FileBrowser
import FileListing
import Foundation

extension MarkdownPreview {
    private static let limit: UInt64 = 64 << 20

    /// On a new viewport entry, transient read failures can be retried once.
    public func request(_ image: PreviewImage, returningToViewport: Bool = false) {
        guard state.phase == .ready || state.phase == .preparing, state.document?.revision === image.revision,
              let path = image.path else { return }
        if case .unavailable(let failure) = state.images[path], failure.retryOnEdit,
           state.phase == .preparing || delayed.contains(path) {
            demanded.insert(path)
            return
        }
        if returningToViewport, case .unavailable(let failure) = state.images[path],
           failure.retryOnEdit, failure != .undecodable {
            state.images[path] = nil
            state.rechecks[path] = nil
        }
        guard state.images[path] == nil else { return }
        state.images[path] = .queued
        queue.append(path)
        changed(state)
        pump()
    }

    /// The file identifies the copy, so any occurrence and any phase may report it.
    public func undecodable(_ image: PreviewImage, file: URL) {
        guard let path = image.path, state.images[path] == .ready(file) else { return }
        state.images[path] = .unavailable(.undecodable)
        // Reported after leaving, it must not outlast the reopening.
        if state.phase == .hidden { reconnect(); return }
        if !state.documentPaths.contains(path) {
            // It already left the document. Putting it back must read it again.
            state.images[path] = nil
            sources[path] = nil
        }
        changed(state)
    }

    /// A new connection releases every failed path for the next viewport request.
    public func reconnect() {
        guard state.phase != .closed else { return }
        cancelDelay()
        state.connection += 1
        state.images = state.images.filter { _, image in
            if case .unavailable = image { return false }
            return true
        }
        state.rechecks.removeAll()
        forgetSources()
        changed(state)
    }

    /// Keep the metadata of ready copies and of failures `retained` may retry.
    func forgetSources(except retained: Set<RemotePath> = []) {
        sources = sources.filter { path, _ in
            if case .ready = state.images[path] { return true }
            return retained.contains(path)
        }
    }

    func cancel(except retained: Set<RemotePath>) {
        for path in queue where !retained.contains(path) { state.images[path] = nil }
        queue.removeAll { !retained.contains($0) }

        for (path, job) in running where !retained.contains(path) {
            attempts[path] = nil
            job.cancel()
            if case .loading = state.images[path] { state.images[path] = nil }
        }
    }

    func pump() {
        guard state.phase == .ready else { return }
        // A cancelled read still owns its slot and path until it actually returns.
        while running.count < 4, let index = queue.firstIndex(where: { path in running[path] == nil }) {
            let path = index == queue.startIndex ? queue.removeFirst() : queue.remove(at: index)
            let startedOn = state.connection
            let id = UUID()
            attempts[path] = id
            state.images[path] = .loading(received: 0, total: nil)
            changed(state)
            running[path] = Task {
                let result = await download(path, id: id)
                running[path] = nil
                oversized.remove(path)
                if attempts[path] == id {
                    attempts[path] = nil
                    if case .unavailable = result, result != .unavailable(.noSpace), state.connection != startedOn {
                        // This demand outlived its connection. Retry once on the current one.
                        state.images[path] = .queued
                        queue.append(path)
                    } else {
                        state.images[path] = result
                        if result == .unavailable(.noSpace) { state.ranOutOfSpace = true }
                        if case .ready = result { state.rechecks[path] = nil }
                    }
                    changed(state)
                }
                pump()
            }
        }
    }

    private func download(_ path: RemotePath, id: UUID) async -> ImageState {
        guard !Task.isCancelled else { return .unavailable(.dropped) }
        let entry: Entry?
        do {
            entry = try await downloads.stat(path)
        } catch {
            switch error {
            case .missing: return .unavailable(.missing)
            case .ended: return .unavailable(.dropped)
            case .permission: return .unavailable(.refused)
            case .failed: return .unavailable(.failed)
            }
        }
        guard !Task.isCancelled, attempts[path] == id else { return .unavailable(.dropped) }
        guard let entry, entry.kind == .file, FileRow.action(for: String(decoding: entry.name, as: UTF8.self)) == .viewImage
        else { return .unavailable(.refused) }
        guard (entry.size ?? 0) <= Self.limit else { return .unavailable(.tooLarge) }
        // A copy leaves .ready only when it does not decode. The same file would fail again.
        if let source = sources[path], source.size == entry.size, source.modifiedAt == entry.modifiedAt {
            return .unavailable(.undecodable)
        }
        let total = entry.size.flatMap { $0 > 0 ? $0 : nil }
        state.images[path] = .loading(received: 0, total: total)
        changed(state)
        do {
            let file = try await downloads.preview(path, limit: Self.limit) { [weak self] count in
                await self?.accept(count, path: path, id: id) ?? false
            }
            guard file.isFileURL, (file.host ?? "").isEmpty, file.path.hasPrefix("/") else {
                return .unavailable(.refused)
            }
            if oversized.contains(path) { return .unavailable(.tooLarge) }
            if attempts[path] == id { sources[path] = entry }
            return .ready(file)
        } catch {
            return oversized.contains(path) ? .unavailable(.tooLarge) : .unavailable(error)
        }
    }

    private func accept(_ count: UInt64, path: RemotePath, id: UUID) -> Bool {
        guard attempts[path] == id, !Task.isCancelled, !oversized.contains(path),
              case .loading(let received, let total) = state.images[path] else { return false }
        guard count <= Self.limit - received else {
            oversized.insert(path)
            return false
        }
        let next = received + count
        state.images[path] = .loading(received: next, total: total.flatMap { next <= $0 ? $0 : nil })
        changed(state)
        return true
    }
}
