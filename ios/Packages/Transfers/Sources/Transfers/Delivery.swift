import FileBrowser
import FileListing
import Foundation
import Machines

private actor LocalPDF: TransferSource {
    private let queue = DiskQueue("tailterm.transfers.pdf")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let checkpoint: @Sendable (TransferCache.Stage) -> Void
    init(_ cache: TransferCache) { checkpoint = cache.checkpoint }

    private var file: FileHandle?
    func open(_ cache: TransferCache, _ url: URL) throws { file = try cache.openPDF(url) }
    func read() throws(FileError) -> TransferBlock {
        do {
            checkpoint(.readingPDF)
            guard let data = try file?.read(upToCount: 64 * 1024), !data.isEmpty else { return .end }
            return .bytes(data)
        } catch { throw .failed }
    }
    // If creating the destination fails, no Reader takes ownership.
    isolated deinit { close() }

    func close() {
        guard let file else { return }
        try? file.close()
        self.file = nil
        checkpoint(.closedPDF)
    }
}

extension Transfers {
    /// Only this single-file copy may be given to the system share sheet.
    /// Its suggested name is metadata, never a path component.
    public func sharePDF(_ opening: Opening) async throws(PDFShareFailure) -> PDFDelivery {
        guard opening == viewing else { throw .cancelled }
        guard state.phase == .viewing(.pdf), copying == nil, state.sharing != .delivering,
              let viewing else { throw .unavailable }
        shareState(.preparing)
        let id = generation
        let target = RemotePath(bytes: Array("copy.pdf".utf8))
        let copy = Task {
            let file = LocalPDF(cache)
            do { try await file.open(cache, viewing.url) }
            catch { return Download(result: .failure(.download)) }
            return await cache.download(target, source: { _ in file })
        }
        copying = copy
        let result = await withTaskCancellationHandler { await copy.value } onCancel: { copy.cancel() }
        guard generation == id else { throw .cancelled } // the replacing event owns cleanup
        if Task.isCancelled {
            await discardCopy(copy)
            if generation == id { shareState(.idle) }
            throw .cancelled
        }
        copying = nil
        guard case .success(let url) = result.result else {
            shareState(.failed)
            throw .preparationFailed
        }
        deliveries[url] = opening
        shareState(.delivering)
        return PDFDelivery(url: url, suggestedName: Self.suggestedName(state.name))
    }

    func discardCopy(_ copy: Task<Download, Never>) async {
        let result = await copy.value
        guard copying == copy else { return }
        if case .success(let url) = result.result { await cache.remove(url) }
        if copying == copy { copying = nil }
    }

    public func finish(_ delivery: PDFDelivery) async {
        guard let owner = deliveries.removeValue(forKey: delivery.url) else { return }
        await cache.remove(delivery.url)
        if viewing == owner { shareState(.idle) }
    }

    private func shareState(_ value: TransferState.Sharing) {
        state.sharing = value
        publish(state.phase)
    }

    static func suggestedName(_ original: String) -> String {
        let hasPDF = original.lowercased().hasSuffix(".pdf")
        let stem = hasPDF ? String(original.dropLast(4)) : original
        var name = ""
        for scalar in stem.unicodeScalars {
            let category = scalar.properties.generalCategory
            let invalid = category == .control || category == .format || category == .lineSeparator
                || category == .paragraphSeparator || "/\\:".unicodeScalars.contains(scalar)
                || (scalar == "." && (name.isEmpty || name.last == "."))
            let piece = invalid ? "_" : String(scalar)
            guard name.utf8.count + piece.utf8.count <= 251 else { break }
            name += piece
        }
        return (name.isEmpty ? "arquivo" : name) + ".pdf"
    }
}
