#if TAILTERMTEST && targetEnvironment(simulator)
import Access
import FileBrowser
import Foundation
import KeySettings
@testable import Machines
import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import Tailterm

private final class FileWindowStore<Value: Sendable>: MachineStore {
    private let value = Mutex<Value?>(nil)
    func load() -> Value? { value.withLock { $0 } }
    func save(_ newValue: Value) { value.withLock { $0 = newValue } }
}

private struct FileWindowResolver: AddressResolver {
    func addresses(for name: String) async throws -> [IPAddress] { [IPAddress(literal: "100.64.0.1")!] }
}

/// Real Access, trust and list, with in-memory stores and a transport that can hold a login.
@MainActor private struct FileWorkspace {
    let services: MachineServices
    let transport = FakeTransport()
    let navigation = WorkspaceNavigation(.machines)

    init(answer: String? = nil) {
        let trust = TrustStore(testing: TestTrustStorage(), registrations: MachineRegistrations(store: FileWindowStore<Data>()),
                               manual: FileWindowStore<[String]>())
        let seeds = FileWindowStore<[String]>()
        if answer != nil { seeds.save(["semente"]) }
        let stores = MachineStores(trust: trust, recent: FileWindowStore<[MachineID]>(),
                                   options: FileWindowStore<[MachineID: MachineOptions]>(), seeds: seeds)
        let list = MachineList(stores: stores, clock: Date.init, query: { _ in answer })
        let access = SSHAccess(trust: trust, resolver: FileWindowResolver(), dialer: transport,
                               networks: { [ObservedNetwork(vpn: true, routes: [IPRoute("100.64.0.0", prefix: 10)!])] })
        let tree = FakeFiles(home: "/demo")
        tree["/demo/Documentos"] = .folder
        transport.script.files = tree
        let preferences = DeviceComposition(arguments: [], support: URL(fileURLWithPath: "/demo")).files
        services = MachineServices(list: list, files: preferences, trust: trust,
                                   keys: KeyPreferences(files: preferences), sample: false, fictional: true,
                                   workspaceExample: false, dialer: transport, access: access)
    }

    var liveLinks: Int { transport.connections.filter { $0.ended == nil }.count }

    func machine(_ name: String) async throws -> Machine {
        try await services.list.addManual(name)
        return try #require(await services.list.state.machines.first { $0.id == MachineID(name) })
    }

    func open(_ machine: Machine) async throws -> FilePresentation {
        let files = try #require(navigation.browse(machine, services: services))
        try await until("Identity question") { files.login.window.sheet != nil }
        guard case .question(let question) = files.login.window.sheet else {
            throw AccessError.cancelled
        }
        files.login.window.trust(question)
        try await until("Open folder") { files.model.state.phase == .ready }
        return files
    }

    func connect(_ machine: Machine) {
        navigation.connection.connect(machine, user: services.user(machine), access: services.access)
        navigation.select(.connection, keepingFiles: navigation.files?.isFor(machine) == true)
    }

    func until(_ event: String, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate(), ContinuousClock.now < deadline { await Task.yield() }
        try #require(predicate(), Comment(rawValue: event))
    }
}

@Suite struct FilesWindowsTests {
    @MainActor @Test func noAnswerUsesTheSearchCapabilityWithoutSampleFlags() {
        var services = FileWorkspace().services
        let window = MachinesWindow()
        window.services = services
        #expect(!window.canRefresh)
        #expect(window.noAnswer.offerAdd)
        #expect(window.noAnswer.title == "A busca de máquinas ainda não está disponível nesta versão")
        services.asker = ListAsker(trust: services.trust)
        window.services = services
        #expect(!services.sample)
        #expect(window.canRefresh)
        #expect(!window.noAnswer.offerAdd)
        #expect(window.noAnswer.title == "Nenhuma máquina de consulta respondeu.")
    }

    @MainActor @Test func aTurnThatCoversTheTerminalKeepsItsQuestion() async throws {
        let app = FileWorkspace()
        let machine = try await app.machine("birch")
        let session = app.navigation.connection
        let files = ConnectionWindow()
        defer { session.leave(); files.leave() }
        let asker = ListAsker(trust: app.services.trust)
        let window = asker.register()
        asker.update(window, active: true, showsList: true)
        let slots = PresentationSlots()
        app.connect(machine)
        try await app.until("Session identity") { session.sheet != nil }
        slots.update(.session, requested: true, in: window)
        let id = try #require(session.sheet?.id)
        for fallback in [session, files, session] {
            let presenter = slots.presenter(session: session, files: files, fallback: fallback, in: window)
            #expect(presenter.sheet?.id == id)
            #expect(!slots.owns(.files, in: window))
        }
        await asker.close(window, list: app.services.list)
    }

