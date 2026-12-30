import Access
import FileBrowser
import FileListing
import Foundation
import Machines

extension AccessError {
    var visitEnd: VisitEnd {
        switch self {
        case .hostKeyMismatch, .identityReplaced, .trust(.mismatch): .identityMismatch
        case .machineRemoved: .machineRemoved
        case .chooseMachine: .chooseMachine
        case .sftpUnavailable, .channelRefused, .channelEnded: .sftpUnavailable
        case .approvalExpired: .approvalExpired
        case .approvalDenied: .approvalDenied
        case .unreachable, .vpnOff, .outsideTailnet: .unreachable
        case .cancelled, .declined, .unanswered, .trustWithdrawn, .trust(.declined), .trust(.cancelled): .cancelled
        case .loginRefused, .policyDenied, .unknownLoginUser, .trust, .identityRequired, .wrongPurpose: .refused
        case .dropped: .dropped
        }
    }

    /// The same cause once SFTP has opened: a Machine that served files did not stop offering them.
    var openVisitEnd: VisitEnd { visitEnd == .sftpUnavailable ? .sftpLost : visitEnd }
}

/// One SFTP subsystem on a dedicated, authenticated link. Access owns the
/// blocking work. Calls can overlap while this actor waits for their replies.
actor SFTPVisit: RemoteFiles {
    private let channels: FileChannels
    private let notify: @Sendable (AccessError) async -> Void
    private var ending: Task<VisitEnd, Never>?

    init(_ channels: FileChannels, notify: @escaping @Sendable (AccessError) async -> Void) {
        self.channels = channels
        self.notify = notify
    }

    private func finish(_ cause: AccessError) async -> VisitEnd {
        if let ending { return await ending.value }
        let task = Task { [notify, channels] in
            // The surfaces may wait for a read to release its handle.
            async let closing: Void = channels.close()
            await notify(cause)
            await closing
            return cause.openVisitEnd
        }
        ending = task
        return await task.value
    }

    func end() async -> VisitEnd {
        switch await channels.end() {
        case .failed(let cause): return await finish(cause)
        case .closed: return await finish(.cancelled)
        case nil: return .cancelled // The browser stopped observing.
        }
    }

    func removed() async { _ = await finish(.machineRemoved) }

    func invalidateIdentity(_ received: HostKey? = nil) async { _ = await finish(.hostKeyMismatch(received)) }

    func close() async {
        await channels.close()
        _ = await end()
    }

    private func call<T: Sendable>(_ operation: @Sendable (FileChannels) async throws(FileChannelError) -> T)
        async throws(FileError) -> T {
        if let ending { throw .ended(await ending.value) }
        let value: T
        do { value = try await operation(channels) }
        catch {
            if let ending { throw .ended(await ending.value) }
            switch error {
            case .missing: throw .missing
            case .permission: throw .permission
            case .notFile, .tooManyLinks, .failed: throw .failed
            // An obsolete navigation loses just its own reply, not the visit.
            case .access(.cancelled) where Task.isCancelled: throw .failed
            case .access(let cause): throw .ended(await finish(cause))
            }
        }
        if let ending { throw .ended(await ending.value) }
        return value
    }

    func realpath(_ path: RemotePath) async throws(FileError) -> RemotePath {
        let bytes = try await call { channels throws(FileChannelError) in try await channels.realPath(path.bytes) }
        return RemotePath(bytes: bytes)
    }

    func readLink(_ path: RemotePath) async throws(FileError) -> RemotePath {
        let bytes = try await call { channels throws(FileChannelError) in try await channels.readLink(path.bytes) }
        return RemotePath(bytes: bytes)
    }

    func stat(_ path: RemotePath, follow: Bool) async throws(FileError) -> Entry {
        let attributes = try await call { channels throws(FileChannelError) in
            try await channels.attributes(path.bytes, followingLinks: follow)
        }
        return attributes.entry(path.bytes.split(separator: 47).last.map(Array.init) ?? [47])
    }

    func list(_ path: RemotePath) async throws(FileError) -> [Entry] {
        // FileChannels.list is atomic. Only the transport sees READDIR pages and EOF.
        let rows = try await call { channels throws(FileChannelError) in try await channels.list(path.bytes) }
        return rows.map { $0.attributes.entry($0.name) }
    }
}

private extension RemoteAttributes {
    func entry(_ name: [UInt8]) -> Entry {
        let type: Entry.Kind = switch kind {
        case .folder: .folder
        case .link: .link(target: nil, state: .unknown)
        case .file, .other: .file
        }
        return Entry(name: name, kind: type, size: size.flatMap(UInt64.init(exactly:)),
                     modifiedAt: modified.map { Date(timeIntervalSince1970: Double($0)) })
    }
}
