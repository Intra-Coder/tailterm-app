#if TAILTERMTEST && targetEnvironment(simulator)
import Access
import FileBrowser
import FileListing
import Foundation
import KeySettings
@testable import Machines
import Synchronization
import Testing
@testable import Tailterm

/// Everything that decides whether a Machine is still the same, each with its own failure.
private struct World: Sendable {
    enum Source: CaseIterable { case readable, locked, damaged }
    var manual = Source.readable, registrations = Source.readable, trust = Source.readable, query = Source.readable
    var added: [String] = []
    /// Full names in the answer, all of them Linux.
    var reported: [String] = []
    var answers = true
    var address: String?
    var options: [MachineID: MachineOptions] = [:]

    var readable: Bool { [manual, registrations, trust, query].allSatisfy { $0 == .readable } }

    func read<Value>(_ source: Source, _ value: Value) throws -> Value {
        switch source {
        case .readable: return value
        case .locked: throw TrustError.unavailableNow
        case .damaged: throw TrustError.corrupt
        }
    }
}

/// The real list and trust over sources that can fail one by one. No login gets past the double.
@MainActor private final class Reopened {
    private final class Sources: TrustStorage, Sendable {
        let world = Mutex(World())
        func read() throws -> TrustContainer {
            let trust = world.withLock { $0.trust }
            if trust == .locked { throw StorageFailure.load }
            let damaged = trust == .damaged
            return TrustContainer(marker: damaged, record: damaged ? .damaged : .missing, integrityKey: damaged,
                                  matchesInstallation: true, contentIdentity: Data())
        }
        func discardOrphan() {}
        func replace(_ value: Data) throws { throw StorageFailure.save }
    }
    private struct Store<Value: Sendable>: MachineStore {
        let value: @Sendable () throws -> Value?
        func load() throws -> Value? { try value() }
        func save(_ value: Value) throws { throw StorageFailure.save }
    }

    private let sources = Sources()
    let previousRegistrations = MachineRegistrations(store: Store { Data("{}".utf8) })
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let access = TestAccess()
    let services: MachineServices
    var world: World {
        get { sources.world.withLock { $0 } }
        set { sources.world.withLock { $0 = newValue } }
    }

