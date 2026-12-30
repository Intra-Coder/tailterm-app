@testable import Access
import Foundation
@testable import Machines
import Synchronization
@testable import Tailterm
import XCTest

@MainActor
final class ListAskerTests: XCTestCase {
    private final class Memory<Value: Sendable>: MachineStore {
        private let value: Mutex<Value?>
        init(_ value: Value? = nil) { self.value = Mutex(value) }
        func load() -> Value? { value.withLock { $0 } }
        func save(_ value: Value) { self.value.withLock { $0 = value } }
    }

    private final class Storage: TrustStorage, RegistrationProtection {
        let record = Memory<Data>()
        func read() -> TrustContainer {
            let data = record.load()
            return TrustContainer(marker: data != nil, record: data.map { .verified($0) } ?? .missing,
                                  integrityKey: data != nil, matchesInstallation: true, contentIdentity: Data())
        }
        func discardOrphan() {}
        func replace(_ value: Data) { record.save(value) }
        func sealRegistrations(_ bytes: Data) -> Data { bytes }
        func openRegistrations(_ bytes: Data) -> Data? { bytes }
    }

    @MainActor
    private final class ConnectionClose {
        private var continuation: CheckedContinuation<Void, Never>?
        private var released = false
        var blocked: Bool { continuation != nil }

        func wait() async {
            guard !released else { return }
            await withCheckedContinuation { continuation = $0 }
        }

        func release() {
            released = true
            continuation?.resume()
            continuation = nil
        }
    }

    /// The query seam used by the list. Delivers the notice before handing it to the UI,
    /// then lets the test end the login independently of any sheet or simulated tap.
    @MainActor
    private final class SeedLogin {
        let trust: TrustStore
        let key = HostKeyBlob(openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f")!
        let approval = ApprovalURL("https://login.tailscale.com/a/1234abcd".utf8)!
        var calls: [SeedRequest] = []
        var retries: [Bool] = []
        var notices: [(any AccessUI, AttemptID)] = []
        var replies: [Bool] = []
        var question: Task<Bool, Never>?
        var approvalEnd: AsyncStream<Void>.Continuation?
        var connectionClose: ConnectionClose?
        var usesApproval = false
        var cancelBeforeRegistration = false
        var dropped = false

        init(_ trust: TrustStore) { self.trust = trust }

        func run(_ request: SeedRequest) async throws -> String? {
            calls.append(request)
            retries.append(request.retry)
            let ui = try XCTUnwrap(request.window as? any AccessUI)
            let machine = try XCTUnwrap(MachineID(request.name))
            let opening = try await trust.begin(for: machine, scene: ui.scene)
            let attempt = AttemptID()
            if usesApproval {
                let (events, end) = AsyncStream<Void>.makeStream()
                approvalEnd = end
                defer { approvalEnd = nil }
                guard request.requestApproval() else { throw SearchFailure.cancelled }
                notices.append((ui, attempt))
                ui.approval(approval, attempt: attempt)
                for await _ in events {}
                await connectionClose?.wait()
                throw SearchFailure.approvalDropped
            }
            do {
                let ticket = try await trust.verifySeed(
                    opening, key: key, retry: request.retry, request: request,
                    delivered: { request.waiting == .asking(request.name, ui.scene) }
                ) { prompt in
                    guard request.deliverQuestion() else { return false }
                    return await self.ask(prompt, ui: ui, attempt: attempt)
                }
                await trust.invalidate(ticket)
                return nil
            } catch {
                if dropped { throw SearchFailure.interrupted }
                throw error
            }
        }

        private func ask(_ prompt: SeedPrompt, ui: any AccessUI, attempt: AttemptID) async -> Bool {
            let task = Task { await ui.confirmSeed(prompt, attempt: attempt) }
            question = task
            if cancelBeforeRegistration { task.cancel() }
            let reply = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            question = nil
            replies.append(reply)
            return reply
        }

        func drop() {
            dropped = true
            question?.cancel()
        }
    }

