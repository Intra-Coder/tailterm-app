import Access
import FileBrowser
import Foundation
@testable import Machines
import Testing
@testable import Tailterm

@Suite struct FilesLoginTests {
    @MainActor @Test func loginReportsTheExactEndToTheWindow() async throws {
        var machine = Machine(manual: "aurora")
        machine.mark = IdentityMark(epoch: nil, all: 0, own: 0)
        let access = TestAccess()
        access.transport.script.files = FakeFiles(home: "/demo")
        let login = FilesLogin(machine: machine, access: access)
        for reason in [AccessError.unanswered, .trustWithdrawn, .declined, .trust(.corrupt),
                       .identityReplaced, .machineRemoved, .hostKeyMismatch(nil), .loginRefused, .vpnOff] {
            access.failure = reason
            let result = await login.open { _ in }
            guard case .failure(let end) = result else { Issue.record("Unexpected login"); return }
            #expect(end == reason.visitEnd)
            #expect(login.window.filesCause == reason)
            #expect(login.window.phase == .ended(.failed(reason, machine: "aurora")))
            #expect(!login.window.isInDoubt)
        }
        access.failure = nil
        let remote = try await login.open { _ in }.get()
        #expect(login.window.sheet == nil)
        #expect(login.window.filesCause == nil)
        #expect(login.window.phase == .filesOpen)
        let connection = try #require(access.transport.connections.last)
        connection.present(FakeKey.b, rekey: true)
        #expect(await remote.end() == .identityMismatch)
        guard case .mismatch(let mismatch) = login.window.sheet else { Issue.record("Missing warning"); return }
        #expect(mismatch.wasOpen)
        #expect(mismatch.key == FakeKey.b.display)
        await remote.close()
    }

    @MainActor @Test func filesKeepTheFirstFullNameOfAnAddress() {
        let address = Machine(manual: "100.64.0.1")
        let mark = IdentityMark(epoch: nil, all: 0, own: 0)
        var first = Machine(reported: "aurora.exemplo.ts.net", ["100.64.0.1"])
        var other = Machine(reported: "brisa.exemplo.ts.net", ["100.64.0.1"])
        first.mark = mark
        other.mark = mark
        let login = FilesLogin(machine: address, access: TestAccess())
        login.follow([first, other])
        #expect(!login.isFor(first))
        #expect(!login.isFor(other))
        login.follow([first])
        login.follow([other])
        #expect(login.isFor(address))
        #expect(login.isFor(first))
        #expect(!login.isFor(other))
    }

    @MainActor @Test func aLateListAnswerCannotReplaceANewerFileLogin() async throws {
        let machine = Machine(manual: "aurora"), access = TestAccess()
        access.transport.script.files = FakeFiles(home: "/demo")
        let (asked, request) = AsyncStream<Void>.makeStream()
        var pending: CheckedContinuation<Reopening, Never>?
        var calls = 0
        let login = FilesLogin(machine: machine, access: access, reopening: { machine in
            calls += 1
            if calls == 1 {
                return await withCheckedContinuation {
                    pending = $0
                    request.yield()
                    request.finish()
                }
            }
            return .open(machine)
        })
        let old = Task { await login.open { _ in } }
        for await _ in asked { break }
        defer { pending?.resume(returning: .open(machine)); pending = nil }
        let current = try await login.open { _ in }.get()
        defer { Task { await current.close() } }
        pending?.resume(returning: .open(machine))
        pending = nil
        guard case .failure(.cancelled) = await old.value else {
            Issue.record("An old answer opened Files")
            return
        }
        #expect(access.calls.count == 1)
        #expect(login.window.phase == .filesOpen)
    }

    /// The list may take long to answer. By then the owner may be somewhere else.
    @MainActor @Test func leavingBeforeTheListAnswersDialsNothing() async throws {
        let machine = Machine(manual: "aurora"), access = TestAccess()
        access.failure = .vpnOff
        var asked = 0, answered = 0
        let reopening: @MainActor (Machine) async -> Reopening = { machine in
            // Nobody sends anything: it ends with the task that waits for it.
            let (held, hold) = AsyncStream<Void>.makeStream()
            asked += 1
            for await _ in held {}
            hold.finish()
            answered += 1
            return .open(machine)
        }
        let deadline = ContinuousClock.now + .seconds(8)
        let login = FilesLogin(machine: machine, access: access, reopening: reopening)
        let visit = Task { await login.open { _ in } }
        while asked < 1, ContinuousClock.now < deadline { await Task.yield() }
        visit.cancel()
        guard case .failure(.cancelled) = await visit.value else { Issue.record("The visit went on"); return }
        #expect(access.calls.isEmpty)

        let window = ConnectionWindow()
        window.connect(machine, user: "demo", access: nil)
        window.retry(user: { _ in "demo" }, access: access, reopening: reopening)
        while asked < 2, ContinuousClock.now < deadline { await Task.yield() }
        window.leave()
        while answered < 2, ContinuousClock.now < deadline { await Task.yield() }
        #expect(answered == 2)
        #expect(window.machine == nil && access.calls.isEmpty)
    }