    init() {
        let sources = sources
        @Sendable func now() -> World { sources.world.withLock { $0 } }
        let ledger = Store<Data> {
            let world = now()
            if world.registrations == .locked { throw StorageFailure.load }
            return world.registrations == .damaged ? Data([0]) : Data("{}".utf8)
        }
        let trust = TrustStore(testing: sources, registrations: MachineRegistrations(store: ledger),
                               manual: Store { let world = now(); return try world.read(world.manual, world.added) })
        let stores = MachineStores(trust: trust, recent: Store { nil }, options: Store { now().options }, seeds: Store { ["semente"] })
        let list = MachineList(stores: stores, clock: Date.init, query: { _ in
            let world = now()
            let addresses = world.address.map { #""TailscaleIPs":["\#($0)"],"# } ?? ""
            let peers = world.reported.enumerated().map { index, name in
                #""p\#(index)":{\#(addresses)"OS":"linux","DNSName":"\#(name).","Online":true,"sshHostKeys":["x"]}"#
            }
            return try world.read(world.query, world.answers ? #"{"Self":{},"Peer":{\#(peers.joined(separator: ","))}}"# : nil)
        })
        let files = DeviceComposition(arguments: [], support: folder, service: "test.tailterm.unused").files
        services = MachineServices(list: list, files: files, trust: trust, keys: KeyPreferences(files: files), sample: false,
                                   fictional: false, workspaceExample: false, dialer: access.transport, access: access)
        access.failure = .vpnOff
    }
}

/// The gallery uses the same list, login and navigation as the reopening scenarios.
@MainActor func addressGallery() async -> MachineServices {
    let app = Reopened()
    app.world = World(added: ["100.64.0.1"], reported: ["acorn.example.ts.net"], address: "100.64.0.1")
    app.access.failure = nil
    app.access.transport.script.files = FakeFiles(home: "/demo")
    await app.services.list.refresh()
    return app.services
}

/// What the window does: who it dials and what it says.
private struct Outcome: Equatable, CustomStringConvertible {
    var login: String?
    let cause: AccessError
    static func open(_ name: String, _ user: String) -> Self { Self(login: user + "@" + name, cause: .vpnOff) }
    static let choose = Self(cause: .chooseMachine), removed = Self(cause: .machineRemoved)
    var description: String { login ?? "\(cause)" }
}

@MainActor private protocol Caller: AnyObject {
    init(_ machine: Machine, _ app: Reopened) async throws
    var window: ConnectionWindow { get }
    func again() async throws -> AccessError
}

@MainActor private final class FilesCaller: Caller {
    let files: FilePresentation
    var window: ConnectionWindow { files.login.window }
    init(_ machine: Machine, _ app: Reopened) async throws {
        var machine = machine
        if machine.mark == nil {
            machine.mark = try app.previousRegistrations.mark(of: #require(machine.id))
        }
        let files = FilePresentation(machine, services: app.services)
        self.files = try #require(files)
        if machine.id?.isAddress == true {
            let first = try await again()
            #expect(first == .vpnOff)
        }
    }
    func again() async throws -> AccessError {
        guard case .failure(let end) = await files.login.open(report: { _ in }) else { throw StorageFailure.load }
        let cause = try #require(files.login.window.filesCause)
        #expect(end == cause.visitEnd)
        return cause
    }
}

@MainActor private final class ConnectionCaller: Caller {
    let window = ConnectionWindow()
    let app: Reopened
    init(_ machine: Machine, _ app: Reopened) async throws {
        self.app = app
        window.connect(machine, user: app.services.user(machine), access: app.access)
        _ = try await ended()
    }
    func again() async throws -> AccessError {
        window.retry(user: app.services.user, access: app.access, reopening: app.services.reopening)
        return try await ended()
    }
    private func ended() async throws -> AccessError {
        let deadline = ContinuousClock.now + .seconds(8)
        while true {
            if case .ended(let ending) = window.phase, let machine = window.machine {
                return try #require([.vpnOff, .chooseMachine, .machineRemoved].first {
                    if $0 == .machineRemoved { return ending == .missing(machine) }
                    return ending == .failed($0, machine: $0 == .chooseMachine ? machine.magicDNSName ?? machine.name : machine.name)
                })
            }
            guard ContinuousClock.now < deadline else { throw StorageFailure.load }
            await Task.yield()
        }
    }
}

@MainActor private func ask(_ caller: any Caller, _ app: Reopened) async throws -> Outcome {
    await app.services.list.refresh()
    let before = app.access.calls.count
    let cause = try await caller.again()
    let calls = app.access.calls.dropFirst(before)
    #expect(calls.count <= 1)
    if cause == .chooseMachine {
        #expect(calls.isEmpty)
        #expect(caller.window.isInDoubt)
    }
    return Outcome(login: calls.first.map { $0.0.loginUser + "@" + $0.0.machine.name }, cause: cause)
}

/// What every row of these lists logs in with.
private let linuxUser = Machine(manual: "aurora").defaultLoginUser

@MainActor private func waitForTab(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(8)
    while !condition(), ContinuousClock.now < deadline { await Task.yield() }
    try #require(condition())
}

/// A Mac, so that its default login user differs from the one of every row that is not it.
private func opened(_ dns: String) throws -> Machine {
    let row = #"{"dns":"\#(dns)","addresses":["100.64.0.1"],"system":"macOS","online":true,"user":"demo"}"#
    return try #require(try MachineArchive.decode(Data(#"{"rows":[\#(row)],"nameless":0}"#.utf8)).machines.first)
}

private enum Row: CaseIterable { case same, withoutFullName, renamed, otherTailnet, absent }

// These pages can be open together in Sessions.shared during parallel runs.
private let retryAddress = "100.64.0.1"
private let terminalAddress = "100.64.0.21"

@Suite struct ReopeningTests {
    @MainActor @Test(arguments: [true, false]) func anAddressNeedsAChoiceBeforeDialling(_ inFiles: Bool) async throws {
        let address = retryAddress, first = "aurora.exemplo.ts.net", second = "brisa.exemplo.ts.net"
        for names in [[first], [first, second], [second, first]] {
            let app = Reopened()
            app.world = World(added: [address])
            await app.services.list.refresh()
            let machine = try #require(await app.services.list.state.machines.first)
            let caller: any Caller = inFiles ? try await FilesCaller(machine, app) : try await ConnectionCaller(machine, app)
            // The page stays open while another window changes the list.
            for manual in World.Source.allCases {
                for added in [[address], []] {
                    app.world = World(manual: manual, added: added, reported: names, address: address)
                    #expect(try await ask(caller, app) == .choose)
                }
            }
        }
    }