    @MainActor
    private struct App {
        let storage = Storage()
        let time = Memory(Date())
        let trust: TrustStore
        let login: SeedLogin
        let asker: ListAsker
        let list: MachineList

        init() {
            trust = TrustStore(testing: storage, registrations: MachineRegistrations(store: Memory<Data>()),
                               manual: Memory<[String]>())
            let stores = MachineStores(trust: trust, recent: Memory<[MachineID]>(), options: Memory<[MachineID: MachineOptions]>(),
                                      seeds: Memory(["acorn.example.ts.net", "birch.example.ts.net"]))
            let asker = ListAsker(trust: trust)
            let login = SeedLogin(trust)
            let time = self.time
            self.asker = asker
            self.login = login
            list = MachineList(stores: stores, clock: { time.load()! }, window: { await asker.automaticWindow() },
                               query: asker.query { try await login.run($0) })
        }

        func window(active: Bool = true, showsList: Bool = true) -> ListAsker.Window {
            let window = asker.register()
            asker.update(window, active: active, showsList: showsList)
            return window
        }
    }

    private enum TimedOut: Error { case event }

    private func until(_ event: () async -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(5)
        while !(await event()) {
            guard ContinuousClock.now < limit else { throw TimedOut.event }
            await Task.yield()
        }
    }

    private func presented(in window: ListAsker.Window) async throws -> ListAsker.Presentation {
        try await until { window.presentation != nil }
        return try XCTUnwrap(window.presentation)
    }

    func testCleanLaunchAsksInTheMostRecentlyUsedActiveListWindow() async throws {
        let app = App()
        let first = app.window(), second = app.window(), inactive = app.window(active: false)
        let otherDestination = app.window(showsList: false)
        app.asker.used(first)
        app.asker.used(inactive)
        app.asker.used(otherDestination)
        let states = await app.list.states()
        defer { _ = states }
        let question = try await presented(in: first)
        XCTAssertEqual(app.login.calls.map(\.context.scene), [first.scene])
        XCTAssertEqual(app.login.calls.first?.context.origin, .automatic)
        XCTAssertNil(second.presentation)
        first.dismiss(question.id)
        try await until { app.login.replies == [false] }
    }

    func testUnlockedWindowsChooseTheListAndWaitForItOnThePhone() async throws {
        for pad in [true, false] {
            let app = App()
            let list = app.window(active: false)
            let terminal = app.window(active: false)
            let states = await app.list.states()
            defer { _ = states }
            app.asker.update(list, active: pad, showsList: Page.machines.showsList(in: .fixed))
            let visible = Page.connection.showsList(in: pad ? .overlay(open: false) : .stack)
            XCTAssertFalse(visible)
            app.asker.update(terminal, active: true, showsList: visible)
            app.asker.used(terminal)
            if !pad {
                let state = await app.list.state
                XCTAssertEqual(state.waiting, .deferred)
                XCTAssertTrue(app.login.calls.isEmpty)
                app.asker.update(terminal, active: true, showsList: Page.machines.showsList(in: .stack))
            }
            let owner = pad ? list : terminal
            let question = try await presented(in: owner)
            XCTAssertEqual(app.login.calls.map(\.context.scene), [owner.scene])
            XCTAssertNil((pad ? terminal : list).presentation)
            owner.dismiss(question.id)
        }
        XCTAssertTrue(Page.connection.showsList(in: .overlay(open: true)))
    }

