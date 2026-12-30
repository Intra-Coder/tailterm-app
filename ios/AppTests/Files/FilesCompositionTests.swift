#if TAILTERMTEST && targetEnvironment(simulator)
import Access
import FileBrowser
import Foundation
import KeySettings
@testable import Machines
import Testing
@testable import Tailterm

private struct FileResolver: AddressResolver {
    func addresses(for name: String) async throws -> [IPAddress] { [IPAddress(literal: "100.64.0.1")!] }
}

/// The storage, trust and list of the app, composed as in the product. Only the network is a double.
@MainActor private final class FilesComposition {
    let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let service = "test.tailterm." + UUID().uuidString
    let composition: DeviceComposition
    let transport = FakeTransport()
    /// Until then the query fails, as in the product today.
    let answer = LockedFlag(false)
    let services: MachineServices
    var state: MachineListState?
    var device: DeviceStorage { composition.files.device }

    init() throws {
        composition = DeviceComposition(arguments: [], support: support, service: service)
        composition.availability.value = true
        try composition.files.device.prepare()
        let trust = Self.trust(composition.files.device)
        transport.script.files = FakeFiles(home: "/demo")
        let list = MachineList(stores: composition.files.machines(trust: trust), clock: Date.init, query: { [answer] _ in answer.value ? #"{"Self":{}}"# : nil })
        let access = SSHAccess(trust: trust, resolver: FileResolver(), dialer: transport,
                               networks: { [ObservedNetwork(vpn: true, routes: [IPRoute("100.64.0.0", prefix: 10)!])] })
        services = MachineServices(list: list, files: composition.files, trust: trust,
                                   keys: KeyPreferences(files: composition.files), sample: false, fictional: false,
                                   workspaceExample: false, dialer: transport, access: access)
    }

    static func trust(_ device: DeviceStorage) -> TrustStore {
        TrustStore(adapter: device, directory: device.root, manual: DeviceStorage.Names(storage: device),
                   cache: DeviceStorage.Cache(storage: device), unlocked: device.unlocked, hasDrafts: device.hasDrafts)
    }

    func clean() {
        try? device.vault.remove()
        try? FileManager.default.removeItem(at: support)
    }

    func choose(_ user: String, on name: String = "aurora") async throws {
        var draft = try await services.list.editOptions(for: MachineID(name)!)
        draft.loginUser = user
        try await services.list.save(draft)
        state = await services.list.state
    }
}

@MainActor private func wait(_ what: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(8)
    while !condition(), ContinuousClock.now < deadline { await Task.yield() }
    let met = condition()
    try #require(met, Comment(rawValue: what))
}

@Suite struct FilesCompositionTests {
    /// Files has no Machine, trust or registration of its own: it uses those of the app.
    @MainActor @Test func filesShareTheStorageOfTheApp() async throws {
        let app = try FilesComposition()
        defer { app.clean() }
        try await app.services.list.addManual("aurora")
        try await app.choose("errado")
        let epochs = try #require(await app.services.trust.currentEpochs())
        let machine = try #require(app.state?.machines.first)
        let presentation = FilePresentation(machine, services: app.services)
        let files = try #require(presentation)
        defer { files.model.close() }
        files.model.send(.start)
        try await wait("The first question") { files.login.window.sheet != nil }
        guard case .question(let question) = files.login.window.sheet else { Issue.record("Missing question"); return }
        #expect(await app.services.list.state.recent.isEmpty)
        files.login.window.trust(question)
        try await wait("The folder") { files.model.state.phase == .ready }

        #expect(await app.services.list.state.recent.map(\.id) == [machine.id])

        // Options saves through the same list, and the identity is already known.
        try await app.choose("certo")
        app.transport.connections.last?.end(.dropped)
        try await wait("The loss") { files.model.state.phase == .ended(.dropped) }
        files.model.send(.reconnect)
        try await wait("The new login") { files.model.state.phase == .ready }
        #expect(app.transport.connections.map(\.loginUsers) == [["errado"], ["certo"]])

        // The connection page finds the identity that Files saved, and so does the app after closing.
        let page = ConnectionWindow()
        page.connect(machine, user: "certo", access: app.services.access)
        try await wait("The connection") { page.session != nil }
        let live = try #require(page.session)
        defer { live.disconnect(); Sessions.shared.remove(live) }
        page.leave()
        #expect(files.model.state.phase == .ready)
        #expect(await app.services.trust.currentEpochs() == epochs)
        let reopened = FilesComposition.trust(app.device)
        guard case .present(let saved) = await reopened.state() else { Issue.record("Nothing was saved"); return }
        #expect(saved.pins.keys.map(\.name) == ["aurora"])
        #expect(await reopened.currentEpochs() == epochs)
    }

    @MainActor @Test func removalEndsBothLinksAndAMissingMarkCannotOpenEither() async throws {
        let app = try FilesComposition()
        defer { app.clean() }
        try await app.services.list.addManual("brisa")
        try await app.choose("demo", on: "brisa")
        let machine = try #require(app.state?.machines.first)
        let id = try #require(machine.id)
        let files = try #require(FilePresentation(machine, services: app.services))
        let page = ConnectionWindow()
        defer { files.model.close(); page.leave() }

        var unmarked = machine
        unmarked.mark = nil
        #expect(FilePresentation(unmarked, services: app.services) == nil)
        page.recentList = app.services.list
        page.connect(unmarked, user: "demo", access: app.services.access)
        try await wait("Unmarked connection refused") {
            if case .ended = page.phase { return true }
            return false
        }
        #expect(app.transport.connections.isEmpty)

        page.connect(machine, user: "demo", access: app.services.access)
        try await wait("The question") { page.sheet != nil }
        guard case .question(let question) = page.sheet else { Issue.record("Missing question"); return }
        #expect(await app.services.list.state.recent.isEmpty)
        page.trust(question)
        try await wait("The terminal") { page.session != nil }
        let live = try #require(page.session)
        defer { live.disconnect(); Sessions.shared.remove(live) }
        let deadline = ContinuousClock.now + .seconds(8)
        while await app.services.list.state.recent.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        #expect(await app.services.list.state.recent.map(\.id) == [machine.id])
        let other = ConnectionWindow()
        other.connect(unmarked, user: "demo", access: app.services.access)
        try await wait("Unmarked row cannot take an existing Session") {
            if case .ended = other.phase { return true }
            return false
        }
        #expect(other.session == nil)
        files.model.send(.start)
        try await wait("The folder and the terminal") { files.model.state.phase == .ready }
        #expect(!live.hasEnded)
        #expect(app.transport.connections.count == 2)

        #expect(Sessions.shared.open(on: id) == 1)
        try await app.services.list.remove(app.services.list.removal(of: id)) { _, _ in }
        try await wait("Both links ended") { live.hasEnded && files.model.state.phase == .ended(.machineRemoved) }
        #expect(Sessions.shared.open(on: id) == 0)
    }

    /// The added Machines cannot be read while the device is locked. That does not mean that they left the list.
    @MainActor @Test func anUnreadableListDoesNotRemoveTheMachine() async throws {
        let app = try FilesComposition()
        defer { app.clean() }
        try await app.services.list.addManual("aurora")
        try await app.choose("errado")
        let machine = try #require(app.state?.machines.first)
        let presentation = FilePresentation(machine, services: app.services)
        let files = try #require(presentation)
        defer { files.model.close() }
        files.model.send(.start)
        try await wait("The first question") { files.login.window.sheet != nil }
        guard case .question(let question) = files.login.window.sheet else { Issue.record("Missing question"); return }
        files.login.window.trust(question)
        try await wait("The folder") { files.model.state.phase == .ready }
        try await app.choose("certo")
        app.transport.connections.last?.end(.dropped)
        try await wait("The loss") { files.model.state.phase == .ended(.dropped) }
        files.model.send(.reconnect)
        try await wait("The new login") { files.model.state.phase == .ready }

        app.composition.availability.value = false
        app.state = await app.services.list.state
        try #require(app.state?.manualReadFailed == true && app.state?.machines.isEmpty == true)
        app.transport.connections.last?.end(.dropped)
        try await wait("The loss") { files.model.state.phase == .ended(.dropped) }
        await files.model.perform(.reconnect)
        try await wait("The refusal") { files.login.window.filesCause != nil && files.model.state.phase != .ended(.dropped) }
        #expect(files.login.window.filesCause == .trust(.unavailableNow))
        #expect(app.transport.connections.count == 2)
        #expect(files.model.state.canReconnect)

        // The list may answer later than the storage. The login user is still the last one known.
        app.composition.availability.value = true
        await app.services.trust.protectedDataDidChange()
        await files.model.perform(.reconnect)
        try await wait("The folder again") { files.model.state.phase == .ready }
        #expect(app.transport.connections.last?.loginUsers == ["certo"])

        // A list whose every source can be read, and does not have it: the Machine left.
        try DeviceStorage.Names(storage: app.device).save([])
        app.answer.value = true
        await app.services.list.refresh()
        app.transport.connections.last?.end(.dropped)
        try await wait("The loss") { files.model.state.phase == .ended(.dropped) }
        await files.model.perform(.reconnect)
        try await wait("The removal") { files.model.state.phase == .ended(.machineRemoved) }
        #expect(app.transport.connections.count == 3)
    }

    /// The notice takes the place of the list, and a folder opened from the list stays, also when
    /// the connection drops and the trust is reset. The next login asks about the identity again.
    @MainActor @Test func theProtectionNoticeAndAnOpenFolderLeaveEachOtherAlone() async throws {
        let app = try FilesComposition()
        defer { app.clean() }
        try await app.services.list.addManual("aurora")
        try await app.choose("certo")
        let machine = try #require(app.state?.machines.first)
        let presentation = FilePresentation(machine, services: app.services)
        let files = try #require(presentation)
        defer { files.model.close() }
        func trustTheQuestion() async throws {
            try await wait("The question") { files.login.window.sheet != nil }
            guard case .question(let question) = files.login.window.sheet else { Issue.record("Missing question"); return }
            files.login.window.trust(question)
            try await wait("The folder") { files.model.state.phase == .ready }
        }
        files.model.send(.start)
        try await trustTheQuestion()
        let folder = files.model.state.folder

        let events = DeviceEvents(available: { true }, composition: app.composition, trust: app.services.trust)
        func notice() async -> ProtectionNotice? {
            ProtectionNotice(events.preparation, events.problem, added: await app.services.list.state.manualCondition)
        }
        await events.start()
        events.attach(app.services.list)
        await events.changed()?.value
        #expect(await notice() == nil)
        try Data([0]).write(to: app.device.url("trust"))
        await events.retry()?.value
        let damage = await notice()
        #expect(damage?.resets == true)
        #expect(!AddedNotice.canAdd(.intact, below: damage))
        #expect(await app.services.list.state.added.map(\.name) == ["aurora"])
        #expect(files.model.state.phase == .ready && files.login.window.phase == .filesOpen)

        // With the notice there, nothing logs in. The folder and the way to try again stay.
        app.transport.connections.last?.end(.dropped)
        try await wait("The loss") { files.model.state.phase == .ended(.dropped) }
        files.model.send(.reconnect)
        try await wait("The refusal") { files.model.state.phase == .ended(.refused) }
        #expect(files.login.window.filesCause == .trust(.corrupt))
        #expect(files.model.state.folder == folder && files.model.state.canReconnect)
        #expect(app.transport.connections.count == 1)

        let reset = TrustReset()
        let resetting = Task { await reset.start(app.services.trust) { await events.changed()?.value } }
        try await wait("The confirmation") { reset.question.asking }
        reset.question.reply(true)
        await resetting.value
        #expect(reset.phase == .idle)
        #expect(await notice() == nil)
        #expect(files.model.state.phase == .ended(.refused) && files.model.state.folder == folder)
        files.model.send(.reconnect)
        try await trustTheQuestion()
        #expect(files.model.state.folder == folder)
        #expect(app.transport.connections.map(\.loginUsers) == [["certo"], ["certo"]])
    }
}
#endif