    @MainActor @Test func aDroppedTerminalCannotReconnectToTheNewName() async throws {
        let app = Reopened(), address = terminalAddress
        app.world = World(added: [address])
        await app.services.list.refresh()
        let row = try #require(await app.services.list.state.machines.first)
        let terminal = ScriptedTerminal(), live = LiveSession(row, terminal)
        let navigation = WorkspaceNavigation(.connection)
        let window = navigation.connection
        Sessions.shared.add(live)
        defer { window.leave(); Sessions.shared.remove(live); live.disconnect() }
        try #require(window.goBack(to: live))
        let parallel = ConnectionWindow()
        defer { parallel.leave() }
        var independent = Machine(manual: retryAddress)
        independent.mark = row.mark
        parallel.connect(independent, user: "demo", access: nil)
        #expect(parallel.session == nil)
        #expect(live.holder == window.id)
        app.world = World(reported: ["aurora.exemplo.ts.net"], address: address)
        await app.services.list.refresh()
        live.follow(await app.services.list.state.machines)
        terminal.end(.dropped)
        let deadline = ContinuousClock.now + .seconds(8)
        while !live.hasEnded && ContinuousClock.now < deadline { await Task.yield() }
        try #require(live.hasEnded)
        window.retry(user: app.services.user, access: app.access, reopening: app.services.reopening)
        while !window.isInDoubt && app.access.calls.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        #expect(window.isInDoubt)
        #expect(window.session === live)
        #expect(app.access.calls.isEmpty)

        let absent = try #require(navigation.notice(in: window, rows: await app.services.list.state.machines, services: app.services))
        #expect(absent.connect == nil)
        #expect(absent.ending.title == "Escolha a máquina na lista")
        #expect(AddressNotice(row, rows: [row], connect: {})?.display(address) == "100.\u{200B}64.\u{200B}0.\u{200B}21")
        #expect(absent.ending.text == "O endereço \(address) não aparece mais na lista. Para conectar, escolha pelo nome.")
        #expect(AddressNotice(row, rows: [], connect: {})?.ending == .missing(row))
        app.world.added = [address]
        await app.services.list.refresh()
        let picked = try #require(await app.services.list.state.machines.first { $0.id == row.id })
        let button = try #require(navigation.notice(in: window, rows: [picked], services: app.services)?.connect)
        button()
        while app.access.calls.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        let id = try #require(picked.id)
        let mark = try #require(picked.mark)
        #expect(app.access.calls.map(\.0) == [Target(machine: id, loginUser: app.services.user(picked), mark: mark)])
        #expect((window.session ?? window.previousOutput) === live)
        #expect(Sessions.shared.has(live))
    }

    @MainActor @Test(arguments: [true, false])
    func theAddressAlwaysReturnsToTheOutput(_ cancelled: Bool) async throws {
        let app = Reopened(), address = cancelled ? "100.64.0.9" : "100.64.0.10"
        app.world = World(added: [address])
        await app.services.list.refresh()
        let row = try #require(await app.services.list.state.machines.first)
        let terminal = ScriptedTerminal(), live = LiveSession(row, terminal)
        let navigation = WorkspaceNavigation(.connection)
        let window = navigation.connection
        Sessions.shared.add(live)
        defer { window.leave(); Sessions.shared.remove(live); live.disconnect() }

        func announced() -> String {
            let action = SessionRow(row).action(connects: true, demo: false)
            return MachineText(row, among: nil).rowLabel(action: action, status: "adicionada manualmente", user: nil)
        }
        func output() -> String {
            guard let input = window.session?.input else { return "" }
            return (0..<input.rows).compactMap { input.visibleLine($0)?.text }.joined()
        }
        func wait(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition() && ContinuousClock.now < deadline { await Task.yield() }
            try #require(condition())
        }
        func tap() { window.connect(row, user: "demo", access: app.access) }
        func reconnect() {
            window.retry(user: app.services.user, access: app.access, reopening: app.services.reopening)
        }

        #expect(announced().hasPrefix("Voltar a " + address))
        tap()
        terminal.say("demo")
        try await wait { output().contains("demo") }
        terminal.end(.dropped)
        try await wait { live.hasEnded }
        window.leave()
        #expect(announced().hasPrefix("Voltar a " + address))
        tap()
        try #require(window.session === live)
        #expect(output().contains("demo"))
        #expect(app.access.calls.isEmpty)

        app.world = World(added: [address], reported: ["aurora.exemplo.ts.net"], address: address)
        await app.services.list.refresh()
        reconnect()
        try await wait { window.isInDoubt }
        let rows = await app.services.list.state.machines
        let stale = try #require(navigation.notice(in: window, rows: rows, services: app.services)?.connect)
        if cancelled { navigation.seeMachines(from: window, sidebar: .stack) }
        else { navigation.select(.machines) }
        #expect(announced().hasPrefix("Voltar a " + address))
        tap()
        stale()
        #expect(window.session === live)
        #expect(output().contains("demo"))
        reconnect()
        try await wait { window.isInDoubt }
        #expect(app.access.calls.isEmpty)
        app.access.failure = cancelled ? .cancelled : .loginRefused
        for count in 1...3 {
            let action = try #require(navigation.notice(in: window, rows: rows, services: app.services))
            #expect(action.title == "Conectar a " + address)
            let connect = try #require(action.connect)
            connect()
            try await wait { app.access.calls.count == count && window.isInDoubt }
            #expect(window.session === live)
            #expect(output().contains("demo"))
            #expect(announced().hasPrefix("Voltar a " + address))
        }
        window.leave()
        tap()
        #expect(window.session === live)
        #expect(output().contains("demo"))
        #expect(app.access.calls.count == 3)

        app.world = World(added: [address])
        await app.services.list.refresh()
        reconnect()
        try await wait { app.access.calls.count == 4 }
        #expect(app.access.calls.last?.0.machine == row.id)
    }