    func testDeferredSearchStartsOnceOnActivationEvenAfterThirtySeconds() async throws {
        let app = App()
        let first = app.window(active: false), second = app.window(active: false)
        let states = await app.list.states()
        defer { _ = states }
        let deferred = await app.list.state
        XCTAssertEqual(deferred.waiting, .deferred)
        XCTAssertTrue(app.login.calls.isEmpty)
        app.time.save(app.time.load()!.addingTimeInterval(31))
        let after = await app.list.state
        XCTAssertEqual(after.waiting, .deferred)
        XCTAssertNil(after.stopped)
        app.asker.update(second, active: true, showsList: true)
        let sheet = try await presented(in: second)
        app.asker.update(first, active: true, showsList: true)
        XCTAssertEqual(app.login.calls.map(\.context.id), [deferred.search?.id])
        XCTAssertNil(first.presentation)
        second.dismiss(sheet.id)
        try await until { app.login.replies == [false] }
    }

    func testCancellingDeferredSearchDoesNotStartItWhenAWindowActivates() async throws {
        let app = App(), other = app.window(active: false)
        let states = await app.list.states()
        defer { _ = states }
        let deferred = await app.list.state
        await app.list.cancel(try XCTUnwrap(deferred.search?.id))
        app.asker.update(other, active: true, showsList: true)
        let finished = await app.list.state
        XCTAssertEqual(finished.stopped?.reason, .cancelled)
        XCTAssertTrue(app.login.calls.isEmpty)
        XCTAssertNil(other.presentation)
        let waiting = Task { await app.asker.automaticWindow() }
        waiting.cancel()
        let result = await waiting.value
        XCTAssertFalse(result is any AccessUI)
    }

    func testTouchOwnsSearchUntilCloseAndAnotherTouchStartsANewAttempt() async throws {
        let app = App(), first = app.window(), second = app.window()
        guard case .started(let original) = await app.asker.touch(in: first, list: app.list) else {
            return XCTFail("Expected a search in the first window")
        }
        let sheet = try await presented(in: first)
        let pulled = await app.asker.touch(in: second, list: app.list)
        XCTAssertEqual(pulled, .alreadySearching)
        XCTAssertEqual(app.login.calls.map(\.context.scene), [first.scene])
        XCTAssertEqual(app.login.calls.first?.context.origin, .touch)
        XCTAssertEqual(app.login.retries, [true])
        XCTAssertNil(second.presentation)
        await app.asker.close(first, list: app.list)
        first.answer(sheet.id, trust: true)
        try await until { app.login.replies == [false] }
        XCTAssertNil(first.presentation)
        XCTAssertNil(second.presentation)
        XCTAssertNil(app.storage.record.load())
        let stopped = await app.list.state.stopped
        XCTAssertEqual(stopped?.reason, .interrupted)
        XCTAssertEqual(stopped?.context.id, original)
        do {
            _ = try await app.trust.begin(for: XCTUnwrap(MachineID("acorn.example.ts.net")), scene: first.scene)
            XCTFail("The closed scene accepted a new opening")
        } catch { XCTAssertEqual(error as? TrustError, .stale) }
        guard case .started(let next) = await app.asker.touch(in: second, list: app.list) else {
            return XCTFail("Expected a new search in the second window")
        }
        XCTAssertNotEqual(next, original)
        let retry = try await presented(in: second)
        XCTAssertEqual(app.login.calls.last?.context.scene, second.scene)
        second.dismiss(retry.id)
        try await until { app.login.replies == [false, false] }
    }

    func testLockWithAnOpenQuestionAndAConnectionThatMayDrop() async throws {
        for drops in [false, true] {
            let app = App(), window = app.window()
            _ = await app.asker.touch(in: window, list: app.list)
            let prompt = try await presented(in: window)
            app.asker.update(window, active: false, showsList: true)
            if drops {
                app.login.drop()
                try await until { window.presentation == nil }
            }
            app.asker.update(window, active: true, showsList: true)
            if drops {
                window.answer(prompt.id, trust: true)
                XCTAssertNil(app.storage.record.load())
                XCTAssertNil(window.presentation)
            } else {
                XCTAssertEqual(window.presentation?.id, prompt.id)
                window.dismiss(prompt.id)
            }
        }
    }

