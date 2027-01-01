import Access
import FileBrowser
import FileListing
import Machines
import Synchronization
import Testing
@testable import Tailterm

private let target = Target(machine: MachineID("aurora")!, loginUser: "demo", mark: nil)
private func path(_ text: String) -> RemotePath { RemotePath(bytes: Array(text.utf8)) }

private func visit(_ access: TestAccess) -> FileBrowser<Target> {
    FileBrowser(machine: target) { target, _ in
        do throws(AccessError) {
            let link = try await access.connect(target, purpose: .files, ui: TestUI())
            return .success(SFTPVisit(try await link.openFiles()) { _ in })
        } catch { return .failure(error.visitEnd) }
    }
}

@Suite struct FilesAccessTests {
    @Test func filesHaveTheirOwnLoginAndRepeatTheSameFolder() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        access.transport.script.files = tree
        tree["/demo/Notas"] = .folder
        tree["/demo/Notas/ dia.txt "] = .file([1, 2])
        tree["/demo/atalho"] = .link(Array("Notas/ dia.txt ".utf8))
        tree["/demo/.oculto"] = .file([])
        let browser = visit(access)
        await browser.send(.start)
        #expect(await browser.state.folder == path("/demo"))
        #expect(await browser.state.hasOmittedHidden)
        let rows = await browser.state.entries
        try #require(rows.count == 2)
        let intent = await browser.send(.open(rows[1], in: path("/demo")))
        #expect(intent?.destination == path("/demo/Notas/ dia.txt "))
        #expect(intent?.size == 2)
        tree.fail("/demo/Notas", .fileFailed)
        await browser.send(.open(rows[0], in: path("/demo")))
        #expect(await browser.state.failure?.error == .failed)
        #expect(await browser.state.entries == rows)
        tree.fail("/demo/Notas", .internal) // The probe says that the connection is still alive.
        await browser.send(.retry)
        #expect(await browser.state.phase == .ready)
        #expect(await browser.state.failure?.error == .failed)
        tree.fail("/demo/Notas", nil)
        await browser.send(.retry)
        #expect(await browser.state.folder == path("/demo/Notas"))
        #expect(access.calls.map(\.1) == [.files])
        let connection = try #require(access.transport.connections.first)
        #expect(connection.channels.isEmpty)
        await browser.send(.close)
        #expect(connection.ended == .closed)
    }

    @Test func idleMismatchIsTerminal() async throws {
        let access = TestAccess()
        access.transport.script.files = FakeFiles(home: "/demo")
        let browser = visit(access)
        await browser.send(.start)
        try #require(await browser.state.phase == .ready)
        let connection = try #require(access.transport.connections.first)
        connection.present(FakeKey.b, rekey: true)
        let limit = ContinuousClock.now + .seconds(3)
        while await browser.state.phase == .ready, ContinuousClock.now < limit { await Task.yield() }
        #expect(await browser.state.phase == .ended(.identityMismatch))
        await browser.send(.reconnect)
        #expect(access.calls.count == 1)
        await browser.send(.close)
    }

    @Test func aLostSubsystemEndsTheVisitEvenWithSSHStillAlive() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        access.transport.script.files = tree
        tree["/demo/a"] = .link([98])
        tree.fail("/demo/a", .filesUnavailable)
        let browser = visit(access)
        await browser.send(.start)
        #expect(await browser.state.phase == .ended(.sftpLost))
        #expect(await browser.state.entries.isEmpty)
        #expect(access.transport.connections.first?.ended == .closed)
        await browser.send(.close)
    }

    @Test func accessReasonsControlVisitActions() {
        // The same causes before and after SFTP has opened once.
        for cause in [AccessError.sftpUnavailable, .channelEnded, .channelRefused] {
            #expect(cause.visitEnd == .sftpUnavailable)
            #expect(cause.openVisitEnd == .sftpLost)
        }
        #expect(!BrowserState(phase: .ended(.sftpUnavailable)).canReconnect)
        #expect(BrowserState(phase: .ended(.sftpLost)).canReconnect)
        #expect(AccessError.dropped.openVisitEnd == .dropped)
        #expect(AccessError.hostKeyMismatch(nil).openVisitEnd == .identityMismatch)
        #expect(AccessError.machineRemoved.visitEnd == .machineRemoved)
        #expect(!BrowserState(phase: .ended(.machineRemoved)).canReconnect)
        #expect(AccessError.hostKeyMismatch(nil).visitEnd == .identityMismatch)
        #expect(AccessError.trust(.mismatch(FakeKey.b.display)).visitEnd == .identityMismatch)
        #expect(AccessError.identityReplaced.visitEnd == .dropped)
        #expect(AccessError.trust(.corrupt).visitEnd == .refused)
        #expect(AccessError.unanswered.visitEnd == .cancelled)
        #expect(AccessError.trustWithdrawn.visitEnd == .cancelled)
        #expect(AccessError.declined.visitEnd == .cancelled)
        #expect(AccessError.vpnOff.visitEnd == .unreachable)
        #expect(AccessError.approvalExpired.visitEnd == .approvalExpired)
        #expect(AccessError.approvalDenied.visitEnd == .approvalDenied)
    }

    @MainActor @Test func initialEmptyAndHiddenOnlyDoNotShareAPlaceholder() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        access.transport.script.files = tree
        let screen = FilesModel(target: target) { target, _ in
            do throws(AccessError) {
                let link = try await access.connect(target, purpose: .files, ui: TestUI())
                return .success(SFTPVisit(try await link.openFiles()) { _ in })
            } catch { return .failure(error.visitEnd) }
        }
        defer { screen.close() }
        #expect(screen.listing.content == .unread)
        let deadline = ContinuousClock.now + .seconds(4)
        await screen.perform(.start)
        while screen.state.folder == nil, ContinuousClock.now < deadline { await Task.yield() }
        try #require(screen.listing.content == .empty)
        tree["/demo/.rascunho"] = .file([])
        await screen.perform(.refresh)
        while !screen.state.hasOmittedHidden, ContinuousClock.now < deadline { await Task.yield() }
        try #require(screen.listing.content == .onlyHidden)
        await screen.perform(.toggleHidden)
        while screen.rows.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        #expect(screen.listing.content == .visible)
        #expect(screen.rows.count == 1)
    }

    @MainActor @Test func screenKeepsListingAndPresentsOnlyConfirmedMetadata() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        access.transport.script.files = tree
        tree["/demo/diário.txt"] = .file([1])
        tree["/demo/Área"] = .folder
        let screen = FilesModel(target: target) { target, _ in
            do throws(AccessError) {
                let link = try await access.connect(target, purpose: .files, ui: TestUI())
                return .success(SFTPVisit(try await link.openFiles()) { _ in })
            } catch { return .failure(error.visitEnd) }
        }
        await screen.perform(.start)
        let deadline = ContinuousClock.now + .seconds(5)
        while screen.rows.count != 2, ContinuousClock.now < deadline { await Task.yield() }
        try #require(screen.rows.count == 2)
        let folder = screen.rows[0].entry
        let file = screen.rows[1].entry
        tree.fail("/demo/Área", .permission)
        await screen.perform(.open(folder, in: path("/demo")))
        while screen.state.failure == nil, ContinuousClock.now < deadline { await Task.yield() }
        #expect(screen.state.failure?.error == .permission)
        #expect(screen.rows.count == 2)
        tree["/demo/diário.txt"] = .file([1, 2, 3])
        await screen.perform(.open(file, in: path("/demo")))
        #expect(screen.details?.intent.size == 3)
        #expect(screen.state.backLeavesVisit)
        screen.close()
    }

    @Test func onlyExplicitEndIncludingLastBytesCompletesARead() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        access.transport.script.files = tree
        let expected = [UInt8](repeating: 1, count: 32_768) + [2, 3]
        tree["/demo/documento"] = .file(expected)
        let link = try await access.connect(target, purpose: .files, ui: TestUI())
        let channels = try await link.openFiles()
        let name = path("/demo/documento").bytes
        let stream = try await channels.openDownload(name)
        let first = try await stream.next()
        #expect(!first.last)
        let tail = try await stream.next()
        #expect(tail.last)
        #expect(first.bytes + tail.bytes == expected)
        stream.close()

        let interrupted = try await channels.openDownload(name)
        let prefix = try await interrupted.next()
        #expect(!prefix.last)
        access.transport.connections.first?.end(.dropped)
        do {
            _ = try await interrupted.next()
            Issue.record("Incomplete read accepted")
        } catch { #expect(error == .access(.dropped)) }
        await channels.close()
    }

    @MainActor @Test func losingTheWindowWhileOpeningCancelsLogin() async throws {
        let access = TestAccess()
        access.transport.script.trusted = { _ in }
        var screen: FilesModel? = FilesModel(target: target) { target, _ in
            do throws(AccessError) {
                let link = try await access.connect(target, purpose: .files, ui: TestUI())
                return .success(SFTPVisit(try await link.openFiles()) { _ in })
            } catch { return .failure(error.visitEnd) }
        }
        screen?.send(.start)
        let deadline = ContinuousClock.now + .seconds(3)
        while access.transport.connections.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        let connection = try #require(access.transport.connections.first)
        screen = nil
        while connection.ended == nil, ContinuousClock.now < deadline { await Task.yield() }
        #expect(connection.ended == .closed)
        connection.close()
    }

    /// A slow answer that nobody waits for any more is not the end of the visit.
    @Test func tappingAnotherFolderDuringASlowQueryKeepsTheVisit() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        access.transport.script.files = tree
        tree["/demo/Lenta"] = .folder
        tree["/demo/Outra"] = .folder
        let browser = visit(access)
        await browser.send(.start)
        let rows = await browser.state.entries
        try #require(rows.count == 2)
        let connection = try #require(access.transport.connections.first)
        // The failure asks for a probe of the connection, and the probe waits.
        connection.holdsProbes = true
        let idle = connection.blockedCalls
        tree.fail("/demo/Lenta", .internal)
        let slow = Task { await browser.send(.open(rows[0], in: path("/demo"))) }
        let limit = ContinuousClock.now + .seconds(3)
        while connection.blockedCalls == idle, ContinuousClock.now < limit { await Task.yield() }
        try #require(connection.blockedCalls > idle)
        let other = Task { await browser.send(.open(rows[1], in: path("/demo"))) }
        while await browser.state.pending != .folder(path("/demo/Outra")), ContinuousClock.now < limit { await Task.yield() }
        connection.holdsProbes = false
        _ = await slow.value
        _ = await other.value
        #expect(await browser.state.phase == .ready)
        #expect(await browser.state.folder == path("/demo/Outra"))
        #expect(access.calls.count == 1)
        await browser.send(.close)
    }
}