    /// Closing a scene must withdraw its question even when SwiftUI still holds the model.
    @MainActor @Test func closingFilesHandsTheQuestionToTheWaitingVisit() async throws {
        let trust = TrustStore(testing: TestTrustStorage(), registrations: MachineRegistrations(store: FileWindowStore<Data>()),
                               manual: FileWindowStore<[String]>())
        let transport = FakeTransport()
        transport.script.files = FakeFiles(home: "/demo")
        let access = SSHAccess(trust: trust, resolver: FileWindowResolver(), dialer: transport,
                               networks: { [ObservedNetwork(vpn: true, routes: [IPRoute("100.64.0.0", prefix: 10)!])] })
        var machine = Machine(manual: "aurora")
        machine.mark = try await trust.registrations.mark(of: machine.id!)
        let target = Target(machine: machine.id!, loginUser: "demo", mark: machine.mark)
        let row = machine
        func visit() -> (FilesLogin, FilesModel) {
            let login = FilesLogin(machine: row, access: access)
            let model = FilesModel(target: target) { _, report in await login.open(report: report) }
            return (login, model)
        }
        let (first, original) = visit()
        let (second, waiting) = visit()
        defer { original.close(); waiting.close() }
        let deadline = ContinuousClock.now + .seconds(5)
        original.send(.start)
        while first.window.sheet == nil, ContinuousClock.now < deadline { await Task.yield() }
        guard case .question = first.window.sheet else { Issue.record("Missing first question"); return }
        waiting.send(.start)
        while second.window.elsewhere == nil, ContinuousClock.now < deadline { await Task.yield() }
        try #require(second.window.elsewhere == first.window.scene)
        #expect(second.window.sheet == nil)
        #if canImport(UIKit)
        let scenes = ConnectionScenes()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        scenes.keep(scene, for: first.window, files: original)
        scenes.closed(ObjectIdentifier(scene))
        #else
        original.close()
        first.window.leave()
        #endif
        while second.window.sheet == nil, ContinuousClock.now < deadline { await Task.yield() }
        guard case .question(let question) = second.window.sheet else { Issue.record("Question not handed on"); return }
        #expect(second.window.elsewhere == nil)
        #expect(first.window.sheet == nil)
        second.window.trust(question)
        while waiting.state.folder == nil, ContinuousClock.now < deadline { await Task.yield() }
        #expect(waiting.state.phase == .ready)
        #expect(waiting.state.folder != nil)
    }

    @MainActor @Test(arguments: [false, true])
    func disconnectAndBackReleaseBothLinks(hidden: Bool) async throws {
        let app = FileWorkspace()
        defer { app.navigation.closeFiles(); app.navigation.connection.leave() }
        let machine = try await app.machine(hidden ? "willow.example.ts.net" : "birch.example.ts.net")
        let files = try await app.open(machine)
        let home = try #require(files.model.state.folder)
        let row = try #require(files.model.rows.first)
        await files.model.perform(.open(row.entry, in: home))
        try await app.until("Open subfolder") { files.model.state.folder != home }
        let folder = try #require(files.model.state.folder)
        app.connect(machine)
        try await app.until("Open Session") { app.navigation.connection.session != nil }
        let session = try #require(app.navigation.connection.session)
        defer { session.disconnect(); Sessions.shared.remove(session) }
        #expect(app.navigation.visibleFiles == nil)
        #expect(app.liveLinks == 2)

        app.navigation.select(.files(.max, fromSession: true))
        #expect(app.navigation.visibleFiles?.model === files.model)
        #expect(app.navigation.visibleFiles?.model.state.folder == folder)
        if hidden { app.navigation.select(.connection, keepingFiles: true) }
        app.navigation.disconnect(session)
        // Before anything else: going back to the list would close the folder too.
        #expect(app.navigation.files == nil)
        try await app.until("Session closed") { session.isClosed }
        app.navigation.connection.closed()
        app.navigation.connectionEnded()
        app.navigation.select(.machines)
        try await app.until("No live SSH links") { app.liveLinks == 0 }
        #expect(app.navigation.files == nil)
    }

