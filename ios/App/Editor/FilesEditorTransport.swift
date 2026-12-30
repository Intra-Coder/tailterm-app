import Access
import CryptoKit
import Drafts
import Editor
import FileBrowser
import Foundation

/// Reads and writes only through the authenticated connection that Files lends.
struct FilesEditorTransport: TextReader, EditorSaver {
    let channels: FilesChannels
    let destination: Data

    func read(_ path: Data, into buffer: inout TextBuffer) async throws(ReadFailure) -> Version {
        guard let link = channels.current else {
            throw channels.end == .identityMismatch ? .identityMismatch : .dropped
        }
        do {
            let physical = try await link.resolve(Array(path))
            guard physical.elementsEqual(destination) else { throw ReadFailure.failed }
            let handle = try await link.openDownload(physical)
            defer { handle.close() }
            let initial = handle.attributes
            try buffer.begin(size: initial.size.flatMap(UInt64.init(exactly:)))
            var count: UInt64 = 0
            var digest = SHA256()
            while true {
                try Task.checkCancellation()
                let next = try await handle.next()
                let bytes = Data(next.bytes)
                try buffer.append(bytes)
                count += UInt64(bytes.count)
                digest.update(data: bytes)
                if next.last { break }
            }
            let final = try await link.attributes(physical, followingLinks: false)
            let currentDestination = try await link.resolve(Array(path))
            guard channels.current === link else {
                throw channels.end == .identityMismatch ? ReadFailure.identityMismatch : ReadFailure.dropped
            }
            guard final.kind == .file, final.size.flatMap(UInt64.init(exactly:)) == count,
                  final.modified == initial.modified, currentDestination == physical else {
                throw ReadFailure.failed
            }
            return Version(size: count, seconds: final.modified, sha256: Data(digest.finalize()))
        } catch let failure as ReadFailure {
            throw failure
        } catch let failure as FileChannelError {
            switch failure {
            case .missing: throw .missing
            case .permission: throw .permission
            case .access(.hostKeyMismatch), .access(.identityReplaced), .access(.trust(.mismatch)):
                throw .identityMismatch
            case .access(.dropped), .access(.cancelled), .access(.sftpUnavailable): throw .dropped
            default: throw .failed
            }
        } catch {
            throw .failed
        }
    }

    func save(_ request: SaveRequest) async throws(SaveFailure) -> Version {
        throw .failed
    }
}
