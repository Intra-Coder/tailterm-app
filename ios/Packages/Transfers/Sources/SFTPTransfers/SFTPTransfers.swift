import Access
import FileBrowser
import FileListing
import Foundation
import PreviewTransfers
import Synchronization
import Transfers

/// Supply the current authenticated channels without dialing or waiting.
public struct SFTPTransfers: Sendable, CustomReflectable {
    private let current: @Sendable () -> FileChannels?
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public init(current: @escaping @Sendable () -> FileChannels?) {
        self.current = current
    }

    public func source(_ path: RemotePath) -> any TransferSource {
        SFTPSource { [channels = current()] () throws(FileChannelError) in
            guard let channels else { throw .access(.dropped) }
            return try await channels.openDownload(path.bytes)
        }
    }

    /// The visit owner forwards this result before replacing its channels.
    public static func end(of channels: FileChannels) async -> VisitEnd? {
        await channels.end().map(visitEnd)
    }

    static func visitEnd(_ cause: LinkEnd) -> VisitEnd {
        switch cause {
        case .closed: .cancelled
        case .failed(.machineRemoved): .machineRemoved
        case .failed(let reason): end(reason)
        }
    }

    static func failure(_ error: FileChannelError) -> FileError {
        switch error {
        case .missing: .missing
        case .permission: .permission
        case .notFile, .tooManyLinks, .failed: .failed
        case .access(.channelEnded), .access(.wrongPurpose): .failed
        case .access(.sftpUnavailable): .ended(.dropped)
        case .access(let reason): .ended(end(reason))
        }
    }

    private static func end(_ reason: AccessError) -> VisitEnd {
        switch reason {
        case .outsideTailnet, .vpnOff, .unreachable: .unreachable
        case .hostKeyMismatch, .identityReplaced, .trust(.mismatch): .identityMismatch
        case .declined, .cancelled, .trust(.cancelled), .trustWithdrawn, .machineRemoved: .cancelled
        case .approvalDenied: .approvalDenied
        case .approvalExpired: .approvalExpired
        case .chooseMachine: .chooseMachine
        case .dropped: .dropped
        case .sftpUnavailable: .sftpUnavailable
        case .trust, .unanswered, .identityRequired, .loginRefused, .policyDenied,
             .unknownLoginUser, .channelRefused, .channelEnded, .wrongPurpose: .refused
        }
    }

    /// MarkdownPreview serializes demands for the same path in a document.
    public func previews(for visit: Transfers) -> PreviewTransfers {
        previews(for: visit) { channels, path throws(FileChannelError) in
            try await channels.attributes(path, followingLinks: false)
        }
    }

    func previews(for visit: Transfers, attributes: @escaping @Sendable
                  (FileChannels, [UInt8]) async throws(FileChannelError) -> RemoteAttributes) -> PreviewTransfers {
        let checked = Mutex<[RemotePath: PreviewTransfers.Binding]>([:])
        return PreviewTransfers(visit: visit, stat: { path throws(FileError) in
            _ = checked.withLock { $0.removeValue(forKey: path) }
            guard !Task.isCancelled else { throw .ended(.cancelled) }
            guard let channels = current() else { throw .ended(.dropped) }
            do throws(FileChannelError) {
                let resolved = try await channels.resolve(path.bytes)
                let info = try await attributes(channels, resolved)
                let name = resolved.split(separator: 47).last
                let kind: Entry.Kind
                switch info.kind {
                case .folder: kind = .folder
                case .file:
                    guard name != nil else { throw .notFile }
                    kind = .file
                    let physical = RemotePath(bytes: resolved)
                    let pinned = SFTPTransfers { current() === channels ? channels : nil }
                    checked.withLock { $0[path] = (physical, pinned.source) }
                case .other: return nil
                case .link: throw .notFile
                }
                return Entry(name: name.map(Array.init) ?? resolved, kind: kind,
                             size: info.size.flatMap(UInt64.init(exactly:)),
                             modifiedAt: info.modified.map { Date(timeIntervalSince1970: Double($0)) })
            } catch { throw Self.failure(error) }
        }, binding: { path in checked.withLock { $0.removeValue(forKey: path) } },
           reset: { checked.withLock { $0.removeAll() } })
    }
}