    @MainActor @Test(arguments: [true, false])
    func failurePageChecksTheCurrentAddressBeforeEveryLogin(_ cancelled: Bool) async throws {
        let app = Reopened(), address = cancelled ? "100.64.0.2" : "100.64.0.3"
        app.world = World(added: [address], reported: ["aurora.exemplo.ts.net"], address: address)
        await app.services.list.refresh()
        let rows = await app.services.list.state.machines
        let row = try #require(rows.first { $0.id == MachineID(address) })
        let named = try #require(rows.first { $0.magicDNSName != nil })
        var old = row
        old.mark = IdentityMark(epoch: nil, all: 0, own: 1)
        let navigation = WorkspaceNavigation(.connection)
        let window = navigation.connection
        defer {
            if let live = window.session { Sessions.shared.remove(live); live.disconnect() }
            window.leave()
        }
        func wait(_ done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !done() && ContinuousClock.now < deadline { await Task.yield() }
            try #require(done())
        }
        func button() throws -> () -> Void {
            try #require(navigation.notice(in: window, rows: [old, named], services: app.services)?.connect)
        }
        window.connect(old, user: "demo", access: app.access)
        try await wait { window.phase != .connecting }
        guard case .ended(let failure) = window.phase else { throw StorageFailure.load }
        #expect(failure.retry == "Tentar de novo")
        window.retry(user: app.services.user, access: app.access, reopening: app.services.reopening)
        try await wait { window.isInDoubt }
        let stale = try button()
        app.world.added = []
        await app.services.list.refresh()
        stale()
        try await wait { if case .ended(let end) = window.phase { return end.title == "Escolha a máquina na lista" }; return false }
        #expect(app.access.calls.count == 1)
        #expect(navigation.notice(in: window, rows: [named], services: app.services)?.connect == nil)
        app.world.added = [address]
        await app.services.list.refresh()
        let target = try #require(Target(row, user: app.services.user(row)))
        app.access.failure = cancelled ? .cancelled : .loginRefused
        for count in 2...4 {
            try button()()
            try await wait { app.access.calls.count == count && window.isInDoubt }
            #expect(app.access.calls.last?.0 == target)
            #expect(window.session == nil)
        }
        let other = WorkspaceNavigation(.connection)
        defer { other.connection.leave() }
        other.connection.connect(old, user: "demo", access: nil)
        other.connection.retry(user: app.services.user, access: app.access, reopening: app.services.reopening)
        try await wait { other.connection.isInDoubt }
        let parallel = try #require(other.notice(in: other.connection, rows: rows, services: app.services)?.connect)
        app.access.failure = nil
        try button()()
        parallel()
        try await wait { window.session != nil && other.connection.session != nil }
        #expect(window.session === other.connection.session)
        let next = try #require(window.session)
        #expect(next.machine.mark == row.mark)
        #expect(!next.hasEnded)
        #expect(!next.isOf(named))
        #expect(Sessions.shared.open(on: try #require(row.id)) == 1)
    }

    @MainActor @Test(arguments: [true, false], [true, false])
    func cancellingOrFailingAnAddressLoginRestoresTheTabNotice(_ cancelled: Bool, _ hasOutput: Bool) async throws {
        let app = Reopened(), address = "100.64.0.2"
        app.world = World(added: [address])
        await app.services.list.refresh()
        let row = try #require(await app.services.list.state.machines.first)
        let tabs = SessionTabs(source: .services { app.services })
        let navigation = WorkspaceNavigation(.machines, tabs: tabs)
        if hasOutput { app.access.failure = nil }
        navigation.openOrResume(row)
        let tab = try #require(navigation.tab)
        defer { tabs.close(tab) }
        let window = tab.presentation
        if hasOutput {
            try await waitForTab { tab.status == .connected }
            app.access.transport.connections.first?.end(.dropped)
        }
        try await waitForTab { tab.status == .ended }
        let previous = tab.live
        #expect((previous != nil) == hasOutput)

        app.world = World(added: [address], reported: ["acorn.example.ts.net"], address: address)
        await app.services.list.refresh()
        tabs.reconnect(tab)
        try await waitForTab { window.isInDoubt }
        let rows = await app.services.list.state.machines
        let first = try #require(navigation.notice(in: window, rows: rows, services: app.services))
        let connect = try #require(first.connect)
        let before = app.access.calls.count
        if cancelled {
            app.access.failure = nil
            app.access.transport.script.trusted = { _ in }
        } else {
            app.access.failure = .loginRefused
        }
        connect()
        if cancelled {
            try await waitForTab { app.access.calls.count == before + 1 && tab.status == .connecting }
            #expect(window.connectingAddress)
            window.cancelAddressLogin()
        } else {
            try await waitForTab { app.access.calls.count == before + 1 && tab.status == .ended }
        }

        #expect(navigation.tab === tab)
        #expect(tab.status == .ended)
        #expect(tab.live === previous)
        let restored = try #require(navigation.notice(in: window, rows: rows, services: app.services))
        #expect(restored.ending == first.ending)
        #expect(restored.title == "Conectar a " + address)
        app.access.failure = .loginRefused
        let connectAgain = try #require(restored.connect)
        connectAgain()
        try await waitForTab { app.access.calls.count == before + 2 && window.isInDoubt }
        #expect(navigation.tab === tab)
    }

