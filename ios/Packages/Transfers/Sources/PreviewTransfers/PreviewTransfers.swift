import FileBrowser
import FileListing
import Foundation
import Preview
import Transfers

/// One adapter per document. The composition supplies the current link's following stat.
public struct PreviewTransfers: PreviewDownloads, CustomReflectable {
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public typealias Stat = @Sendable (RemotePath) async throws(FileError) -> Entry?
    private let visit: Transfers
    private let metadata: Stat
    package typealias Binding = (path: RemotePath, source: Transfers.Source)
    private let binding: (@Sendable (RemotePath) -> Binding?)?
    private let reset: @Sendable () -> Void

    package init(visit: Transfers, stat: @escaping Stat,
                 binding: @escaping @Sendable (RemotePath) -> Binding?, reset: @escaping @Sendable () -> Void) {
        self.visit = visit
        metadata = stat
        self.binding = binding
        self.reset = reset
    }

    public init(visit: Transfers, stat: @escaping Stat) {
        self.visit = visit
        metadata = stat
        binding = nil
        reset = {}
    }

    public func stat(_ path: RemotePath) async throws(FileError) -> Entry? {
        do { return try await metadata(path) }
        catch {
            if case .ended(.identityMismatch) = error { await visit.send(.ended(.identityMismatch)) }
            throw error
        }
    }

    public func preview(_ path: RemotePath, limit: UInt64,
                        accept: @escaping @Sendable (UInt64) async -> Bool) async throws(ImageFailure) -> URL {
        let checked = binding?(path)
        if binding != nil && checked == nil { throw ImageFailure.failed }
        do { return try await visit.preview(checked?.path ?? path, limit: limit, pinned: checked?.source, accept: accept) }
        catch {
            switch error {
            case .missing: throw .missing
            case .permission: throw .refused
            case .tooLarge: throw .tooLarge
            case .noSpace: throw .noSpace
            case .identityMismatch, .dropped, .cancelled, .visit: throw .dropped
            case .download, .cannotOpen: throw .failed
            }
        }
    }

    public func clear() async -> Bool {
        reset()
        return await visit.clearPreviews()
    }
}