    @MainActor @Test(arguments: [false, true])
    func backToMachinesReleasesTheVisit(hidden: Bool) async throws {
        let app = FileWorkspace()
        defer { app.navigation.closeFiles() }
        let machine = try await app.machine("birch")
        _ = try await app.open(machine)
        if hidden { app.navigation.select(.connection, keepingFiles: true) }
        #expect(app.liveLinks == 1)
        app.navigation.select(.machines)
        try await app.until("No live SSH links") { app.liveLinks == 0 }
        #expect(app.navigation.files == nil)
    }

    @MainActor @Test(arguments: [false, true])
    func backingOutWithdrawsTheIdentityQuestionWithoutSaving(hidden: Bool) async throws {
        let app = FileWorkspace()
        defer { app.navigation.closeFiles() }
        let machine = try await app.machine("cedar")
        let before = await app.services.trust.state()
        let files = try #require(app.navigation.browse(machine, services: app.services))
        if hidden { app.navigation.select(.connection, keepingFiles: true) }
        try await app.until("Identity question") { files.login.window.sheet != nil }
        guard case .question(let question) = files.login.window.sheet else { Issue.record("Missing question"); return }
        let link = try #require(app.transport.connections.first)
        app.navigation.select(.machines)
        // A tap delivered as the sheet leaves has no question to answer.
        files.login.window.trust(question)
        #expect(files.login.window.sheet == nil)
        try await app.until("Abandoned login") { app.liveLinks == 0 && link.blockedCalls == 0 }
        #expect(await app.services.trust.state() == before)
    }

    @MainActor @Test func backingOutCancelsApprovalWithoutChangingTrust() async throws {
        let app = FileWorkspace()
        defer { app.navigation.closeFiles() }
        let machine = try await app.machine("elm")
        let target = try #require(Target(machine, user: "demo"))
        let access = try #require(app.services.access)
        let trusted = try await access.connect(target, purpose: .files, ui: TestUI())
        await trusted.close()
        let before = await app.services.trust.state()
        app.transport.script.trusted = {
            $0.banner("# Tailscale SSH requires an additional check.\n# To authenticate, visit: https://login.tailscale.com/a/exemplo\n")
        }
        let files = try #require(app.navigation.browse(machine, services: app.services))
        app.navigation.select(.connection, keepingFiles: true)
        try await app.until("Approval page") { files.login.window.approval != nil }
        guard case .approval = files.login.window.sheet else { Issue.record("Missing Approval page"); return }
        app.navigation.select(.machines)
        #expect(files.login.window.sheet == nil && files.login.window.approval == nil)
        try await app.until("No live SSH links") { app.liveLinks == 0 }
        #expect(await app.services.trust.state() == before)
    }

    @MainActor @Test func closingTheSceneReleasesAnAuthenticatedHiddenVisit() async throws {
        let app = FileWorkspace()
        defer { app.navigation.closeFiles() }
        let machine = try await app.machine("cedar")
        let files = try await app.open(machine)
        app.navigation.select(.connection, keepingFiles: true)
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let scenes = ConnectionScenes()
        scenes.keep(scene, for: files.login.window, files: files.model)
        try #require(app.liveLinks == 1)
        scenes.closed(ObjectIdentifier(scene))
        try await app.until("No live SSH links") { app.liveLinks == 0 }
        #expect(files.login.window.sheet == nil)
    }

    @MainActor @Test func aKeyArrivingAfterBackCannotAskOrSave() async throws {
        let app = FileWorkspace()
        defer { app.navigation.closeFiles() }
        let machine = try await app.machine("birch")
        let before = await app.services.trust.state()
        // The transport can accept the TCP connection without having sent a host key.
        app.transport.script.login = { _ in }
        let files = try #require(app.navigation.browse(machine, services: app.services))
        app.navigation.select(.connection, keepingFiles: true)
        try await app.until("SSH handshake") { app.transport.connections.first?.loginUsers.isEmpty == false }
        let link = try #require(app.transport.connections.first)
        app.navigation.select(.machines)
        link.present(FakeKey.a)
        try await app.until("Abandoned handshake") { link.closeCalls > 0 && link.blockedCalls == 0 }
        #expect(files.login.window.sheet == nil)
        #expect(link.decisions.isEmpty)
        #expect(await app.services.trust.state() == before)
    }