    @MainActor @Test func confirmingTheNewIdentityKeepsTheTabOnTheCurrentRow() async throws {
        let app = Reopened(), address = "100.64.0.3"
        app.world = World(added: [address], reported: ["acorn.example.ts.net"], address: address)
        await app.services.list.refresh()
        let list = await app.services.list.state
        let row = try #require(list.machines.first { $0.id == MachineID(address) })
        var old = row
        old.mark = IdentityMark(epoch: nil, all: 0, own: 1)
        try #require(old.mark != row.mark)
        let tabs = SessionTabs(source: .services { app.services })
        let navigation = WorkspaceNavigation(.machines, tabs: tabs)
        app.access.failure = nil
        navigation.openOrResume(old)
        defer { for tab in tabs.tabs { tabs.close(tab) } }
        let tab = try #require(navigation.tab)
        try await waitForTab { tab.status == .connected }
        let live = try #require(tab.live)
        app.access.transport.connections.first?.end(.dropped)
        try await waitForTab { tab.status == .ended }

        tabs.reconnect(tab)
        try await waitForTab { tab.presentation.isInDoubt }
        let notice = try #require(navigation.notice(in: tab.presentation, rows: list.machines, services: app.services))
        let connect = try #require(notice.connect)
        connect()
        try await waitForTab { tab.status == .connected }
        #expect(tab.live === live)
        #expect(tabs.tabs(for: row).first === tab)
        #expect(tabs.tabs(for: old).isEmpty)
        let oldTarget = try #require(Target(old, user: app.services.user(old)))
        let currentTarget = try #require(Target(row, user: app.services.user(row)))
        #expect(app.access.calls.map(\.0) == [oldTarget, currentTarget])

        navigation.select(.machines)
        navigation.openOrResume(row)
        #expect(navigation.tab === tab)
        #expect(tabs.tabs.count == 1)
        #expect(app.access.calls.count == 2)
    }

    @MainActor @Test func aTabOutsideTheListHasNoOptions() async throws {
        let app = Reopened()
        app.world = World(reported: ["acorn.example.ts.net"])
        await app.services.list.refresh()
        let listed = await app.services.list.state
        let row = try #require(listed.machines.first)
        let tabs = SessionTabs(source: .services { app.services })
        let navigation = WorkspaceNavigation(.machines, tabs: tabs)
        navigation.openOrResume(row)
        let tab = try #require(navigation.tab)
        defer { tabs.close(tab) }
        try await waitForTab { tab.status == .ended }
        #expect(tabs.hasOptions(for: tab, in: listed))

        app.world = World()
        await app.services.list.refresh()
        let unlisted = await app.services.list.state
        #expect(navigation.tab === tab)
        #expect(!tabs.hasOptions(for: tab, in: unlisted))
    }

    @MainActor @Test func closingTheTabBesideFilesLeavesOnlyTheVisit() async throws {
        let app = Reopened(), address = "100.64.0.0"
        app.world = World(added: [address], reported: ["aurora.exemplo.ts.net"], address: address)
        await app.services.list.refresh()
        let rows = await app.services.list.state.machines
        let row = try #require(rows.first { $0.id == MachineID(address) })
        let terminal = ScriptedTerminal(), live = LiveSession(row, terminal)
        let navigation = WorkspaceNavigation(.connection)
        let window = navigation.connection
        Sessions.shared.add(live)
        defer {
            navigation.closeFiles()
            window.leave()
            Sessions.shared.remove(live)
            live.disconnect()
        }
        func wait(_ done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !done() && ContinuousClock.now < deadline { await Task.yield() }
            try #require(done())
        }
        try #require(window.goBack(to: live))
        terminal.say("demo")
        try await wait { live.input.visibleLine(0)?.text.contains("demo") == true }
        app.access.failure = nil
        app.access.transport.script.files = FakeFiles(home: "/demo")
        let files = try #require(navigation.browse(row, services: app.services))
        try await wait { files.model.state.phase == .ready }
        terminal.end(.dropped)
        try await wait { live.hasEnded }
        window.retry(user: app.services.user, access: app.access, reopening: app.services.reopening)
        try await wait { window.isInDoubt }
        navigation.seeMachines(from: window, sidebar: .fixed)
        #expect(Sessions.shared.has(live))
        #expect(window.displayedSession === live)
        #expect(Page(route: navigation.workspace.route).back == .connection)
        #expect(navigation.visibleFiles?.model === files.model)
        #expect(navigation.listWindow === files.login.window)
        #expect(!navigation.listWindow.isInDoubt)
        #expect(navigation.listWindow.machine?.id == row.id)

        app.access.failure = .loginRefused
        let connect = try #require(navigation.notice(in: window, rows: rows, services: app.services)?.connect)
        connect()
        try await wait { app.access.calls.count == 2 && window.isInDoubt }
        #expect(window.displayedSession === live)
        #expect(live.input.visibleLine(0)?.text.contains("demo") == true)

        navigation.closeTab(live)
        #expect(!Sessions.shared.has(live))
        #expect(window.displayedSession == nil)
        #expect(!window.isInDoubt)
        #expect(navigation.notice(in: window, rows: rows, services: app.services) == nil)
        #expect(navigation.visibleFiles?.model === files.model)
        #expect(files.model.state.phase == .ready)
        #expect(Page(route: navigation.workspace.route).back == .machines)
        #expect(navigation.workspace.selection == nil)
    }

