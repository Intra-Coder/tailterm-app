import Access
import CryptoKit
@_spi(RemotePublication) import Drafts
import Editor
import FileBrowser
import Foundation
import Machines

/// Reads and writes only through the authenticated connection that Files lends.
struct FilesEditorTransport: TextReader, EditorSaver {
    let channels: FilesChannels
    let destination: Data
    let drafts: DraftStore
    let trust: TrustStore
    let attempt: TrustAttempt
    let saveState: FilesSaveState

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
        await saveState.resetProblem()
        let bytes = request.edit.fileBytes
        guard bytes.count <= 1_048_576 else { throw .tooLarge }
        guard request.destination == destination, let content = request.edit.contentVersion else { throw .failed }
        let link = try active()
        do {
            let expected = try await comparison(for: request, link: link)
            try ensureActive(link)
            let physical = try await link.resolve(Array(request.path))
            guard physical.elementsEqual(destination) else { throw SaveFailure.conflict }
            let attributes = try await link.attributes(physical, followingLinks: false)
            guard attributes.kind == .file, let group = attributes.group, let mode = attributes.mode else {
                throw SaveFailure.permission
            }
            try await link.checkWritable(physical)
            let visitor = try await standing(on: link)
            let reserved: DraftPublication
            do throws(DraftError) {
                reserved = try await drafts.reservePublication(request.edit, path: request.path, destination: destination,
                                                               host: link.link.key, visitor: visitor, generation: request.generation)
            } catch {
                await saveState.reservationFailed(error)
                throw SaveFailure.failed
            }

            return try await send(request, expected: expected, content: content, bytes: bytes, physical: physical,
                                  group: group, mode: mode & 0o7777, link: link, reserved: reserved, visitor: visitor)
        } catch { throw failure(error) }
    }

    private func comparison(for request: SaveRequest, link: FileChannels) async throws -> Version {
        if case .resolveConflict = request.intent {
            var buffer = TextBuffer()
            let observed = try await read(request.path, into: &buffer)
            try ensureActive(link)
            guard await saveState.askToReplace(request.edit.text) else { throw SaveFailure.conflict }
            try ensureActive(link)
            return observed
        }
        return request.edit.base
    }

    private func send(_ request: SaveRequest, expected: Version, content: Version, bytes: Data, physical: [UInt8],
                      group: Int64, mode: Int32, link: FileChannels, reserved: DraftPublication,
                      visitor: MachineStanding) async throws -> Version {
        var created = false
        let staged: RemoteAttributes
        let marked: DraftPublication
        do {
            try ensureActive(link)
            let staging = try await link.createStaging(Array(reserved.temporary))
            created = true
            defer { staging.close() }
            staged = try await staging.finish(Array(bytes), group: group, mode: mode)
            guard staged.kind == .file, staged.size == Int64(bytes.count) else { throw SaveFailure.failed }
            guard try await link.resolve(Array(request.path)) == physical else { throw SaveFailure.conflict }
            let currentVisitor = try await standing(on: link)
            marked = try await drafts.markPublication(reserved, host: link.link.key, visitor: currentVisitor)
        } catch {
            if created { await removeStage(reserved, on: link) }
            do {
                try await drafts.confirmPublication(reserved, result: .notSent, path: request.path,
                                                    destination: destination, host: link.link.key, visitor: visitor)
            } catch { throw SaveFailure.unknown }
            throw failure(error)
        }

        // Once the journal is marked, a missing answer leaves the whole edit
        // and the attempt intact, even if the transport is already unavailable.
        do { try ensureActive(link) } catch { throw SaveFailure.unknown }
        let command = FilesPublicationCommand.make(temporary: marked.temporary, destination: destination,
                                                   group: group, mode: mode, base: expected)
        await saveState.waitingForLock()
        let answer = await Self.execute(command, on: link)
        await saveState.finishedWithLock(answer == .exited(43) ? destination : nil)
        let version = Version(size: content.size, seconds: staged.modified, sha256: content.sha256)
        let result: DraftPublicationResult
        let refusal: SaveFailure?
        switch answer {
        case .exited(0): result = .published(version); refusal = nil
        case .exited(40): result = .rejected; refusal = .conflict
        case .exited(41): result = .rejected; refusal = .permission
        case .exited(42): result = .rejected; refusal = .missing
        case .exited(43): result = .rejected; refusal = .lockUnavailable
        case .refused: result = .rejected; refusal = .failed
        default: throw SaveFailure.unknown
        }
        do {
            let currentVisitor = try await standing(on: link)
            try await drafts.confirmPublication(marked, result: result, path: request.path, destination: destination,
                                                host: link.link.key, visitor: currentVisitor)
        } catch { throw SaveFailure.unknown }
        if let refusal {
            await removeStage(marked, on: link)
            throw refusal
        }
        return version
    }

    func verify(_ reference: PendingRef, path: Data) async -> EditorSession.Verification {
        guard reference.original == path, reference.destination == destination else {
            return .failed("Abra o caminho original para verificar o salvamento.")
        }
        do {
            let link = try active()
            let visitor = try await standing(on: link)
            let proof = try await drafts.reservePublication(checking: reference, scope: DraftScope(attempt),
                                                             path: path, destination: destination,
                                                             host: link.link.key, visitor: visitor)
            if !reference.publishing {
                try ensureActive(link)
                try await drafts.confirmPublication(proof, result: .notSent, path: path,
                                                    destination: destination, host: link.link.key, visitor: visitor)
                await removeStage(proof, on: link)
                return .previous
            }
            var buffer = TextBuffer()
            let observed = try await read(path, into: &buffer)
            // Seeing an older or different file cannot prove that a command
            // without an answer is finished. Keep the attempt in either case.
            guard observed.sha256 == reference.sentHash else {
                return .failed("Os bytes enviados ainda não puderam ser confirmados. Seu texto continua guardado.")
            }
            try Task.checkCancellation()
            let currentVisitor = try await standing(on: link)
            try await drafts.confirmPublication(proof, result: .verified(observed), path: path,
                                                destination: destination, host: link.link.key, visitor: currentVisitor)
            return .sent
        } catch {
            return .failed("Não foi possível confirmar o salvamento. Seu texto continua guardado.")
        }
    }

    private func active() throws(SaveFailure) -> FileChannels {
        guard let link = channels.current else {
            throw channels.end == .identityMismatch ? .identityMismatch : .dropped
        }
        try ensureActive(link)
        return link
    }

    private func ensureActive(_ link: FileChannels) throws(SaveFailure) {
        guard !Task.isCancelled, channels.current === link else {
            throw channels.end == .identityMismatch ? .identityMismatch : .dropped
        }
    }

    private func standing(on link: FileChannels) async throws -> MachineStanding {
        let visitor = try await trust.standing(of: attempt)
        try ensureActive(link)
        guard visitor.machine == link.link.machine, visitor.epoch == link.link.epoch,
              visitor.keys.contains(link.link.key), !visitor.isDisputed else { throw SaveFailure.identityMismatch }
        return visitor
    }

    private func removeStage(_ publication: DraftPublication, on link: FileChannels) async {
        if channels.current === link { try? await link.remove(Array(publication.temporary)) }
    }

    private func failure(_ error: any Error) -> SaveFailure {
        if let known = error as? SaveFailure { return known }
        if let read = error as? ReadFailure {
            switch read {
            case .tooLarge: return .tooLarge
            case .permission: return .permission
            case .missing: return .missing
            case .dropped: return .dropped
            case .identityMismatch: return .identityMismatch
            default: return .failed
            }
        }
        switch error as? FileChannelError {
        case .missing: return .missing
        case .permission: return .permission
        case .access(.hostKeyMismatch), .access(.identityReplaced), .access(.trust(.mismatch)):
            return .identityMismatch
        case .access(.dropped), .access(.cancelled), .access(.sftpUnavailable): return .dropped
        default: return error is CancellationError ? .dropped : .failed
        }
    }

    private static func execute(_ command: [UInt8], on link: FileChannels) async -> ChannelEnd? {
        await withTaskGroup(of: ChannelEnd?.self) { race in
            race.addTask {
                do throws(AccessError) {
                    let channel = try await link.run(command)
                    defer { channel.close() }
                    while let output = await channel.read() {
                        if case .ended(let reason) = output { return reason }
                    }
                    return nil
                } catch {
                    return error == .channelRefused ? .refused : .lost(error)
                }
            }
            race.addTask {
                try? await Task.sleep(for: .seconds(30))
                return nil
            }
            let answer = await race.next() ?? nil
            race.cancelAll()
            return answer
        }
    }
}
