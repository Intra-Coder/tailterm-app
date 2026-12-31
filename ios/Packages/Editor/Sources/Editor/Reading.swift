import Drafts
import Foundation

/// One wait for the Machine. The person can stop waiting at any time, even if
/// the reader never answers. The answer that comes later finds nobody.
struct MachineReading {
    let id: UUID
    let task: Task<Void, Never>
    let waiter: CheckedContinuation<Result<Edit, ReadFailure>?, Never>
}

extension TextEditor {
    /// nil means the wait was interrupted. Nothing was read.
    func read() async throws(ReadFailure) -> Edit? {
        guard !visit.mismatch else { throw .identityMismatch }
        guard !view.closed, !closing else { return nil }
        // Nobody may wait forever behind a second reading.
        interrupt()
        let result: Result<Edit, ReadFailure>? = await withCheckedContinuation { waiter in
            let id = UUID()
            let visit = visit, path = path
            // The reader may ignore the cancellation. It must not keep a closed
            // editor and its text in memory until it answers.
            let task = Task { [weak self] in
                let answer = await Self.fetch(path, in: visit)
                await self?.answered(id, answer)
            }
            reading = MachineReading(id: id, task: task, waiter: waiter)
        }
        return try result?.get()
    }

    func answered(_ id: UUID, _ answer: Result<Edit, ReadFailure>) {
        guard let current = reading, current.id == id else { return }
        reading = nil
        current.waiter.resume(returning: answer)
    }

    func interrupt() {
        guard let current = reading else { return }
        reading = nil
        current.task.cancel()
        current.waiter.resume(returning: nil)
    }

    private static func fetch(_ path: Data, in visit: EditorVisit) async -> Result<Edit, ReadFailure> {
        var buffer = TextBuffer()
        do throws(ReadFailure) {
            let version = try await visit.reader.read(path, into: &buffer)
            guard !visit.mismatch else { throw ReadFailure.identityMismatch }
            return .success(try buffer.finish(version: version))
        } catch {
            // Even a late answer about identity blocks the visit.
            if error == .identityMismatch { visit.identityChanged() }
            return .failure(error)
        }
    }

    /// Stop waiting for the network and let a local step that already began finish.
    func stopReading() async {
        closing = true
        interrupt()
        while busy { await withCheckedContinuation { settled.append($0) } }
        closing = false
    }

    var busy: Bool { !view.closed && (refreshing || view.status == .reloading) }

    func wake() {
        guard !settled.isEmpty, !busy else { return }
        let waiting = settled
        settled = []
        for item in waiting { item.resume() }
    }
}