    @MainActor @Test func sideBySideNoticesActOnlyInTheirOwnPane() async throws {
        let app = Reopened(), address = "100.64.0.5"
        app.world = World(added: [address], reported: ["aurora.exemplo.ts.net"], address: address)
        await app.services.list.refresh()
        let rows = await app.services.list.state.machines
        let row = try #require(rows.first { $0.id == MachineID(address) })
        var old = row
        old.mark = IdentityMark(epoch: nil, all: 0, own: 1)
        let terminal = ScriptedTerminal(), live = LiveSession(old, terminal)
        let navigation = WorkspaceNavigation(.connection)
        let window = navigation.connection
        Sessions.shared.add(live)
        defer {
            navigation.closeFiles()
            if let next = window.session, next !== live { Sessions.shared.remove(next); next.disconnect() }
            window.leave()
            Sessions.shared.remove(live)
            live.disconnect()
        }
        func wait(_ done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !done() && ContinuousClock.now < deadline { await Task.yield() }
            try #require(done())
        }
        try #require(window.goBack(to: live))
        terminal.end(.dropped)
        try await wait { live.hasEnded }
        window.retry(user: app.services.user, access: app.access, reopening: app.services.reopening)
        try await wait { window.isInDoubt }
        let files = try #require(navigation.browse(old, services: app.services))
        try await wait { files.model.state.canReconnect }
        await files.model.perform(.reconnect)
        let login = files.login.window
        try await wait { login.isInDoubt && files.model.state.phase == .ended(.chooseMachine) }
        #expect(app.access.calls.count == 1)
        for count in 2...4 {
            app.access.failure = count == 3 ? .cancelled : .loginRefused
            let connect = try #require(navigation.notice(in: login, rows: rows, services: app.services)?.connect)
            connect()
            try await wait { app.access.calls.count == count && login.isInDoubt && files.model.state.phase == .ended(.chooseMachine) }
            #expect(window.session === live)
            #expect(window.isInDoubt)
            #expect(app.access.calls.last?.1 == .files)
            #expect(app.access.calls.last?.0 == Target(row, user: app.services.user(row)))
        }
        app.access.failure = nil
        app.access.transport.script.trusted = { _ in }
        let cancelFiles = try #require(navigation.notice(in: login, rows: rows, services: app.services)?.connect)
        cancelFiles()
        try await wait { files.model.busyOpening && app.access.calls.count == 5 }
        await files.model.perform(.cancelWait)
        try await wait { login.isInDoubt && files.model.state.phase == .ended(.chooseMachine) }
        #expect(navigation.notice(in: login, rows: rows, services: app.services)?.connect != nil)
        navigation.seeMachines(from: window, sidebar: .fixed)
        #expect(navigation.visibleFiles?.model === files.model)
        #expect(login.isInDoubt)
        #expect(navigation.listWindow === login)
        #expect(navigation.listWindow.isInDoubt)
        navigation.seeMachines(from: login, sidebar: .fixed)
        #expect(navigation.visibleFiles == nil)
        #expect(navigation.listWindow === window)
        #expect(navigation.listWindow.isInDoubt)
        #expect(navigation.darkTop(sidebar: .stack))
        #expect(SessionRow(row).action(connects: true, demo: false) == "Voltar a")
        let cancelSession = try #require(navigation.notice(in: window, rows: rows, services: app.services)?.connect)
        cancelSession()
        try await wait { window.connectingAddress && app.access.calls.count == 6 }
        #expect(window.previousOutput === live)
        #expect(window.displayedSession === live)
        #expect(navigation.darkTop(sidebar: .stack))
        #expect(navigation.darkTop(sidebar: .overlay(open: false)))
        #expect(!navigation.darkTop(sidebar: .fixed))

        // The second window takes the output, not the login waiting in this one.
        let other = ConnectionWindow()
        defer { other.leave() }
        try #require(other.goBack(to: live))
        live.take(other.id)
        #expect(other.displayedSession === live)
        #expect(window.displayedSession == nil)
        #expect(window.phase == .connecting)
        #expect(window.connectingAddress)
        window.cancelAddressLogin()
        #expect(window.session === live)
        #expect(window.isInDoubt)
        #expect(live.holder == other.id)
        live.take(window.id)
        app.access.transport.script.trusted = { $0.emit(.loggedIn) }
        let connect = try #require(navigation.notice(in: window, rows: rows, services: app.services)?.connect)
        connect()
        try await wait { window.session != nil && window.session !== live }
        #expect(window.session?.machine.mark == row.mark)
        #expect(!Sessions.shared.has(live))
        #expect(app.access.calls.last?.1 == .session)
        #expect(Sessions.shared.open(on: try #require(row.id)) == 1)
    }