    func testListWaitsForPreferencesSessionAndFilesInTheSameScene() async throws {
        for source in [PresentationSlots.Source.preferences, .session, .files] {
            let app = App(), window = app.window()
            let slots = PresentationSlots()
            slots.update(source, requested: true, in: window)
            _ = await app.asker.touch(in: window, list: app.list)
            try await until { app.login.question != nil }
            XCTAssertTrue(slots.owns(source, in: window))
            if source != .preferences { slots.appeared(source, in: window) }
            slots.update(source, requested: false, in: window)
            if source != .preferences {
                XCTAssertTrue(slots.owns(source, in: window))
                slots.dismissedConnection(in: window)
            }
            let question = try await presented(in: window)
            guard case .question = question.content else { return XCTFail("Missing Seed question") }
            let second = app.window()
            XCTAssertNil(second.presentation)
            await app.asker.close(window, list: app.list)
            window.answer(question.id, trust: true)
            XCTAssertNil(app.storage.record.load())
            XCTAssertNil(second.presentation)
        }
    }

    func testAQuestionWaitsForTheWindowAndForExistingSheets() async throws {
        let app = App(), window = app.window()
        // Four existing presentations compete for the same slot. A pending question
        // must never replace a destination's sheet or bypass another reservation.
        let occupied = (0..<4).map { _ in window.enqueuePresentation() }
        _ = await app.asker.touch(in: window, list: app.list)
        try await until { app.login.question != nil }
        let delivered = await app.list.state
        XCTAssertEqual(delivered.waiting, .asking("acorn.example.ts.net", window.scene))
        for id in occupied {
            XCTAssertEqual(window.presentation?.id, id)
            if id == occupied.last { app.asker.update(window, active: false, showsList: true) }
            window.dismiss(id)
        }
        XCTAssertNil(window.presentation)
        app.asker.update(window, active: true, showsList: true)
        let sheet = try await presented(in: window)
        app.asker.update(window, active: false, showsList: true)
        XCTAssertEqual(window.presentation?.id, sheet.id)
        app.asker.update(window, active: true, showsList: true)
        XCTAssertEqual(window.presentation?.id, sheet.id)
        window.dismiss(sheet.id)
        try await until { app.login.replies == [false] }
        XCTAssertNil(app.storage.record.load())
    }

    func testDropWithdrawsBothQueuedAndOpenQuestions() async throws {
        for queued in [true, false] {
            let app = App(), window = app.window()
            let blocker = queued ? window.enqueuePresentation() : nil
            _ = await app.asker.touch(in: window, list: app.list)
            try await until { app.login.question != nil }
            let shown = try await presented(in: window)
            app.login.drop()
            if !queued { window.answer(shown.id, trust: true) }
            try await until { app.login.replies == [false] }
            if let blocker {
                XCTAssertEqual(window.presentation?.id, blocker)
                window.dismiss(blocker)
            }
            XCTAssertNil(window.presentation)
            XCTAssertNil(app.storage.record.load())
            try await until { await app.list.state.stopped?.reason == .interrupted }
        }
    }

    func testCancellationBeforeRegistrationAndLateOrDuplicateAnswers() async throws {
        let app = App(), window = app.window()
        app.login.cancelBeforeRegistration = true
        _ = await app.asker.touch(in: window, list: app.list)
        try await until { await app.list.state.stopped != nil }
        XCTAssertEqual(app.login.replies, [false])
        XCTAssertNil(window.presentation)
        app.login.cancelBeforeRegistration = false
        _ = await app.asker.touch(in: window, list: app.list)
        let old = try await presented(in: window)
        window.dismiss(old.id)
        try await until { await app.list.state.stopped != nil }
        _ = await app.asker.touch(in: window, list: app.list)
        let sheet = try await presented(in: window)
        window.answer(old.id, trust: true)
        window.dismiss(old.id)
        XCTAssertEqual(window.presentation?.id, sheet.id)
        window.answer(sheet.id, trust: true)
        window.answer(sheet.id, trust: false)
        window.dismiss(sheet.id)
        try await until { app.login.replies == [false, false, true] && app.storage.record.load() != nil }
    }