    /// The visit has its own link, so the Session that does not come back takes nothing from it.
    @MainActor @Test func aFailedSessionReconnectKeepsHiddenFiles() async throws {
        let app = FileWorkspace()
        defer { app.navigation.closeFiles(); app.navigation.connection.leave() }
        let machine = try await app.machine("maple")
        let files = try await app.open(machine)
        let folder = try #require(files.model.state.folder)
        app.connect(machine)
        try await app.until("Open Session") { app.navigation.connection.session != nil }
        let live = try #require(app.navigation.connection.session)
        defer { live.disconnect(); Sessions.shared.remove(live) }
        try #require(app.transport.connections.last).end(.dropped)
        try await app.until("Session ended") { live.hasEnded }
        app.transport.script.trusted = { $0.end(.loginRefused) }
        app.navigation.connection.retry(user: app.services.user, access: app.services.access,
                                        trust: app.services.trust, reopening: app.services.reopening)
        try await app.until("Refused Session") {
            app.navigation.connection.phase == .ended(.failed(.loginRefused, machine: machine.name))
        }
        app.navigation.connectionEnded()
        #expect(app.liveLinks == 1)
        app.navigation.select(.files(.max, fromSession: true))
        #expect(app.navigation.visibleFiles?.model === files.model)
        #expect(files.model.state.folder == folder)
        #expect(files.model.state.phase == .ready)
    }

    @MainActor @Test(arguments: [false, true])
    func dismissingAMismatchKeepsTheHiddenFolder(ofFiles: Bool) async throws {
        let app = FileWorkspace()
        defer { app.navigation.closeFiles(); app.navigation.connection.leave() }
        let machine = try await app.machine(ofFiles ? "cedar" : "birch")
        let files = try await app.open(machine)
        let folder = try #require(files.model.state.folder)
        let fileLink = try #require(app.transport.connections.first)
        app.navigation.select(.connection, keepingFiles: true)
        app.transport.script.login = { $0.present(FakeKey.b) }
        let presenter = ofFiles ? files.login.window : app.navigation.connection
        if ofFiles {
            fileLink.end(.dropped)
            try await app.until("Files can reconnect") { files.model.state.canReconnect }
            await files.model.perform(.reconnect)
        } else {
            app.connect(machine)
        }
        try await app.until("Changed identity") { presenter.sheet != nil }
        guard case .mismatch(let mismatch) = presenter.sheet else { Issue.record("Missing warning"); return }

        _ = app.navigation.dismissMismatch(mismatch, in: presenter, terminalBesideFiles: false)

        #expect(presenter.sheet == nil)
        #expect(app.navigation.workspace.route == Page.connection.route)
        #expect(app.navigation.files?.model === files.model)
        #expect(files.model.state.folder == folder)
    }

