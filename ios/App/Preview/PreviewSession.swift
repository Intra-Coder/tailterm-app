import FileListing
import Observation
import Preview

/// The owner holds one session per document and authenticated visit.
@MainActor @Observable
final class PreviewSession {
    let machineName: String
    let preview: MarkdownPreview
    var state: PreviewState?
    var page: PreviewPage?
    var spaceWarning = false
    @ObservationIgnored private var warnedAboutSpace = false
    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private var layout: Task<Void, Never>?

    init(path: RemotePath, machineName: String, downloads: any PreviewDownloads) {
        self.machineName = machineName
        let events = AsyncStream.makeStream(of: PreviewState.self, bufferingPolicy: .bufferingNewest(1))
        preview = MarkdownPreview(at: path, downloads: downloads) { events.continuation.yield($0) }
        updates = Task { [weak self] in
            for await event in events.stream {
                guard let self else { return }
                receive(event)
            }
        }
    }

    deinit {
        updates?.cancel()
        layout?.cancel()
    }

    func reconnect() async { await preview.reconnect() }

    /// The owner can surface cleanup failure even if the screen is already gone.
    func close() async -> Bool {
        await preview.close()
        return await preview.state.cleanupWarning
    }

    private func receive(_ event: PreviewState) {
        let oldID = state?.document?.id
        state = event
        if event.ranOutOfSpace && !warnedAboutSpace {
            warnedAboutSpace = true
            spaceWarning = true
        }
        guard oldID != event.document?.id else { return }
        layout?.cancel()
        guard let document = event.document else { page = nil; return }
        let work = Task.detached(priority: .userInitiated) { PreviewPage(document) }
        layout = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: { work.cancel() }
            guard !Task.isCancelled, self?.state?.document?.id == document.id else { return }
            self?.page = result
        }
    }
}
