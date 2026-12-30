@_spi(PrivateRoute) @testable import Access
import AccessTesting
import Foundation
@testable import Machines
import Synchronization
import Testing

/// What ends a login is its cause from the moment it happens, not from when somebody looks.
@Suite(.timeLimit(.minutes(1))) struct CauseOrderTests {
    enum Later: CaseIterable { case cancel, removal, limit }

    @Test(arguments: [LoginPurpose.session, .remoteScreen(port: LoopbackPort(5900)!)], Later.allCases)
    func theLastFailedDialIsTheCauseBeforeTheDialsClose(_ purpose: LoginPurpose, _ later: Later) async throws {
        let world = World(), holding = Shared<[FakeConnection]>([])
        world.transport.script.dial = { [transport = world.transport] _ in
            transport.connections.last!.holdsClosing = true
            holding.withLock { $0.append(transport.connections.last!) }
            return .fails
        }
        let login = world.start(World.desk, purpose)
        await until { world.transport.connections.last?.closeCalls == 1 }
        switch later {
        case .cancel: login.cancel()
        case .removal: try await world.remove(World.desk)
        case .limit: world.clock.advance(.seconds(31))
        }
        for connection in holding.withLock({ $0 }) { connection.holdsClosing = false }
        #expect(await login.value == .unreachable)
    }

    /// A cancellation during the dials still counts, and so does one before the last of them failed.
    @Test func aCancellationBeforeTheLastDialFailsStays() async {
        let world = World()
        world.transport.script.dial = { _ in .hangs }
        let login = world.start()
        await until { world.transport.connections.last?.blockedCalls == 1 }
        world.last.holdsClosing = true
        login.cancel()
        await until { world.last.closeCalls == 1 }
        world.last.holdsClosing = false
        #expect(await login.value == .cancelled)
    }

    /// Both happen inside the removal, before the store has a turn for the login to begin.
    @Test(arguments: [true, false]) func whatEndsALoginBeforeItBeginsKeepsItsOrder(_ removedFirst: Bool) async throws {
        let world = World(), login = Shared<Task<AccessError?, Never>?>(nil), others = Shared<[TrustObservation]>([])
        let cancels = { @Sendable in
            others.withLock { $0.append(world.trust.observe { _ in login.withLock { $0 }?.cancel() }) }
        }
        let opened = try await world.trust.begin(for: World.desk, scene: UUID())
        if !removedFirst { cancels() }
        let before = world.trust.observers
        // The store is busy from before the login asks for its turn until after the news.
        let removal = await world.trust.removing(opened) {
            login.withLock { $0 = world.start() }
            while world.trust.observers == before {}
            if removedFirst { cancels() }
        }
        #expect(removal == nil)
        #expect(await login.withLock { $0 }!.value == (removedFirst ? .trustWithdrawn : .cancelled))
        others.withLock { $0.forEach { $0.cancel() } }
        #expect(world.trust.observers == 0 && world.transport.connections.isEmpty)
    }

    @Test func newsAboutAnotherMachineBeforeTheLoginBeginsEndsNothing() async throws {
        let world = World(), login = Shared<Task<AccessError?, Never>?>(nil)
        let opened = try await world.trust.begin(for: World.other, scene: UUID())
        let removal = await world.trust.removing(opened) {
            login.withLock { $0 = world.start() }
            while world.trust.observers == 0 {}
        }
        #expect(removal == nil)
        #expect(await login.withLock { $0 }!.value == nil)
    }

    /// The key arrives after the 30 seconds and before their alarm.
    @Test(arguments: [false, true]) func aKeyAfterTheLimitIsNeverAskedAbout(_ pinned: Bool) async throws {
        let world = World(), ui = TestUI()
        if pinned { #expect(await world.cause() == nil) }
        world.transport.script.login = { [clock = world.clock] connection in
            clock.advance(.seconds(31), wakeSleepers: false)
            connection.present(FakeKey.a)
        }
        #expect(await world.cause(World.desk, .session, ui) == .unreachable)
        #expect(ui.asked.isEmpty && world.last.decisions != [true])
        #expect(await world.pins()?.count == (pinned ? 1 : nil))
        guard pinned else { return }
        world.transport.script.login = { [clock = world.clock] connection in
            clock.advance(.seconds(31), wakeSleepers: false)
            connection.present(FakeKey.b)
        }
        #expect(await world.cause(World.desk, .session, ui) == .hostKeyMismatch(FakeKey.b.display))
    }

    enum End: CaseIterable {
        case cancel, drop
        var cause: AccessError { self == .cancel ? .cancelled : .dropped }
    }

    /// The transport knows of the end, and Access has yet to hear of it.
    private func end(_ how: End, _ login: Task<AccessError?, Never>, _ ssh: FakeConnection) async {
        ssh.holdsEnd = true
        if how == .cancel { login.cancel() } else { ssh.end(.dropped) }
        await until { ssh.ended != nil }
    }

    @Test(arguments: End.allCases) func aTapAfterTheEndSavesNothing(_ how: End) async {
        let world = World(), tap = Promise<Bool>(), ui = TestUI { await tap.wait() }
        let login = world.start(World.desk, .session, ui)
        await until { !ui.asked.isEmpty }
        await end(how, login, world.last)
        tap.resolve(true)
        await until { world.checks.finished == 1 }
        #expect(await world.pins() == nil)
        world.last.holdsEnd = false
        #expect(await login.value == how.cause)
        #expect(await world.pins() == nil && world.last.decisions.isEmpty)
    }

    /// The window that waited for the same answer is asked, and may refuse.
    @Test(arguments: End.allCases) func aTapAfterTheEndDoesNotAnswerForAnotherWindow(_ how: End) async {
        let world = World(), tap = Promise<Bool>()
        let first = TestUI { await tap.wait() }, second = TestUI { false }
        let login = world.start(World.desk, .session, first)
        await until { !first.asked.isEmpty }
        let ssh = world.last
        let other = world.start(World.desk, .files, second)
        await until { second.stages.contains(.decidingElsewhere(scene: first.scene)) }
        await end(how, login, ssh)
        tap.resolve(true)
        #expect(await other.value == .declined)
        ssh.holdsEnd = false
        #expect(await login.value == how.cause)
        #expect(second.asked.count == 1 && first.asked.count == 1)
        #expect(await world.pins() == nil)
        #expect(world.transport.connections.allSatisfy { $0.decisions.isEmpty })
    }

    /// The question already passed on when the first window answers.
    @Test func anAnswerAfterTheQuestionPassedOnIsNobodys() async throws {
        let opened = try await World().trust.begin(for: World.desk, scene: UUID())
        let questions = Questions(), key = FakeKey.a, left = AttemptID(), tap = Tap(), second = tap.ui
        let first = TestUI {
            await until { Task.isCancelled }
            // A no here could reach the second window first, and look like its own.
            return true
        }
        let id = Questions.ID(machine: World.desk, epoch: opened.epoch, key: key)
        let login = Task { await questions.ask(id, ui: first, attempt: left, over: { false }) { _ in } }
        await until { !first.asked.isEmpty }
        let told = Shared(false)
        let other = Task {
            await questions.ask(id, ui: second, attempt: AttemptID(), over: { false }) { _ in told.withLock { $0 = true } }
        }
        await until { told.withLock { $0 } }
        login.cancel()
        #expect(await login.value == nil)
        await until { !second.asked.isEmpty }
        // The late yes has had its whole effect when this returns.
        await questions.decide(id, true, by: left)
        tap.answer.resolve(false)
        #expect(await other.value == false)
    }

    enum Work: CaseIterable { case answer, automaticSeed, firstSeed, savedKey }

    /// The login ends while its turn in Machines waits: nothing is saved, asked or answered after that.
    @Test(arguments: Work.allCases) func anEndWhileMachinesIsBusyChangesNothing(_ work: Work) async throws {
        let world = World(), record = EndRecord(), tap = Promise<Bool>(), ui = TestUI { await tap.wait() }
        world.answers([:])
        var machine = World.desk
        switch work {
        case .answer: break
        case .automaticSeed:
            try await world.ask()
            machine = World.other
        case .firstSeed: machine = World.seed
        case .savedKey: #expect(await world.cause() == nil)
        }
        let before = world.transport.connections.count, saved = await world.pins(machine), checked = world.checks.finished
        if work != .answer { world.transport.script.login = { _ in } }
        var purpose = LoginPurpose.session
        purpose.ending = record
        let login = work == .answer || work == .savedKey ? world.start(machine, purpose, ui) : Task { [machine] in
            do throws(AccessError) { try await world.ask(machine.name, ui) } catch { return error }
            return nil
        }
        await until { work == .answer ? !ui.asked.isEmpty : world.transport.connections.count > before && world.last.blockedCalls == 1 }
        let entered = Promise<Void>(), gate = DispatchSemaphore(value: 0)
        let busy = Task { await world.trust.busy(entered, gate) }
        await entered.wait()
        if work == .answer { tap.resolve(true) } else { world.last.present(work == .savedKey ? FakeKey.a : FakeKey.c) }
        await world.untilSomethingWaitsForMachines()
        if work == .savedKey {
            // The transport stands, so that only the clock can tell.
            record.setLimit(.seconds(1), now: world.clock.access.now) { .deadline }
            world.clock.advance(.seconds(1), wakeSleepers: false)
        } else {
            await end(.drop, login, world.last)
        }
        gate.signal()
        await busy.value
        await until { world.checks.finished == checked + 1 }
        #expect(await world.pins(machine) == saved)
        world.last.holdsEnd = false
        #expect(await login.value == (work == .savedKey ? .cancelled : .dropped))
        #expect(await world.pins(machine) == saved)
        #expect(world.last.decisions.isEmpty && ui.asked.count == (work == .answer ? 1 : 0))
        tap.resolve(false)
    }

    /// An attempt that ended while it waited behind another window is not asked.
    @Test func nobodyIsAskedForAnAttemptThatIsOver() async {
        let world = World(), tap = Tap(), first = tap.ui, second = TestUI()
        let login = world.start(World.desk, .session, first)
        await until { !first.asked.isEmpty }
        let other = world.start(World.desk, .files, second)
        await until { second.stages.contains(.decidingElsewhere(scene: first.scene)) }
        let ssh = world.last
        await end(.drop, other, ssh)
        login.cancel()
        #expect(await login.value == .cancelled)
        await until { world.checks.finished == 2 }
        #expect(second.asked.isEmpty)
        ssh.holdsEnd = false
        #expect(await other.value == .dropped)
        #expect(second.asked.isEmpty)
        #expect(await world.pins() == nil)
    }

    /// The same for the first Seed. The late tap neither confirms the Seed nor requests another question.
    @Test func aTapAfterTheDropConfirmsNoSeed() async throws {
        let world = World(), tap = Promise<Bool>(), ui = TestUI { await tap.wait() }
        world.answers([:])
        let query = Task { () -> AccessError? in
            do throws(AccessError) { try await world.ask("seed", ui) } catch { return error }
            return nil
        }
        await until { !ui.asked.isEmpty }
        await end(.drop, query, world.last)
        tap.resolve(true)
        await until { world.checks.finished == 1 }
        #expect(await world.pins(World.seed) == nil)
        world.last.holdsEnd = false
        #expect(await query.value == .dropped)
        #expect(await world.pins(World.seed) == nil)
        let again = TestUI()
        await #expect(throws: AccessError.trust(.retryRequired)) { try await world.ask("seed", again) }
        #expect(again.asked.isEmpty)
        try await world.ask("seed", retry: true, again)
        #expect(again.asked.count == 1)
    }

    @Test func aDropBeforeTheFirstConfirmationReadLetsTheNextQueryAsk() async throws {
        let world = World(), tap = Tap(), ui = tap.ui
        world.answers([:])
        let query = Task { try await world.ask("seed", ui) }

        await until { !ui.asked.isEmpty }
        // Deliver the end while the question is open, before Machines can reread after a yes.
        world.last.end(.dropped)
        await #expect(throws: AccessError.dropped) { try await query.value }
        await until { world.checks.finished == 1 }
        tap.answer.resolve(true)
        #expect(await world.pins(World.seed) == nil)

        let next = TestUI()
        await #expect(throws: AccessError.trust(.retryRequired)) { try await world.ask("seed", next) }
        #expect(next.asked.isEmpty)
        try await world.ask("seed", retry: true, next)
        #expect(next.asked.count == 1)
    }

    /// The alarm is late and Machines is busy, so that the comparison comes after the end.
    @Test(arguments: [false, true]) func anotherKeyOutranksALateLimitWithABusyStore(_ seed: Bool) async throws {
        let world = World()
        world.answers([:])
        if seed { try await world.ask() } else { #expect(await world.cause() == nil) }
        world.transport.script.login = { _ in }
        let login = seed ? Task { () -> AccessError? in
            do throws(AccessError) { try await world.ask() } catch { return error }
            return nil
        } : world.start()
        await until { world.transport.connections.count == 2 && world.last.blockedCalls == 1 }
        let entered = Promise<Void>(), gate = DispatchSemaphore(value: 0)
        let busy = Task { await world.trust.busy(entered, gate) }
        await entered.wait()
        world.clock.advance(.seconds(31), wakeSleepers: false)
        world.last.present(FakeKey.c)
        await until { world.last.closeCalls > 0 }
        // The end was delivered too, and cancelled the check, which now waits for its turn.
        await until { world.checks.cancelled == 1 || world.checks.finished == 2 }
        await world.untilSomethingWaitsForMachines(orChecked: 2)
        gate.signal()
        await busy.value
        #expect(await login.value == .hostKeyMismatch(FakeKey.c.display))
        #expect(world.last.decisions.isEmpty)
    }

    /// Another key was saved while this one was asked about. The end takes the question away, so the
    /// comparison only begins once its task was cancelled.
    @Test(arguments: End.allCases) func anotherKeySavedDuringTheQuestionOutranksTheEnd(_ how: End) async throws {
        let world = World(), ui = Tap().ui
        let login = world.start(World.desk, .session, ui)
        await until { !ui.asked.isEmpty }
        let opened = try await world.trust.begin(for: World.desk, scene: UUID())
        try await world.trust.accept(FakeKey.b, for: opened, unless: { false })
        if how == .cancel { login.cancel() } else { world.last.end(.dropped) }
        #expect(await login.value == .hostKeyMismatch(FakeKey.a.display))
        #expect(world.last.decisions.isEmpty)
        #expect(await world.pins()?.keys.map { $0 } == [FakeKey.b])
    }

    /// The whole answer of the Seed arrives after the 30 seconds and before their alarm.
    @Test func aLateAnswerOfTheSeedPublishesNothing() async throws {
        let world = World(), json = status(["desk": [FakeKey.a]], from: "seed")
        world.transport.script.command = { [clock = world.clock] _, channel in
            clock.advance(.seconds(31), wakeSleepers: false)
            channel.send(json)
            channel.finish(.exited(0))
        }
        await #expect(throws: AccessError.dropped) { try await world.ask() }
        #expect(await world.pins(World.seed) != nil)
        #expect(await world.pins() == nil)
    }

    /// Nor does a login that ends late send its command.
    @Test func aLateLoginOfTheSeedRunsNothing() async throws {
        let world = World()
        world.transport.script.trusted = { [clock = world.clock] connection in
            clock.advance(.seconds(31), wakeSleepers: false)
            connection.emit(.loggedIn)
        }
        await #expect(throws: AccessError.dropped) { try await world.ask() }
        #expect(world.last.decisions == [true] && world.last.openCalls == 0)
    }

    /// The request for an approval that arrives late changes neither the page nor the cause.
    @Test func aLateApprovalIsNotOne() async throws {
        let world = World(), ui = TestUI()
        world.transport.script.trusted = { [clock = world.clock] connection in
            clock.advance(.seconds(31), wakeSleepers: false)
            connection.banner("https://login.tailscale.com/a/1")
            connection.end(.dropped)
        }
        await #expect(throws: AccessError.dropped) { try await world.ask("seed", ui) }
        #expect(ui.approvals.isEmpty)
    }

    /// The other side of it: what was published in time is not reported as late.
    @Test func anAnswerPublishedInTimeIsASuccess() async throws {
        let world = World()
        let json = status(["desk": [FakeKey.a]], from: "seed")
        world.transport.script.command = { [clock = world.clock, storage = world.storage] _, channel in
            storage.writing.withLock { $0 = { clock.advance(.seconds(31)) } }
            channel.send(json)
            channel.finish(.exited(0))
        }
        try await world.ask()
        #expect(await world.pins()?[FakeKey.a] != nil)
    }

    /// Machines takes long to compare the key of an established Seed, and nobody is asked. That time
    /// counts, also with the alarm late.
    @Test func timeInMachinesWithoutAQuestionCounts() async throws {
        let world = World()
        world.answers([:])
        try await world.ask()
        world.answers(["desk": [FakeKey.a]])
        world.transport.script.login = { _ in }
        let query = Task { () -> AccessError? in
            do throws(AccessError) { try await world.ask() } catch { return error }
            return nil
        }
        await until { world.transport.connections.count == 2 && world.last.blockedCalls == 1 }
        let entered = Promise<Void>(), gate = DispatchSemaphore(value: 0)
        let busy = Task { await world.trust.busy(entered, gate) }
        await entered.wait()
        world.last.present(FakeKey.b)
        await world.untilSomethingWaitsForMachines()
        world.clock.advance(.milliseconds(30_010), wakeSleepers: false)
        gate.signal()
        await busy.value
        #expect(await query.value == .dropped)
        #expect(world.last.decisions.isEmpty && world.last.openCalls == 0)
        #expect(await world.pins() == nil)
    }

    /// The end becomes known at each of the places that look for it before the first Seed's question.
    @Test(arguments: 1...3) func anEndBeforeTheFirstSeedIsShownAsksNobody(_ place: Int) async throws {
        let world = World(), ui = TestUI(), questions = Questions(), looks = Shared(0)
        func attempt() async throws -> LoginAttempt {
            LoginAttempt(try await world.trust.begin(for: World.seed, scene: ui.scene), rule: .seed(retry: false), ui: ui,
                         trust: world.trust, questions: questions, clock: world.clock.access, record: EndRecord())
        }
        let ended = try await attempt()
        await #expect(throws: AccessError.dropped) {
            try await ended.verify(FakeKey.b, over: { looks.withLock { $0 += 1; return $0 } < place ? nil : .dropped })
        }
        #expect(ui.asked.isEmpty)
        #expect(await world.pins(World.seed) == nil)
        // Nobody refused, so the next query asks at once.
        try await (try await attempt()).verify(FakeKey.b, over: { nil })
        #expect(ui.asked.count == 1)
    }

    /// The cancellation comes after Machines looked, or as the window is about to be asked. Whether it
    /// was a refusal depends only on whether somebody saw the question.
    @Test(arguments: 2...3) func aCancellationBeforeTheFirstSeedIsShownIsNotARefusal(_ place: Int) async throws {
        for _ in 0..<100 {
            let world = World(), ui = TestUI(), questions = Questions(), looks = Shared(0)
            func attempt() async throws -> LoginAttempt {
                LoginAttempt(try await world.trust.begin(for: World.seed, scene: ui.scene), rule: .seed(retry: false), ui: ui,
                             trust: world.trust, questions: questions, clock: world.clock.access, record: EndRecord())
            }
            let cancelled = try await attempt(), check = Shared<Task<Void, any Error>?>(nil)
            check.withLock { $0 = Task {
                try await cancelled.verify(FakeKey.b, over: {
                    let look = looks.withLock { $0 += 1; return $0 }
                    if look == place { check.withLock { $0 }!.cancel() }
                    return look < place || (look == place && place == 2) ? nil : .cancelled
                })
            } }
            await #expect(throws: AccessError.cancelled) { try await check.withLock { $0 }!.value }
            #expect(ui.asked.isEmpty)
            #expect(await world.pins(World.seed) == nil)
            // Nobody saw it, so nobody refused.
            try await (try await attempt()).verify(FakeKey.b, over: { nil })
            #expect(ui.asked.count == 1)
        }
    }

    /// Nothing but the cancellation tells of the end. Either the window is asked, and that was a refusal, or
    /// it is never asked.
    @Test func theFirstSeedIsNotShownOnceItCountsAsUnseen() async throws {
        for _ in 0..<100 {
            let world = World(), ui = TestUI { false }, next = TestUI(), questions = Questions(), looks = Shared(0)
            func attempt(_ ui: TestUI) async throws -> LoginAttempt {
                LoginAttempt(try await world.trust.begin(for: World.seed, scene: ui.scene), rule: .seed(retry: false), ui: ui,
                             trust: world.trust, questions: questions, clock: world.clock.access, record: EndRecord())
            }
            let cancelled = try await attempt(ui), check = Shared<Task<Void, any Error>?>(nil)
            check.withLock { $0 = Task {
                try await cancelled.verify(FakeKey.b, over: {
                    if looks.withLock({ $0 += 1; return $0 }) == 2 { check.withLock { $0 }!.cancel() }
                    return nil
                })
            } }
            await #expect(throws: AccessError.declined) { try await check.withLock { $0 }!.value }
            // The task that would ask looks once more, whoever was first.
            await until { looks.withLock { $0 } >= 3 }
            let again = try await attempt(next)
            do throws(AccessError) { try await again.verify(FakeKey.b, over: { nil }) } catch {
                #expect(error == .trust(.retryRequired))
                // A refusal means that the window is asked, even if it has yet to hear of it.
                await until { !ui.asked.isEmpty }
            }
            #expect(ui.asked.count + next.asked.count == 1)
        }
    }

    /// The other side of it: a question that somebody saw and left asks for a new request.
    @Test func aCancellationWithTheFirstSeedShownIsARefusal() async throws {
        let world = World(), open = Tap().ui, next = TestUI()
        world.answers([:])
        let query = Task { try await world.ask("seed", open) }
        await until { !open.asked.isEmpty }
        query.cancel()
        await #expect(throws: AccessError.cancelled) { try await query.value }
        await #expect(throws: AccessError.trust(.retryRequired)) { try await world.ask("seed", next) }
        #expect(next.asked.isEmpty)
        try await world.ask("seed", retry: true, next)
        #expect(next.asked.count == 1)
    }

    /// The window that asks is already over, and the others still point to it.
    @Test(arguments: [false, true]) func nothingHappensWhileTheOthersPointToAWindowThatIsOver(_ tapped: Bool) async throws {
        let world = World(), writes = Shared(0), taps = [Promise<Bool>(), Promise<Bool>(), Promise<Bool>()]
        world.storage.writing.withLock { $0 = { writes.withLock { $0 += 1 } } }
        // They answer even when the question was taken back.
        let windows = taps.map { tap in TestUI { await tap.wait() } }
        var logins: [Task<AccessError?, Never>] = [], connections: [FakeConnection] = []
        for (index, window) in windows.enumerated() {
            logins.append(world.start(World.desk, .session, window))
            await until { index == 0 ? !window.asked.isEmpty : window.stages.contains(.decidingElsewhere(scene: windows[0].scene)) }
            connections.append(world.last)
        }
        // The one that ends is the one asked, or the next in line, which becomes the one that asks.
        let over = tapped ? 0 : 1, last = windows[2]
        await end(.drop, logins[over], connections[over])
        if tapped {
            taps[0].resolve(true)
            await until { !windows[1].asked.isEmpty || writes.withLock { $0 } > 0 }
            #expect(last.asked.isEmpty)
        } else {
            logins[0].cancel()
            await until { !last.asked.isEmpty || writes.withLock { $0 } > 0 }
            taps[0].resolve(true)
            #expect(await logins[0].value == .cancelled)
            #expect(windows[1].asked.isEmpty)
        }
        await until { world.checks.finished >= (tapped ? 1 : 2) }
        await world.checks.delivered()
        #expect(last.stages.suffix(2) == [.decidingElsewhere(scene: windows[0].scene), .decidingElsewhere(scene: windows[1].scene)])
        #expect(writes.withLock { $0 } == 0)
        #expect(await world.pins() == nil)
        #expect(connections.allSatisfy { $0.decisions.isEmpty })
        // Each wait takes one answer. A yes from the interval would outlive this no and be saved, however late.
        taps[tapped ? 1 : 2].resolve(false)
        for index in tapped ? [1, 2] : [2] { #expect(await logins[index].value == .declined) }
        connections[over].holdsEnd = false
        #expect(await logins[over].value == .dropped)
        #expect(connections.allSatisfy { $0.decisions.allSatisfy { !$0 } })
        #expect(writes.withLock { $0 } == 0)
        #expect(await world.pins() == nil)
        taps.forEach { $0.resolve(false) }
    }

    /// The limit runs out after the check of the address and before its dial has a thread.
    @Test func aDialThatWaitsPastTheLimitNeverBegins() async {
        struct Slow: SSHDialer {
            let transport: FakeTransport, clock: TestNetworkClock
            func connection(to literal: String, forwardPort: UInt16) throws(SSHCode) -> any SSHConnection {
                clock.advance(.seconds(31), wakeSleepers: false)
                return try transport.connection(to: literal, forwardPort: forwardPort)
            }
        }
        let world = World(), dialled = Shared(0)
        world.transport.script.dial = { _ in
            dialled.withLock { $0 += 1 }
            return .connects
        }
        let access = SSHAccess(trust: world.trust, resolver: world.resolver, dialer: Slow(transport: world.transport, clock: world.clock),
                               networks: { nil }, clock: world.clock.access)
        await #expect(throws: AccessError.unreachable) {
            _ = try await access.connect(world.row(), purpose: .session, ui: TestUI())
        }
        #expect(world.transport.connections.count == 1 && dialled.withLock { $0 } == 0)
        #expect(world.last.released)
    }

    /// The limit runs out while the request for a channel waits for its thread.
    @Test func aChannelThatWaitsPastTheLimitNeverOpens() async throws {
        let world = World(), record = EndRecord(), queue = DispatchQueue(label: "test.channel")
        var purpose = LoginPurpose.session
        purpose.ending = record
        let link = try await world.connect(World.desk, purpose)
        record.setLimit(.seconds(1), now: world.clock.access.now) { .deadline }
        queue.suspend()
        let queued = Promise<Void>()
        let opening = Task {
            await Submission.$queued.withValue({ _ in queued.resolve(()) }) {
                await link.core.call(on: queue) { connection throws(SSHCode) in try connection.run([1]) }
            }
        }
        await queued.wait()
        world.clock.advance(.seconds(1), wakeSleepers: false)
        queue.resume()
        guard case .failure(.link(.cancelled)) = await opening.value else {
            Issue.record("The channel opened")
            return
        }
        #expect(world.last.openCalls == 0 && record.cause == .deadline)
        await link.close()
    }

    @Test func noOtherAddressIsDialledAfterTheLimit() async {
        let world = World()
        world.resolver["desk"] = [World.deskAddress, World.otherAddress]
        world.transport.script.dial = { [clock = world.clock] _ in
            clock.advance(.seconds(31), wakeSleepers: false)
            return .fails
        }
        #expect(await world.cause() == .unreachable)
        #expect(world.transport.connections.count == 1)
    }

    /// The last dial of a Remote screen runs out of its 15 seconds. It was lost in 2 of 500.
    @Test func anExpiredDialIsTheCauseBeforeItCloses() async {
        for _ in 0..<100 {
            let world = World(), record = EndRecord(), seen = Shared<[EndRecord.Cause?]>([])
            world.transport.script.dial = { _ in .hangs }
            world.transport.script.closing = { _ in seen.withLock { $0.append(record.cause) } }
            let purpose = LoginPurpose.remoteScreen(port: LoopbackPort(5900)!, ending: record, approvalWait: { _ in })
            let login = world.start(World.desk, purpose)
            await until { world.transport.connections.first?.blockedCalls == 1 && world.clock.waits.contains(.seconds(15)) }
            world.clock.advance(.seconds(15))
            await until { world.last.closeCalls > 0 }
            login.cancel()
            #expect(await login.value == .unreachable)
            #expect(seen.withLock { $0 } == [.access(.unreachable)])
        }
    }

    /// The limit of the whole visit belongs to the route, whose alarm is late.
    @Test(arguments: [false, true]) func aLateLimitOfTheRouteAcceptsNoKeyAndLogsNobodyIn(_ accepted: Bool) async {
        let world = World(), record = EndRecord()
        #expect(await world.cause() == nil)
        record.setLimit(.seconds(30), now: world.clock.access.now) { .deadline }
        let late = { @Sendable [clock = world.clock] in clock.advance(.seconds(31), wakeSleepers: false) }
        world.transport.script.login = { connection in
            if !accepted { late() }
            connection.present(FakeKey.a)
        }
        world.transport.script.trusted = { connection in
            late()
            connection.emit(.loggedIn)
        }
        let purpose = LoginPurpose.remoteScreen(port: LoopbackPort(5900)!, ending: record, approvalWait: { _ in })
        #expect(await world.cause(World.desk, purpose) == .cancelled)
        #expect(record.cause == .deadline)
        #expect(world.last.decisions == (accepted ? [true] : []))
        #expect(world.last.openCalls == 0)
    }

    /// The news to the window also looks at the clock. With a window that is stuck, only the check
    /// before the answer does.
    @Test func aLateLimitNeedsNoNewsToTheWindow() async {
        let world = World(), record = EndRecord(), ui = SlowUI()
        #expect(await world.cause() == nil)
        record.setLimit(.seconds(30), now: world.clock.access.now) { .deadline }
        world.transport.script.login = { [clock = world.clock] connection in
            clock.advance(.seconds(31), wakeSleepers: false)
            connection.present(FakeKey.a)
        }
        let purpose = LoginPurpose.remoteScreen(port: LoopbackPort(5900)!, ending: record, approvalWait: { _ in })
        await #expect(throws: AccessError.cancelled) {
            _ = try await world.access.connect(world.row(), purpose: purpose, ui: ui)
        }
        ui.release()
        #expect(record.cause == .deadline && world.last.decisions.isEmpty)
    }

    /// Nor does it start SSH after a dial that took too long.
    @Test func aLateLimitStartsNoLogin() async {
        let world = World(), record = EndRecord()
        record.setLimit(.seconds(10), now: world.clock.access.now) { .deadline }
        world.transport.script.dial = { [clock = world.clock] _ in
            clock.advance(.seconds(11), wakeSleepers: false)
            return .connects
        }
        let purpose = LoginPurpose.remoteScreen(port: LoopbackPort(5900)!, ending: record, approvalWait: { _ in })
        #expect(await world.cause(World.desk, purpose) == .cancelled)
        #expect(record.cause == .deadline && world.last.loginUsers.isEmpty)
    }
}

private extension TrustStore {
    func busy(_ entered: Promise<Void>, _ gate: DispatchSemaphore) {
        entered.resolve(())
        _ = gate.wait(timeout: .now() + 10)
    }

    nonisolated var observers: Int { TrustObservation.count(for: self) }

    /// Runs `before` and then the removal in one turn of the store.
    func removing(_ attempt: TrustAttempt, after before: @Sendable () -> Void) async -> TrustError? {
        before()
        do throws(TrustError) { try invalidateForRemoval(attempt) } catch { return error }
        return nil
    }
}