    @MainActor @Test(arguments: [true, false]) func aTapChoosesOnlyTheAddressRowOnce(_ inFiles: Bool) async throws {
        let app = Reopened(), address = "100.64.0.22"
        let id = try #require(MachineID(address))
        let name = "aurora.exemplo.ts.net"
        app.world = World(added: [address], reported: [name], address: address, options: [id: MachineOptions(loginUser: "demo")])
        await app.services.list.refresh()
        let row = try #require(await app.services.list.state.machines.first { $0.id == id })
        let mark = try #require(row.mark)
        for attempt in 1...2 {
            let caller: any Caller = inFiles ? try await FilesCaller(row, app) : try await ConnectionCaller(row, app)
            #expect(app.access.calls.count == attempt)
            #expect(app.access.calls.last?.0 == Target(machine: id, loginUser: "demo", mark: mark))
            #expect(try await ask(caller, app) == .choose)
            #expect(caller.window.isInDoubt)
        }
    }

    @MainActor @Test(arguments: [true, false]) func everyTargetUsesTheCurrentRow(_ inFiles: Bool) async throws {
        let app = Reopened()
        let name = "aurora.exemplo.ts.net"
        app.world = World(reported: [name])
        await app.services.list.refresh()
        let row = try #require(await app.services.list.state.machines.first)
        let id = try #require(row.id)
        let mark = try #require(row.mark)
        let caller: any Caller = inFiles ? try await FilesCaller(row, app) : try await ConnectionCaller(row, app)
        if !inFiles {
            #expect(app.access.calls.first?.0 == Target(machine: id, loginUser: linuxUser, mark: mark))
        }
        app.world.options = [id: MachineOptions(loginUser: "demo")]
        #expect(try await ask(caller, app) == .open(name, "demo"))
        #expect(app.access.calls.last?.0 == Target(machine: id, loginUser: "demo", mark: mark))
        app.world.registrations = .locked
        #expect(try await ask(caller, app) == .open(name, "demo"))
        #expect(app.access.calls.last?.0 == Target(machine: id, loginUser: "demo", mark: nil))
    }

    /// Every source in every state, for every kind of row, in Files and in the connection page.
    @MainActor @Test(arguments: [true, false]) func everyCombinationOfSourcesAndRows(_ inFiles: Bool) async throws {
        let mac = "aurora.exemplo.ts.net"
        var checked = 0
        for row in Row.allCases {
            let app = Reopened()
            let machine = row == .renamed ? Machine(manual: mac) : try opened(mac)
            for manual in World.Source.allCases {
                for registrations in World.Source.allCases {
                    for trust in World.Source.allCases {
                        for query in World.Source.allCases {
                            var world = World(manual: manual, registrations: registrations, trust: trust, query: query)
                            let last = Outcome.open(mac, machine.defaultLoginUser)
                            let expected: Outcome
                            switch row {
                            case .same:
                                world.reported = [mac, "aurora.outra.ts.net"]
                                // The row says Linux now, and its default login user came with it.
                                expected = query == .readable ? .open(mac, linuxUser) : last
                            case .withoutFullName:
                                world.added = ["aurora"]
                                expected = world.readable ? .choose : last
                            case .renamed:
                                world.added = [mac]
                                world.reported = [mac]
                                expected = query == .readable ? .open(mac, linuxUser) : last
                            case .otherTailnet:
                                world.reported = ["aurora.outra.ts.net"]
                                expected = query == .readable ? .choose : last
                            case .absent:
                                world.added = ["brisa"]
                                world.reported = ["casa.exemplo.ts.net"]
                                expected = world.readable ? .removed : last
                            }
                            app.world = world
                            let caller: any Caller = inFiles ? try await FilesCaller(machine, app) : try await ConnectionCaller(machine, app)
                            let outcome = try await ask(caller, app)
                            #expect(outcome == expected, "\(row): \(manual), \(registrations), \(trust), \(query)")
                            checked += 1
                        }
                    }
                }
            }
        }
        #expect(checked == 5 * 81)
    }

    /// A poorer row in between does not make the window forget which Machine it had.
    @MainActor @Test(arguments: [true, false]) func theOpenedMachineIsNeverForgotten(_ inFiles: Bool) async throws {
        let app = Reopened()
        let mac = "aurora.exemplo.ts.net"
        let machine = try opened(mac)
        let caller: any Caller = inFiles ? try await FilesCaller(machine, app) : try await ConnectionCaller(machine, app)
        let last = Outcome.open(mac, "demo")
        app.world = World(added: ["aurora"], answers: false)
        #expect(try await ask(caller, app) == last)
        app.world = World(added: ["aurora"], reported: ["aurora.outra.ts.net"])
        #expect(try await ask(caller, app) == .choose)
        app.world = World(trust: .damaged, query: .damaged)
        #expect(try await ask(caller, app) == last)
        app.world = World(reported: ["aurora.exemplo.ts.net"])
        #expect(try await ask(caller, app) == .open(mac, linuxUser))
    }