    /// The window itself tells the navigation that the login ended.
    @MainActor @Test func theWindowHeedsASessionThatDidNotConnect() async throws {
        let app = FileWorkspace()
        let machine = try await app.machine("elm")
        app.transport.script.login = { $0.end(.loginRefused) }
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WorkspaceView(navigation: app.navigation, compact: false))
        window.isHidden = false
        defer { window.isHidden = true; app.navigation.connection.leave() }
        window.layoutIfNeeded()
        app.connect(machine)
        #expect(app.navigation.workspace.selection == Page.connection.machine)
        try await app.until("Nothing selected") { app.navigation.workspace.selection == nil }
    }

    @MainActor @Test func choosingAnotherMachineReleasesThePreviousVisit() async throws {
        let app = FileWorkspace()
        defer { app.navigation.closeFiles(); app.navigation.connection.leave() }
        let machine = try await app.machine("pine")
        _ = try await app.open(machine)
        let first = try #require(app.transport.connections.first)
        app.connect(try await app.machine("willow"))
        try await app.until("The first link closed") { first.closeCalls > 0 && first.ended != nil }
        #expect(app.navigation.files == nil)
    }

    @MainActor @Test(arguments: [false, true])
    func dismissingTheReconnectMismatchKeepsBothPanes(reconnectFiles: Bool) async throws {
        let app = FileWorkspace()
        defer { app.navigation.closeFiles(); app.navigation.connection.leave() }
        let machine = try await app.machine(reconnectFiles ? "pine.example.ts.net" : "elm.example.ts.net")
        let files = try await app.open(machine)
        let folder = try #require(files.model.state.folder)
        let fileLink = try #require(app.transport.connections.first)
        app.connect(machine)
        try await app.until("Open Session") { app.navigation.connection.session != nil }
        let live = try #require(app.navigation.connection.session)
        defer { live.disconnect(); Sessions.shared.remove(live) }
        let page = Page.files(.max, fromSession: true)
        app.navigation.select(page)
        let connection = app.navigation.connection
        let presenter = reconnectFiles ? files.login.window : connection
        app.transport.script.login = { $0.present(FakeKey.b) }
        if reconnectFiles {
            fileLink.end(.dropped)
            try await app.until("Files can reconnect") { files.model.state.canReconnect }
            await files.model.perform(.reconnect)
            try await app.until("Files blocked by the changed identity") { files.model.state.phase == .ended(.identityMismatch) }
        } else {
            let sessionLink = try #require(app.transport.connections.last)
            sessionLink.end(.dropped)
            try await app.until("Session ended") { live.hasEnded }
            connection.retry(user: app.services.user, access: app.services.access,
                             trust: app.services.trust, reopening: app.services.reopening)
        }
        try await app.until("Changed identity") { presenter.sheet != nil }
        guard case .mismatch(let mismatch) = presenter.sheet else { Issue.record("Missing warning"); return }

        _ = app.navigation.dismissMismatch(mismatch, in: presenter, terminalBesideFiles: true)

        #expect(presenter.sheet == nil)
        #expect(app.navigation.workspace.route == page.route)
        #expect(app.navigation.visibleFiles?.model.state.folder == folder)
        #expect(!files.model.state.canReconnect)
        #expect(app.liveLinks == 1)
    }

    @MainActor @Test func tappingTheAddressAfterAChoiceOrDropChecksItsOwnKey() async throws {
        let answer = #"{"Self":{},"Peer":{"a":{"OS":"linux","DNSName":"acorn.example.ts.net.","TailscaleIPs":["100.64.0.7"],"Online":true,"sshHostKeys":["x"]}}}"#
        let app = FileWorkspace(answer: answer)
        defer { app.navigation.closeFiles() }
        _ = try await app.machine("100.64.0.7")
        await app.services.list.refresh()
        let rows = await app.services.list.state.machines
        let address = try #require(rows.first { $0.id == MachineID("100.64.0.7") })
        let named = try #require(rows.first { $0.id == MachineID("acorn.example.ts.net") })
        let files = try await app.open(address)
        let same = try #require(app.navigation.browse(address, services: app.services))
        #expect(same.model === files.model)
        #expect(!files.isFor(named))
        #expect(app.transport.connections.last?.address == "100.64.0.7")
        app.transport.connections.last?.end(.dropped)
        try await app.until("Dropped") { files.model.state.phase == .ended(.dropped) }
        await files.model.perform(.reconnect)
        try await app.until("Choice") { files.model.state.phase == .ended(.chooseMachine) }
        #expect(app.transport.connections.count == 1)
        #expect(files.login.window.isInDoubt)
        let connect = try #require(app.navigation.notice(in: files.login.window, rows: rows, services: app.services)?.connect)
        let folder = files.model.state.folder
        app.transport.script.login = { $0.present(FakeKey.b) }
        connect()
        try await app.until("Refused on this visit") { files.login.window.sheet != nil && files.login.window.isInDoubt }
        guard case .mismatch(let mismatch) = files.login.window.sheet else { throw AccessError.cancelled }
        _ = app.navigation.dismissMismatch(mismatch, in: files.login.window, terminalBesideFiles: false)
        #expect(app.navigation.visibleFiles?.model === files.model)
        #expect(files.model.state.folder == folder)
        #expect(app.liveLinks == 0)
        app.transport.script.login = { $0.present(FakeKey.a) }
        let retry = try #require(app.navigation.notice(in: files.login.window, rows: rows, services: app.services)?.connect)
        retry()
        try await app.until("Same visit") { files.model.state.phase == .ready }
        #expect(files.model.state.folder == folder)
        app.transport.connections.last?.end(.dropped)
        try await app.until("Another drop") { files.model.state.phase == .ended(.dropped) }
        await files.model.perform(.reconnect)
        try await app.until("Choose again") { files.model.state.phase == .ended(.chooseMachine) }
        let before = app.transport.connections.count
        #expect(before == 3)
        let chosen = try #require(app.navigation.browse(address, services: app.services))
        #expect(chosen.model !== files.model)
        try await app.until("Address login") { chosen.model.state.phase == .ready }
        #expect(chosen.model.target.machine == address.id)
        #expect(app.transport.connections.count == before + 1)
        app.transport.connections.last?.end(.dropped)
        try await app.until("Dropped again") { chosen.model.state.phase == .ended(.dropped) }
        app.transport.script.login = { $0.present(FakeKey.b) }
        let changed = try #require(app.navigation.browse(address, services: app.services))
        #expect(changed.model !== chosen.model)
        try await app.until("Changed key refused") { changed.model.state.phase == .ended(.identityMismatch) }
        #expect(app.liveLinks == 0)
    }

    @MainActor @Test func addressButtonAsksAboutAnUnsavedKey() async throws {
        let answer = #"{"Self":{},"Peer":{"a":{"OS":"linux","DNSName":"birch.example.ts.net.","TailscaleIPs":["100.64.0.11"],"Online":true,"sshHostKeys":["x"]}}}"#
        let app = FileWorkspace(answer: answer)
        let row = try await app.machine("100.64.0.11")
        await app.services.list.refresh()
        let rows = await app.services.list.state.machines
        let window = app.navigation.connection
        defer { window.leave(); app.navigation.closeFiles() }
        window.connect(row, user: "demo", access: nil)
        window.retry(user: app.services.user, access: app.services.access, reopening: app.services.reopening)
        try await app.until("Choice") { window.isInDoubt }
        #expect(app.transport.connections.isEmpty)
        let connect = try #require(app.navigation.notice(in: window, rows: rows, services: app.services)?.connect)
        connect()
        try await app.until("First key") { window.sheet != nil }
        guard case .question(let question) = window.sheet else { throw AccessError.cancelled }
        #expect(question.machine == row.name)
        window.refuse(question)
        try await app.until("Declined") { window.isInDoubt }
        #expect(window.session == nil)
        #expect(app.liveLinks == 0)
    }

    /// This Access double does not observe trust. Only the visit can react to removal.
    @MainActor @Test func filesObserveRemovalEvenWhenTheTransportStaysUp() async throws {
        let app = FileWorkspace()
        let address = try await app.machine("100.64.0.8")
        let access = TestAccess()
        access.transport.script.files = FakeFiles(home: "/demo")
        let login = FilesLogin(machine: address, access: access, trust: app.services.trust)
        let remote = try await login.open { _ in }.get()
        let id = try #require(address.id)
        try await app.services.list.remove(app.services.list.removal(of: id)) { _, _ in }
        try await app.until("Removal observed") { login.window.filesCause == .machineRemoved }
        #expect(await remote.end() == .machineRemoved)
        await remote.close()
    }

    @MainActor @Test func onlyRemovingTheAddressClosesItsFiles() async throws {
        let app = FileWorkspace()
        defer { app.navigation.closeFiles() }
        let address = try await app.machine("100.64.0.1")
        let files = try await app.open(address)
        let full = try await app.machine("acorn.example.ts.net")
        let id = try #require(full.id)
        var discovered = Machine(reported: id.name, [address.name])
        discovered.mark = full.mark
        files.login.follow([discovered])
        try #require(!files.login.isFor(discovered))
        #expect(app.liveLinks == 1)
        let removal = try await app.services.list.removal(of: id)
        try await app.services.list.remove(removal) { _, _ in }
        #expect(files.model.state.phase == .ready)
        #expect(app.liveLinks == 1)
        let addressID = try #require(address.id)
        try await app.services.list.remove(app.services.list.removal(of: addressID)) { _, _ in }
        try await app.until("Files ended on removal") { files.model.state.phase == .ended(.machineRemoved) }
        #expect(app.liveLinks == 0)
    }

    @MainActor @Test func anUnmarkedRowRefusesBeforeDiallingAndAsksForARefresh() async throws {
        let app = FileWorkspace()
        defer { app.navigation.connection.leave() }
        var machine = try await app.machine("aurora")
        machine.mark = nil
        let before = await app.services.trust.state()
        app.connect(machine)
        try await app.until("Connection refused") {
            if case .ended = app.navigation.connection.phase { return true }
            return false
        }
        guard case .ended(let ending) = app.navigation.connection.phase else { Issue.record("Missing refusal"); return }
        #expect(ending.title == "A identidade de aurora precisa ser conferida")
        #expect(ending.text == "Atualize a lista de máquinas antes de conectar.")
        #expect(app.transport.connections.isEmpty)
        #expect(await app.services.trust.state() == before)
    }
}
#endif
