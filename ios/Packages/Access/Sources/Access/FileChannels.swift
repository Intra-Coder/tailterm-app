import Machines

public enum FileChannelError: Error, Equatable {
    case missing, permission, notFile, tooManyLinks
    /// The Machine refused for another reason, or its answer broke the protocol.
    case failed
    case access(AccessError)
}

/// SFTP and commands on the one connection of a visit. Names are bytes. Calls may overlap.
/// Cancelling a call gives up its answer: what was already asked of the Machine may still happen.
public final class FileChannels: Sendable {
    public let link: AuthenticatedLink
    private let files: any SSHFiles

    init(_ files: any SSHFiles, link: AuthenticatedLink) {
        self.files = files
        self.link = link
    }

    deinit { files.close() }

    public func realPath(_ name: [UInt8]) async throws(FileChannelError) -> [UInt8] {
        try await call { files throws(SSHCode) in try files.realPath(name) }
    }
    /// Follows every link, at most 40. The path must exist.
    public func resolve(_ name: [UInt8]) async throws(FileChannelError) -> [UInt8] {
        try await call { files throws(SSHCode) in try files.resolve(name) }
    }
    /// The target as written in the link.
    public func readLink(_ name: [UInt8]) async throws(FileChannelError) -> [UInt8] {
        try await call { files throws(SSHCode) in try files.readLink(name) }
    }
    public func list(_ name: [UInt8]) async throws(FileChannelError) -> [RemoteEntry] {
        try await call { files throws(SSHCode) in try files.list(name) }
    }
    public func attributes(_ name: [UInt8], followingLinks: Bool) async throws(FileChannelError) -> RemoteAttributes {
        try await call { files throws(SSHCode) in try followingLinks ? files.stat(name) : files.lstat(name) }
    }
    public func checkWritable(_ name: [UInt8]) async throws(FileChannelError) {
        try await call { files throws(SSHCode) in try files.checkWritable(name) }
    }
    public func remove(_ name: [UInt8]) async throws(FileChannelError) {
        try await call { files throws(SSHCode) in try files.remove(name) }
    }
    public func openDownload(_ name: [UInt8]) async throws(FileChannelError) -> FileDownload {
        FileDownload(try await call(discard: { (download: any SSHDownload) in download.close() }) {
            files throws(SSHCode) in try files.openDownload(name)
        }, channels: self)
    }
    /// A file that must not exist. Cancelling may leave it on the Machine.
    public func createStaging(_ name: [UInt8]) async throws(FileChannelError) -> StagingFile {
        StagingFile(try await call(discard: { (staging: any SSHStaging) in staging.close() }) {
            files throws(SSHCode) in try files.createStaging(name)
        }, channels: self)
    }
    /// Read it to the end. Without `.exited` or `.refused`, the command may have run.
    public func run(_ command: [UInt8]) async throws(AccessError) -> CommandChannel { try await link.run(command) }

    /// The end of the visit, also while idle. Same as `AuthenticatedLink.end`.
    public func end() async -> LinkEnd? { await link.end() }
    /// Ends the visit, its connection included.
    public func close() async { await link.close() }

    private func call<Value: Sendable>(
        discard: @escaping @Sendable (Value) -> Void = { _ in },
        _ work: @escaping @Sendable (any SSHFiles) throws(SSHCode) -> Value
    ) async throws(FileChannelError) -> Value {
        try await fileCall(on: link.core, discard: discard) { [files] () throws(SSHCode) in try work(files) }
    }
}

public final class FileDownload: Sendable {
    public let attributes: RemoteAttributes
    private let download: any SSHDownload
    private let channels: FileChannels

    init(_ download: any SSHDownload, channels: FileChannels) {
        self.download = download
        self.channels = channels
        attributes = download.attributes
    }

    deinit { download.close() }

    /// Only a piece with `last` completes the file. On an error or cancellation, discard the rest:
    /// the download is over.
    public func next() async throws(FileChannelError) -> (bytes: [UInt8], last: Bool) {
        do throws(FileChannelError) {
            return try await fileCall(on: channels.link.core) { [download] () throws(SSHCode) in try download.next() }
        } catch {
            download.close()
            throw error
        }
    }

    public func close() { download.close() }
}

public final class StagingFile: Sendable {
    private let staging: any SSHStaging
    private let channels: FileChannels

    init(_ staging: any SSHStaging, channels: FileChannels) {
        self.staging = staging
        self.channels = channels
    }

    deinit { staging.close() }

    /// Works once. The group is confirmed before any content is sent.
    public func finish(_ content: [UInt8], group: Int64, mode: Int32) async throws(FileChannelError) -> RemoteAttributes {
        try await fileCall(on: channels.link.core) { [staging] () throws(SSHCode) in
            try staging.finish(content, group: group, mode: mode)
        }
    }

    /// The file remains on the Machine.
    public func close() { staging.close() }
}

private func fileCall<Value: Sendable>(
    on core: LinkCore, discard: @escaping @Sendable (Value) -> Void = { _ in },
    _ work: @escaping @Sendable () throws(SSHCode) -> Value
) async throws(FileChannelError) -> Value {
    if let cause = core.cause { throw .access(cause) }
    switch await attempt(discard: discard, work) {
    case nil: throw .access(.cancelled)
    case .success(let value): return value
    case .failure(.missing): throw .missing
    case .failure(.permission): throw .permission
    case .failure(.notFile): throw .notFile
    case .failure(.tooManyLinks): throw .tooManyLinks
    case .failure(let code) where code.endsConnection || code == .filesUnavailable:
        let cause = await core.failure(code)
        // The link is up: this one request failed.
        throw cause == .channelEnded ? .failed : .access(cause)
    case .failure: throw .failed
    }
}