    @Test func endingAChannelDoesNotReportALostConnection() {
        for wasOpen in [false, true] {
            let ending = ConnectionEnding.failed(.channelEnded, machine: "aurora", wasOpen: wasOpen)
            #expect(ending.title == "Não foi possível concluir a operação em aurora")
            #expect(ending.text == "A conexão continua ativa.")
            #expect(ending.retry != "Reconectar")
        }
    }

    @Test func cancellationsAndBlockedIdentityAreNotNetworkFailures() {
        for reason in [AccessError.cancelled, .trust(.cancelled)] {
            let ending = ConnectionEnding.failed(reason, machine: "aurora", approving: true)
            #expect(ending.title == "Conexão cancelada.")
            #expect(ending.text == nil)
        }
        let ending = ConnectionEnding.failed(.trust(.blocked), machine: "aurora")
        #expect(ending.title == "A identidade de aurora precisa ser conferida")
        #expect(ending.text == "Atualize a lista de máquinas antes de conectar.")
    }

    @MainActor @Test func idleMismatchDismissesDetailsBeforeBlockingTheVisit() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        tree["/demo/Notas.txt"] = .file([1])
        access.transport.script.files = tree
        let login = FilesLogin(machine: Machine(manual: "aurora"), access: access)
        let target = Target(machine: MachineID("aurora")!, loginUser: "demo", mark: nil)
        let model = FilesModel(target: target) { _, report in await login.open(report: report) }
        defer { model.close() }
        await model.perform(.start)
        let deadline = ContinuousClock.now + .seconds(4)
        while model.rows.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        let folder = try #require(model.state.folder)
        let row = try #require(model.rows.first)
        await model.perform(.open(row.entry, in: folder))
        guard case .details = login.window.presentedSheet(files: model) else {
            Issue.record("Missing details")
            return
        }
        let connection = try #require(access.transport.connections.first)
        connection.present(FakeKey.b, rekey: true)
        while model.state.phase != .ended(.identityMismatch), ContinuousClock.now < deadline { await Task.yield() }
        #expect(model.details == nil)
        guard case .mismatch = login.window.presentedSheet(files: model) else {
            Issue.record("Details hid the warning")
            return
        }
        #expect(!model.state.canReconnect)
        guard case .mismatch(let mismatch) = login.window.sheet else { Issue.record("Missing warning"); return }
        #expect(mismatch.wasOpen)
    }

    @MainActor @Test func cancellingApprovalWhileReconnectingKeepsTheFolder() async throws {
        let access = TestAccess()
        access.transport.script.files = FakeFiles(home: "/demo")
        let login = FilesLogin(machine: Machine(manual: "aurora"), access: access)
        let target = Target(machine: MachineID("aurora")!, loginUser: "demo", mark: nil)
        let model = FilesModel(target: target) { _, report in await login.open(report: report) }
        defer { model.close() }
        await model.perform(.start)
        let deadline = ContinuousClock.now + .seconds(5)
        while model.state.folder == nil, ContinuousClock.now < deadline { await Task.yield() }
        let folder = try #require(model.state.folder)
        access.transport.connections.first?.end(.dropped)
        while !model.state.canReconnect, ContinuousClock.now < deadline { await Task.yield() }
        access.transport.script.trusted = {
            $0.banner("# Tailscale SSH requires an additional check.\n# To authenticate, visit: https://login.tailscale.com/a/exemplo\n")
        }
        model.send(.reconnect)
        while model.state.phase != .waiting(.approval), ContinuousClock.now < deadline { await Task.yield() }
        try #require(model.state.phase == .waiting(.approval))
        await model.perform(.back)
        while login.window.filesCause == nil, ContinuousClock.now < deadline { await Task.yield() }
        #expect(model.state.folder == folder)
        #expect(login.window.phase == .ended(ConnectionEnding(title: "Conexão cancelada.")))
        #expect(access.calls.count == 2)
    }

    /// Reconnecting is a new login: it uses the options of now, and never a Machine that left the list.
    @MainActor @Test func reconnectingUsesTheMachineAsItIsNow() async throws {
        let access = TestAccess()
        access.transport.script.files = FakeFiles(home: "/demo")
        let machine = Machine(manual: "aurora")
        var user = "errado", answer = Reopening.open(machine)
        let login = FilesLogin(machine: machine, access: access, user: { _ in user }, reopening: { _ in answer })
        let target = Target(machine: MachineID("aurora")!, loginUser: "errado", mark: nil)
        let model = FilesModel(target: target) { _, report in await login.open(report: report) }
        defer { model.close() }
        let deadline = ContinuousClock.now + .seconds(8)
        func wait(_ phase: BrowserState.Phase) async throws {
            while model.state.phase != phase, ContinuousClock.now < deadline { await Task.yield() }
            try #require(model.state.phase == phase)
        }
        access.failure = .loginRefused
        await model.perform(.start)
        try await wait(.ended(.refused))
        access.failure = nil
        user = "certo"
        await model.perform(.reconnect)
        try await wait(.ready)
        #expect(access.calls.map(\.0.loginUser) == ["errado", "certo"])

        access.transport.connections.last?.end(.dropped)
        try await wait(.ended(.dropped))
        answer = .removed
        await model.perform(.reconnect)
        try await wait(.ended(.machineRemoved))
        #expect(access.calls.count == 2)
        #expect(!model.state.canReconnect)
        #expect(login.window.phase == .ended(.failed(.machineRemoved, machine: "aurora")))
    }
}
