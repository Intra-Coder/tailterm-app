@testable import Access
import AccessTesting
import Foundation
@testable import Machines
import Testing

@Suite(.timeLimit(.minutes(1))) struct IdentityTests {
    @Test func aFirstLoginAsksOnceAndSaves() async throws {
        let world = World(), tap = Tap(), ui = tap.ui
        let login = Task { try await world.connect(World.desk, .session, ui) }
        await until { ui.asked == [FakeKey.a.display] }
        // Nothing was answered, so nothing was sent to authenticate.
        #expect(world.last.decisions == [])
        #expect(await world.pins() == nil)
        tap.answer.resolve(true)
        let link = try await login.value
        #expect(link.key == FakeKey.a && link.machine == World.desk)
        #expect(world.last.decisions == [true] && world.last.loginUsers == ["demo"])
        #expect(await world.pins()?[FakeKey.a]?.touched == true)
        await link.close()

        let again = TestUI()
        #expect(await world.cause(World.desk, .files, again) == nil)
        #expect(again.asked == [])
        #expect(world.last.preferredKeys == [FakeKey.a.bytes])
        #expect(world.transport.connections.count == 2)
    }

    @Test func refusalSilenceAndCancellingEndWithoutALogin() async {
        let endings: [(AccessError, @Sendable (Tap, World, Task<AccessError?, Never>) -> Void)] = [
            (.declined, { tap, _, _ in tap.answer.resolve(false) }),
            (.unanswered, { _, world, _ in world.last.end(.hostKeyUnanswered) }),
            (.cancelled, { _, _, login in login.cancel() }),
            (.dropped, { _, world, _ in world.last.end(.dropped) }),
        ]
        for (expected, end) in endings {
            let world = World(), tap = Tap(), ui = tap.ui
            let login = world.start(World.desk, .session, ui)
            await until { !ui.asked.isEmpty }
            end(tap, world, login)
            #expect(await login.value == expected)
            #expect(world.last.decisions == [])
            #expect(await world.pins() == nil)
            #expect(world.last.closeCalls > 0)
        }
    }

    @Test func aKeyThatCannotBeSavedIsNotUsed() async {
        let world = World()
        world.storage.failWrites = true
        #expect(await world.cause() == .trust(.writeFailed))
        #expect(world.last.decisions == [])
    }

    @Test func unreadableRecordsStopBeforeTheNetwork() async {
        for (fault, error) in [(TrustMemory.Fault.locked, TrustError.unavailableNow), (.authentication, .corrupt)] {
            let world = World()
            _ = await world.cause()
            world.storage.fault = fault
            #expect(await world.cause() == .trust(error))
            #expect(world.transport.connections.count == 1)
        }
    }

    @Test func anotherKeyThanTheSavedOneIsNeverAskedAbout() async {
        let world = World(), ui = TestUI()
        #expect(await world.cause() == nil)
        world.keys.withLock { $0[World.deskAddress] = FakeKey.b }
        #expect(await world.cause(World.desk, .session, ui) == .hostKeyMismatch(FakeKey.b.display))
        #expect(ui.asked == [] && world.last.decisions == [])
    }

    @Test func aLoginBeforeAKeyIsNotALogin() async {
        let world = World()
        world.transport.script.login = { $0.emit(.loggedIn) }
        #expect(await world.cause() == .dropped)
    }

    @Test func theRemoteScreenNeedsAConfirmedIdentityAndNeverAsks() async throws {
        let world = World(), screen = LoginPurpose.remoteScreen(port: LoopbackPort(5900)!), ui = TestUI()
        #expect(await world.cause(World.desk, screen, ui) == .identityRequired(.missing))
        // A second Seed's own key is saved automatically, which is not enough.
        world.answers([:])
        try await world.ask()
        world.answers([:], from: "other")
        try await world.ask("other")
        #expect(await world.cause(World.other, screen, ui) == .identityRequired(.automaticOnly))
        #expect(world.last.decisions == [])

        // K2, K3: the owner confirms outside the visit, then the visit opens.
        let attempt = try await world.trust.begin(for: World.other, scene: UUID())
        try await world.trust.confirmIdentity(
            try await world.trust.requestIdentityConfirmation(attempt, key: FakeKey.c) { _ in true })
        let link = try await world.connect(World.other, screen, ui)
        _ = try await link.openLoopback()
        await #expect(throws: ForwardError.access(.wrongPurpose)) { _ = try await link.openLoopback() }
        #expect(world.last.forwardPort == 5900 && world.last.channels.map(\.kind) == [.loopback])
        #expect(ui.asked == [])
        await link.close()
    }

    /// The row was read before another machine took the name. Its login user was chosen for the first.
    @Test func aRowOfTheMachineBeforeOpensNothing() async throws {
        let world = World(), old = try await world.trust.begin(for: World.desk, scene: UUID())
        let registrations = await world.trust.registrations
        var row = Machine(manual: World.desk)
        row.mark = try registrations.mark(of: World.desk)
        var target = try #require(Target(row))
        func login() async -> AccessError? {
            do throws(AccessError) { await (try world.access.connect(target, purpose: .session, ui: TestUI())).close() } catch { return error }
            return nil
        }
        #expect(await login() == nil)
        let logins = world.transport.connections.count
        try registrations.advance(World.desk, by: Succession(from: old.epoch.persistentID, to: UUID(), node: nil))
        #expect(await login() == .trustWithdrawn)
        // Read when nothing could tell whose the name was.
        row.mark = nil
        target = try #require(Target(row))
        #expect(await login() == .trustWithdrawn)
        #expect(world.transport.connections.count == logins)
    }

    // MARK: One question per Machine and key

    @Test func waitersShareTheQuestionNotTheConnection() async {
        for trusted in [true, false] {
            let world = World(), tap = Tap(), first = tap.ui, second = TestUI()
            let one = world.start(World.desk, .session, first)
            await until { !first.asked.isEmpty }
            let two = world.start(World.desk, .files, second)
            await until { second.stages.contains(.decidingElsewhere(scene: first.scene)) }
            tap.answer.resolve(trusted)
            #expect(await one.value == (trusted ? nil : .declined))
            #expect(await two.value == (trusted ? nil : .declined))
            #expect(first.asked.count == 1 && second.asked == [])
            #expect(world.transport.connections.count == 2)
        }
    }

    @Test func leavingTheQuestionHandsItOn() async {
        let world = World(), first = Tap().ui, tap = Tap(), second = tap.ui
        let one = world.start(World.desk, .session, first)
        await until { !first.asked.isEmpty }
        let two = world.start(World.desk, .files, second)
        await until { !second.stages.filter { $0 != .reaching && $0 != .checkingIdentity }.isEmpty }
        one.cancel()
        #expect(await one.value == .cancelled)
        await until { !second.asked.isEmpty }
        tap.answer.resolve(true)
        #expect(await two.value == nil)
    }

    @Test func everyWaiterPointsToTheWindowThatAsksNow() async {
        let world = World(), first = Tap().ui, tap = Tap(), second = tap.ui, third = TestUI()
        let one = world.start(World.desk, .session, first)
        await until { !first.asked.isEmpty }
        let two = world.start(World.desk, .files, second)
        await until { second.stages.last == .decidingElsewhere(scene: first.scene) }
        let three = world.start(World.desk, .session, third)
        await until { third.stages.last == .decidingElsewhere(scene: first.scene) }
        one.cancel()
        #expect(await one.value == .cancelled)
        await until { !second.asked.isEmpty }
        await until { third.stages.last == .decidingElsewhere(scene: second.scene) }
        tap.answer.resolve(true)
        #expect(await two.value == nil)
        #expect(await three.value == nil)
        #expect(third.asked == [])
    }

    @Test func aSlowWindowKeepsItsOrderAndHoldsNobodyElse() async {
        let world = World(), first = Tap().ui, slow = SlowUI(), tap = Tap(), third = tap.ui
        let one = world.start(World.desk, .session, first)
        await until { !first.asked.isEmpty }
        let two = Task { () -> AccessError? in
            do throws(AccessError) {
                await (try world.access.connect(world.row(), purpose: .files, ui: slow)).close()
            } catch { return error }
            return nil
        }
        await until { world.transport.connections.count == 2 && slow.isHeld }
        // It is still busy with its first news. The question goes on without it.
        let three = world.start(World.desk, .session, third)
        await until { third.stages.last == .decidingElsewhere(scene: first.scene) }
        two.cancel()
        #expect(await two.value == .cancelled)
        one.cancel()
        #expect(await one.value == .cancelled)
        await until { !third.asked.isEmpty }
        tap.answer.resolve(true)
        #expect(await three.value == nil)
        slow.release()
    }

    @Test func decidingElsewhereComesAfterCheckingTheIdentity() async {
        for _ in 0..<100 {
            let world = World(), tap = Tap(), first = tap.ui, second = TestUI()
            let one = world.start(World.desk, .session, first)
            await until { !first.asked.isEmpty }
            let two = world.start(World.desk, .files, second)
            await until { second.stages.count == 3 }
            #expect(second.stages == [.reaching, .checkingIdentity, .decidingElsewhere(scene: first.scene)])
            tap.answer.resolve(false)
            #expect(await one.value == .declined)
            #expect(await two.value == .declined)
        }
    }

    @Test func aDropWhileAskingIsADrop() async {
        for _ in 0..<200 {
            let world = World(), ui = Tap().ui
            let login = world.start(World.desk, .session, ui)
            await until { !ui.asked.isEmpty }
            world.last.end(.dropped)
            #expect(await login.value == .dropped)
        }
    }

    @Test func aWaiterLeavesAlone() async {
        let world = World(), tap = Tap(), first = tap.ui, second = TestUI()
        let one = world.start(World.desk, .session, first)
        await until { !first.asked.isEmpty }
        let two = world.start(World.desk, .files, second)
        await until { second.stages.contains(.decidingElsewhere(scene: first.scene)) }
        two.cancel()
        #expect(await two.value == .cancelled)
        tap.answer.resolve(true)
        #expect(await one.value == nil)
        #expect(second.asked == [] && first.asked.count == 1)
    }

    @Test func theFirstOfTwoAcceptedKeysWins() async {
        let world = World(), taps = [Tap(), Tap()], windows = taps.map(\.ui)
        let one = world.start(World.desk, .session, windows[0])
        await until { !windows[0].asked.isEmpty }
        world.keys.withLock { $0[World.deskAddress] = FakeKey.b }
        let two = world.start(World.desk, .session, windows[1])
        await until { !windows[1].asked.isEmpty }
        taps[1].answer.resolve(true)
        #expect(await two.value == nil)
        taps[0].answer.resolve(true)
        #expect(await one.value == .hostKeyMismatch(FakeKey.a.display))
        #expect(await world.pins()?.keys.map { $0 } == [FakeKey.b])
    }

    @Test func startingAgainInTheMiddleKeepsOnlyWhatWasSaved() async {
        let world = World(), ui = Tap().ui
        let lost = world.start(World.desk, .session, ui)
        await until { !ui.asked.isEmpty }
        let restarted = World(world.storage), again = TestUI()
        #expect(await restarted.cause(World.desk, .session, again) == nil)
        #expect(again.asked.count == 1)
        let third = TestUI()
        #expect(await World(world.storage).cause(World.desk, .session, third) == nil)
        #expect(third.asked == [])
        lost.cancel()
        _ = await lost.value
    }

    // MARK: Trust that changes

    /// A Seed the owner confirmed, which published desk's key, and an open link to desk.
    private func published(_ purpose: LoginPurpose) async throws -> (World, AuthenticatedLink) {
        let world = World()
        world.answers(["desk": [FakeKey.a]])
        try await world.ask()
        let link = try await world.connect(World.desk, purpose)
        return (world, link)
    }

    private func works(_ link: AuthenticatedLink) async -> Bool {
        guard link.core.purpose == .session else { return (try? await link.openFiles().realPath(Array(".".utf8))) != nil }
        return (try? await link.openPTY()) != nil
    }

    @Test(arguments: [LoginPurpose.session, .files]) func anOpenLinkOutlivesAReset(_ purpose: LoginPurpose) async throws {
        let (world, link) = try await published(purpose)
        let connection = world.last
        // Damage alone.
        world.storage.fault = .authentication
        #expect(await works(link))
        #expect(await world.cause(World.desk, purpose) == .trust(.corrupt))
        try await world.reset()
        // The event was heard: a login under way would have ended with it.
        #expect(await works(link))
        #expect(link.core.cause == nil && connection.closeCalls == 0)
        // The library checks the same key again without asking anyone.
        connection.present(FakeKey.a, rekey: true)
        await until { connection.decisions == [true, true] }
        // Reconnecting follows the current rules: a first contact again.
        let ui = TestUI()
        #expect(await world.cause(World.desk, purpose, ui) == nil)
        #expect(ui.asked == [FakeKey.a.display])
        connection.present(FakeKey.b, rekey: true)
        #expect(await link.end() == .failed(.hostKeyMismatch(FakeKey.b.display)))
        #expect(connection.decisions == [true, true])
    }

    @Test(arguments: [LoginPurpose.session, .files]) func onlyTheOwnersReplacementEndsAnOpenLink(_ purpose: LoginPurpose) async throws {
        let (world, link) = try await published(purpose)
        let connection = world.last
        world.answers(["desk": [FakeKey.c]])
        try await world.ask()
        #expect(await works(link))
        #expect(link.core.cause == nil)
        #expect(await world.cause(World.desk, purpose) == .trust(.blocked))
        try await world.confirmReplacement(World.desk)
        #expect(await link.end() == .failed(.identityReplaced))
        #expect(connection.released)
    }

    @Test func aKeyThatStaysConfirmedKeepsItsLink() async throws {
        let (world, link) = try await published(.session)
        try await world.reset()
        world.keys.withLock { $0[World.deskAddress] = FakeKey.c }
        #expect(await world.cause() == nil)
        let retired = try await world.connect()
        // The owner now confirms the key of the first link again.
        try await world.ask()
        try await world.confirmReplacement(World.desk)
        #expect(await retired.end() == .failed(.identityReplaced))
        #expect(await works(link))
        try await world.remove(World.desk)
        // The events arrive in order, so the replacement had no effect here.
        #expect(await link.end() == .failed(.machineRemoved))
    }

    @Test(arguments: [LoginPurpose.session, .files]) func removingAMachineEndsOnlyItsLinks(_ purpose: LoginPurpose) async throws {
        let (world, link) = try await published(purpose)
        let other = try await world.connect(World.other, purpose)
        try await world.remove(World.desk)
        #expect(await link.end() == .failed(.machineRemoved))
        #expect(await works(other))
        #expect(other.core.cause == nil)
        await other.close()
    }

    @Test func aLoginUnderWayEndsWithTheTrustItBeganWith() async throws {
        let changes: [@Sendable (World) async throws -> Void] = [
            { try await $0.reset() }, { try await $0.remove(World.desk) },
        ]
        for change in changes {
            for asking in [true, false] {
                let world = World(), ui = asking ? Tap().ui : TestUI()
                world.transport.script.trusted = { _ in }
                let login = world.start(World.desk, .session, ui)
                await until { asking ? !ui.asked.isEmpty : !world.transport.connections.isEmpty && world.last.decisions == [true] }
                if asking { _ = try await world.trust.begin(for: World.other, scene: UUID()) }
                if asking, await world.pins(World.seed) == nil { await saveSomething(world) }
                try await change(world)
                #expect(await login.value == .trustWithdrawn)
                #expect(world.last.closeCalls > 0)
            }
        }
    }

    @Test func aConfirmedReplacementEndsTheLoginUnderWay() async throws {
        let world = World()
        world.answers(["desk": [FakeKey.a]])
        try await world.ask()
        world.transport.script.trusted = { connection in
            if connection.address != World.deskAddress { connection.emit(.loggedIn) }
        }
        let login = world.start()
        await until { world.last.address == World.deskAddress && world.last.decisions == [true] }
        let held = world.last
        world.answers(["desk": [FakeKey.c]])
        try await world.ask()
        #expect(held.closeCalls == 0)
        try await world.confirmReplacement(World.desk)
        #expect(await login.value == .trustWithdrawn)
        #expect(held.released)
    }

    /// There must be a record for its damage to be noticed.
    private func saveSomething(_ world: World) async {
        world.transport.script.trusted = { $0.emit(.loggedIn) }
        let desk = world.last
        #expect(await world.cause(World.other) == nil)
        #expect(desk.ended == nil)
    }

    @Test func theLastWordBeforeALinkIsFromMachines() async throws {
        let world = World()
        world.answers(["desk": [FakeKey.a]])
        try await world.ask()
        world.transport.script.trusted = { connection in
            if connection.address != World.deskAddress { connection.emit(.loggedIn) }
        }
        let login = world.start()
        await until { world.last.address == World.deskAddress && world.last.decisions == [true] }
        let held = world.last
        // Another window's query brings another key while this login waits. Nobody confirmed it.
        world.answers(["desk": [FakeKey.c]])
        try await world.ask()
        held.emit(.loggedIn)
        #expect(await login.value == .trust(.blocked))
        #expect(held.closeCalls > 0)
    }

    @Test func aChangedKeyWinsOverTheDropThatFollows() async throws {
        let world = World()
        let link = try await world.connect()
        world.last.present(FakeKey.b, rekey: true)
        world.last.end(.dropped)
        #expect(await link.end() == .failed(.hostKeyMismatch(FakeKey.b.display)))
        // Even another key that is saved for the same Machine.
        let both = World()
        both.answers(["desk": [FakeKey.a, FakeKey.c]])
        try await both.ask()
        let second = try await both.connect()
        both.last.present(FakeKey.c, rekey: true)
        #expect(await second.end() == .failed(.hostKeyMismatch(FakeKey.c.display)))
    }
}