    /// Saving takes the notice and its button away. VoiceOver is sent to the title of the list.
    @MainActor
    func testSavingTheSeedsSendsTheFocusToTheTitle() {
        let window = MachinesWindow()
        window.configureSeeds()
        window.seedsSaved()
        window.land()
        XCTAssertEqual(window.focus, MachinesWindow.title)
    }

    func testApprovalCanReopenAndClosingItsWindowEndsOnlyThatSearch() async throws {
        let app = App(), first = app.window(), second = app.window()
        app.login.usesApproval = true
        guard case .started(let id) = await app.asker.touch(in: first, list: app.list) else {
            return XCTFail("Expected a search in the first window")
        }
        let page = try await presented(in: first)
        guard case .approval = page.content else { return XCTFail("Expected Approval") }
        app.asker.update(first, active: false, showsList: true)
        XCTAssertEqual(first.presentation?.id, page.id)
        first.closeApproval(page.id, failed: true)
        XCTAssertEqual(first.failedApproval, app.login.approval.text)
        let waiting = await app.list.state.waiting
        XCTAssertEqual(waiting, .approval("acorn.example.ts.net", first.scene))
        let listWindow = MachinesWindow()
        let current = await app.list.state
        listWindow.state = current
        listWindow.failedToShow(current)
        XCTAssertTrue(listWindow.showFailed)
        var next = current
        next.waiting = .approval("birch.example.ts.net", first.scene)
        listWindow.state = next
        XCTAssertFalse(listWindow.showFailed)
        listWindow.failedToShow(current)
        XCTAssertFalse(listWindow.showFailed)
        first.reopenApproval()
        XCTAssertNil(first.presentation)
        app.asker.update(first, active: true, showsList: true)
        let reopened = try await presented(in: first)
        XCTAssertNotEqual(page.id, reopened.id)
        first.closeApproval(page.id, failed: true)
        XCTAssertNil(first.failedApproval)
        first.dismiss(page.id)
        XCTAssertEqual(first.presentation?.id, reopened.id)
        await app.asker.close(first, list: app.list)
        XCTAssertNil(first.presentation)
        XCTAssertNil(second.presentation)
        XCTAssertNil(app.storage.record.load())
        let stopped = await app.list.state.stopped
        XCTAssertEqual(stopped?.context.id, id)
        XCTAssertEqual(stopped?.waitingAtEnd, waiting)
        try await until { app.login.approvalEnd == nil }
        _ = await app.asker.touch(in: second, list: app.list)
        let fresh = try await presented(in: second)
        let (oldUI, oldAttempt) = try XCTUnwrap(app.login.notices.first)
        oldUI.approval(app.login.approval, attempt: oldAttempt)
        first.dismiss(reopened.id)
        XCTAssertEqual(second.presentation?.id, fresh.id)
        app.login.approvalEnd?.finish()
        try await until { second.presentation == nil }
    }

    func testEndedApprovalNeverOpensFromTheQueue() async throws {
        let app = App(), window = app.window()
        let edit = window.enqueuePresentation()
        app.login.usesApproval = true
        _ = await app.asker.touch(in: window, list: app.list)
        try await until { app.login.approvalEnd != nil }
        app.login.approvalEnd?.finish()
        try await until { await app.list.state.stopped?.reason == .approvalDropped }
        window.dismiss(edit)
        window.reopenApproval()
        XCTAssertNil(window.presentation)
        let (oldUI, oldAttempt) = try XCTUnwrap(app.login.notices.first)
        _ = await app.asker.touch(in: window, list: app.list)
        let page = try await presented(in: window)
        oldUI.approval(app.login.approval, attempt: oldAttempt)
        XCTAssertEqual(window.presentation?.id, page.id)
        app.login.approvalEnd?.finish()
        try await until { window.presentation == nil }
    }