    /// The visit stays open to another attempt whenever the list could not tell. When it found another
    /// Machine instead, both screens say the same, the folder stays and the only way on is the list.
    @MainActor @Test func onlyAChoiceEndsTheVisit() async throws {
        let app = Reopened()
        app.access.failure = nil
        app.access.transport.script.files = FakeFiles(home: "/demo")
        app.world = World(reported: ["aurora.exemplo.ts.net"])
        await app.services.list.refresh()
        let row = try #require(await app.services.list.state.machines.first)
        let presentation = FilePresentation(row, services: app.services)
        let model = try #require(presentation).model
        defer { model.close() }
        func wait(_ phase: BrowserState.Phase) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while model.state.phase != phase, ContinuousClock.now < deadline { await Task.yield() }
            try #require(model.state.phase == phase)
        }
        await model.perform(.start)
        try await wait(.ready)
        app.access.transport.connections.last?.end(.dropped)
        try await wait(.ended(.dropped))
        app.world = World(trust: .damaged, query: .damaged)
        await app.services.list.refresh()
        app.access.failure = .trust(.corrupt)
        await model.perform(.reconnect)
        try await wait(.ended(.refused))
        #expect(model.state.canReconnect)
        app.access.failure = nil
        app.world = World(reported: ["aurora.exemplo.ts.net"])
        await app.services.list.refresh()
        await model.perform(.reconnect)
        try await wait(.ready)

        app.access.transport.connections.last?.end(.dropped)
        try await wait(.ended(.dropped))
        app.world = World(reported: ["aurora.outra.ts.net"])
        await app.services.list.refresh()
        let calls = app.access.calls.count
        await model.perform(.reconnect)
        try await wait(.ended(.chooseMachine))
        let login = try #require(presentation).login.window
        guard case .ended(let ending) = login.phase else { throw StorageFailure.load }
        let notice = try #require(FilesNotice(model.state, machine: "aurora", cause: login.filesCause, ending: ending))
        #expect(notice.title == "Escolha a máquina na lista")
        #expect(notice.text == "O Tailterm não conseguiu confirmar qual delas é aurora.exemplo.ts.net e não se conectou.")
        #expect(notice.target == nil)
        #expect(notice.action == .machines)
        #expect(login.isInDoubt)
        #expect(notice.spoken == notice.title + "\n" + (notice.text ?? ""))
        #expect(model.state.folder != nil)
        #expect(!model.canNavigate)
        await model.perform(.reconnect)
        #expect(app.access.calls.count == calls)
    }

    /// The same words in the connection page, with one button. Without a full name, the name it was added with.
    @MainActor @Test(arguments: [("aurora.exemplo.ts.net", "aurora.exemplo.ts.net"), ("aurora", "aurora"), ("100.64.0.1", "100.64.0.1")])
    func theConnectionPageSendsTheOwnerToTheList(_ added: String, _ shown: String) async throws {
        let window = ConnectionWindow()
        let machine = added.hasSuffix(".ts.net") ? try opened(added) : Machine(manual: added)
        window.connect(machine, user: "demo", access: nil)
        window.retry(user: { _ in "demo" }, access: nil, reopening: { _ in .choose })
        let deadline = ContinuousClock.now + .seconds(8)
        while window.phase == .connecting, ContinuousClock.now < deadline { await Task.yield() }
        guard case .ended(let ending) = window.phase else { throw StorageFailure.load }
        let text = added == "100.64.0.1"
            ? "Um nome da lista tem agora o endereço 100.64.0.1. Pode ser outra máquina, e o Tailterm não se conectou."
            : "O Tailterm não conseguiu confirmar qual delas é \(shown) e não se conectou."
        let title = added == "100.64.0.1" ? "Escolha como conectar" : "Escolha a máquina na lista"
        #expect(ending == ConnectionEnding(title: title, text: text, retry: nil, second: .machines))
        #expect(ending.spoken == title + ". " + text)
        // The list beside it marks no row.
        #expect(window.isInDoubt)
        window.connect(machine, user: "demo", access: nil)
        #expect(!window.isInDoubt)
        #expect(window.sheet == nil)
    }

    /// The trust itself can ask for a new list. That page and that strip keep their words and their ways out.
    @Test func aRealRefreshRequiredKeepsItsText() throws {
        let cause = AccessError.trust(.refreshRequired)
        let ending = ConnectionEnding.failed(cause, machine: "aurora")
        #expect(ending == ConnectionEnding(title: "A identidade de aurora precisa ser conferida",
                                           text: "Atualize a lista de máquinas antes de conectar.",
                                           retry: "Tentar de novo", second: .back))
        #expect(ending.spoken == nil)
        #expect(cause.visitEnd == .refused)
        let folder = RemotePath(bytes: Array("/demo".utf8))
        let state = BrowserState(phase: .ended(cause.visitEnd), folder: folder,
                                 failure: .init(target: .folder(folder), error: .ended(cause.visitEnd)))
        let notice = try #require(FilesNotice(state, machine: "aurora", cause: cause, ending: ending))
        #expect(notice.title == ending.title)
        #expect(notice.text == ending.text)
        #expect(notice.target == "Pasta «/demo»")
        #expect(notice.action == .reconnect("Reconectar"))
    }
}
#endif