    func testCancellingWithdrawsQueuedApprovalBeforeDisconnectCompletes() async throws {
        try await checkApprovalWithdrawal(queued: true)
    }

    func testCancellingWithdrawsOpenApprovalBeforeDisconnectCompletes() async throws {
        try await checkApprovalWithdrawal(queued: false)
    }

    func testRemovingSeedWithdrawsQueuedApprovalBeforeDisconnectCompletes() async throws {
        try await checkApprovalWithdrawal(queued: true, removingSeedAt: 0)
    }

    func testRemovingSeedWithdrawsOpenApprovalBeforeDisconnectCompletes() async throws {
        try await checkApprovalWithdrawal(queued: false, removingSeedAt: 0)
    }

    func testRemovingAnotherSeedWithdrawsQueuedApprovalBeforeDisconnectCompletes() async throws {
        try await checkApprovalWithdrawal(queued: true, removingSeedAt: 1)
    }

    private func checkApprovalWithdrawal(queued: Bool, removingSeedAt index: Int? = nil) async throws {
        let app = App(), window = app.window(), close = ConnectionClose()
        app.login.usesApproval = true
        app.login.connectionClose = close
        defer { close.release() }
        guard case .started(let id) = await app.asker.touch(in: window, list: app.list) else {
            return XCTFail("Expected a search that asks for Approval")
        }
        let page = try await presented(in: window)
        guard case .approval = page.content else { return XCTFail("Expected Approval") }
        let settings: UUID?
        if queued {
            window.dismiss(page.id)
            let edit = window.enqueuePresentation()
            window.reopenApproval()
            XCTAssertEqual(window.presentation?.id, edit)
            settings = edit
        } else {
            settings = nil
        }

        let stoppedName: String
        let reason: SearchFailure
        if let index {
            var draft = try await app.list.editSeeds()
            stoppedName = draft.names[index]
            reason = .seedsChanged
            draft.remove(at: index)
            try await app.list.save(draft)
        } else {
            stoppedName = "acorn.example.ts.net"
            reason = .cancelled
            await app.list.cancel(id)
        }
        let state = await app.list.state
        XCTAssertEqual(state.stopped?.reason, reason)
        XCTAssertEqual(state.stopped?.name, stoppedName)
        XCTAssertEqual(state.stopped?.context.id, id)
        XCTAssertEqual(state.stopped?.waitingAtEnd, .approval("acorn.example.ts.net", window.scene))
        XCTAssertNil(state.waiting)
        if let settings {
            XCTAssertEqual(window.presentation?.id, settings)
            window.dismiss(settings)
            XCTAssertNil(window.presentation, "Settings must never uncover an ended Approval")
        }
        try await until { close.blocked && window.presentation == nil }
        window.reopenApproval()
        XCTAssertNil(window.presentation)
        XCTAssertTrue(close.blocked)
        XCTAssertNotNil(app.login.approvalEnd)
        close.release()
        try await until { app.login.approvalEnd == nil }
    }

    func testTouchReportsChangedSeedsWithoutStartingAQuery() async throws {
        let app = App(), window = app.window()
        app.login.usesApproval = true
        _ = await app.asker.touch(in: window, list: app.list)
        _ = try await presented(in: window)
        app.login.approvalEnd?.finish()
        try await until { await app.list.state.stopped?.reason == .approvalDropped }

        var draft = try await app.list.editSeeds()
        draft.remove(at: 1)
        try await app.list.save(draft)
        let result = await app.asker.touch(in: window, list: app.list)
        guard case .stopped(let stop) = result else { return XCTFail("Expected Seeds changed, got \(result)") }
        XCTAssertEqual(stop.reason, .seedsChanged)
        XCTAssertEqual(stop.name, "birch.example.ts.net")
        XCTAssertEqual(stop.context.scene, window.scene)
        XCTAssertEqual(app.login.calls.map(\.name), ["acorn.example.ts.net"])
        XCTAssertNil(window.presentation)
    }
}
