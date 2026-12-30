import Observation
import Synchronization
@testable import RemoteControl
@_spi(Control) @testable import RemoteScreen
import Testing

// Only the fake link and the construction of the attempt need test access.
private actor Server: RFBLink {
    let loss: LinkLoss? = nil
    private var bytes: [UInt8] = {
        var data = Array("RFB 003.008\n".utf8)
        data += [1, 2] + Array(0...15) + [0, 0, 0, 0]
        data += [0, 4, 0, 3, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0, 0, 0, 0, 0]
        return data
    }()
    private var reader: CheckedContinuation<Void, Never>?
    private var writer: CheckedContinuation<Void, Never>?
    private var blockAfter: Int?
    private let delay: Duration

    init(delay: Duration = .zero, blockAfter: Int = 0) {
        self.delay = delay
        self.blockAfter = blockAfter
    }
    private var change: CheckedContinuation<Void, Never>?
    private(set) var closed = 0
    private(set) var packets: [[UInt8]] = []

    func read(upTo limit: Int) async throws -> [UInt8] {
        if bytes.isEmpty && closed == 0 { await withCheckedContinuation { reader = $0 } }
        let result = Array(bytes.prefix(limit))
        bytes.removeFirst(result.count)
        return result
    }

    func writeResponse(_ response: AuthenticationResponse) async throws {
        try response.withBytes { _ in }
    }

    func write(_ message: [UInt8]) async throws {
        guard message.first == 4 || message.first == 5 else { return }
        if let blockAfter, packets.count >= blockAfter, closed == 0 {
            await withCheckedContinuation { writer = $0; signal() }
        }
        if delay > .zero { try await Task.sleep(for: delay) }
        guard closed == 0 else { throw ScreenEnd.dropped }
        packets.append(message)
        signal()
    }

    private func signal() {
        change?.resume()
        change = nil
    }

    func waitForBlockedWriter() async {
        while writer == nil && closed == 0 { await withCheckedContinuation { change = $0 } }
    }

    func unblock() {
        blockAfter = nil
        writer?.resume()
        writer = nil
    }

    func close() {
        closed += 1
        reader?.resume()
        reader = nil
        unblock()
        signal()
    }

    func waitForReleaseAtFinish() async {
        while !packets.contains([5, 0, 0, 3, 0, 1]) && closed == 0 {
            await withCheckedContinuation { change = $0 }
        }
    }

    func waitForPackets(_ count: Int) async {
        while packets.count < count && closed == 0 { await withCheckedContinuation { change = $0 } }
    }
}

extension RemoteControl {
    convenience init(viewport: Viewport) {
        self.init(screen: RemoteScreen(link: Server()), viewport: viewport)
    }
}

private func attempt(_ server: Server) async throws -> (RemoteScreen, Task<Void, Never>) {
    let screen = RemoteScreen(link: server)
    let run = Task { await screen.start() }
    try #require(await screen.next() == .passwordRequired)
    var units: [UInt16] = [65]
    await screen.submit(SecretBuffer(&units))
    try #require(await screen.next() == .connected(width: 4, height: 3))
    return (screen, run)
}

private let start = Point(0, 100)
private let finish = Point(350, 100)

@Test(.timeLimit(.minutes(1))) func blockedWriterKeepsTransitions() async throws {
    let server = Server()
    let (screen, run) = try await attempt(server)
    let c = RemoteControl(screen: screen, viewport: fitted(4, 3, 400, 300))
    await c.handle(.scroll(1, at: start)).send()
    await server.waitForBlockedWriter()
    await c.handle(.down(1, start)).send()
    for i in 0..<1000 {
        await c.handle(.move(1, Point(Double(i % 4) * 100 + 50, 100))).send()
    }
    await c.handle(.edit(.commit(String(repeating: "A", count: 126)))).send()
    await c.handle(.up(1, finish)).send()
    // One wheel release, press, coalesced move, 252 key events, button release.
    #expect(await server.closed == 0)
    await server.unblock()
    await server.waitForPackets(257)
    await c.handle(.background).send()
    await c.handle(.background).send()
    await c.handle(.edit(.commit("B"))).send()
    #expect(await screen.next() == .closed(.background))
    #expect(await screen.next() == nil)
    await run.value
    var expected: [[UInt8]] = [[5, 16, 0, 0, 0, 1], [5, 0, 0, 0, 0, 1], [5, 1, 0, 0, 0, 1], [5, 1, 0, 3, 0, 1]]
    for _ in 0..<126 { expected += [[4, 1, 0, 0, 0, 0, 0, 65], [4, 0, 0, 0, 0, 0, 0, 65]] }
    expected.append([5, 0, 0, 3, 0, 1])
    #expect(await server.packets == expected)
    #expect(await server.closed == 1)
}

@Test(.timeLimit(.minutes(1))) func overflowOrLossIsExplicit() async throws {
    for loss in [true, false] {
        let server = Server()
        let (screen, run) = try await attempt(server)
        let c = RemoteControl(screen: screen, viewport: fitted(4, 3, 400, 300))
        await c.handle(.scroll(1)).send()
        await server.waitForBlockedWriter()
        await c.handle(.scroll(127)).send()
        if loss { await screen.linkLost(.routeLost) }
        // Exercise the original non-waiting API explicitly. Control now waits for room.
        for input in c.handle(.scroll(1)).inputs { await screen.send(input) }
        #expect(await screen.next() == .closed(loss ? .routeLost : .inputOverflow))
        await c.handle(.closed).send()
        await c.handle(.edit(.commit("A"))).send()
        await run.value
        #expect(await server.closed == 1)
        #expect(await server.packets.isEmpty)
    }
}

@Test(.timeLimit(.minutes(1))) func lateResultStaysWithItsAttempt() async throws {
    let first = Server(), second = Server()
    let (a, runA) = try await attempt(first)
    let old = RemoteControl(screen: a, viewport: fitted(4, 3, 400, 300))
    let pending = old.handle(.edit(.commit("A")))
    await old.handle(.leave).send()
    #expect(await a.next() == .closed(.closedByOwner))
    await runA.value

    let (b, runB) = try await attempt(second)
    let fresh = RemoteControl(screen: b, viewport: fitted(4, 3, 400, 300))
    await second.unblock()
    await pending.send()
    await old.handle(.edit(.commit("B"))).send()
    await old.handle(.background).send()
    await fresh.handle(.edit(.commit("C"))).send()
    await second.waitForPackets(2)
    await fresh.handle(.leave).send()
    await runB.value
    #expect(await first.packets.isEmpty)
    #expect(await second.packets == [[4, 1, 0, 0, 0, 0, 0, 67], [4, 0, 0, 0, 0, 0, 0, 67]])
}

private func textPackets(_ text: String) -> [[UInt8]] {
    text.utf8.flatMap { code -> [[UInt8]] in
        [[4, 1, 0, 0, 0, 0, 0, code], [4, 0, 0, 0, 0, 0, 0, code]]
    }
}

@Test(.timeLimit(.minutes(1))) func slowWriterReceivesCompleteCommits() async throws {
    let server = Server(delay: .microseconds(200))
    let (screen, run) = try await attempt(server)
    let c = RemoteControl(screen: screen, viewport: fitted(4, 3, 400, 300))
    await server.unblock()
    let first = String(repeating: "abcde", count: 30)
    let second = String(repeating: "0123456789", count: 100)
    for text in [first, second, first] {
        await c.handle(.edit(.commit(text))).send()
    }
    let expected = textPackets(first + second + first)
    await server.waitForPackets(expected.count)
    #expect(await server.closed == 0)
    #expect(await server.packets == expected)
    await c.handle(.leave).send()
    #expect(await screen.next() == .closed(.closedByOwner))
    await run.value
}

@Test(.timeLimit(.minutes(1))) func laterInputFollowsDictation() async throws {
    let server = Server()
    let (screen, run) = try await attempt(server)
    let c = RemoteControl(screen: screen, viewport: fitted(4, 3, 400, 300))
    let text = String(repeating: "abcdefghij", count: 100)
    let dictation = c.handle(.edit(.commit(text)))
    let sending = Task { await dictation.send() }
    await server.waitForBlockedWriter()
    let later = [c.handle(.edit(.control(.enter))), c.handle(.down(1, start)), c.handle(.up(1, start)),
                 c.handle(.down(2, start)), c.handle(.move(2, finish)), c.handle(.up(2, finish))]
    let follow = Task { for event in later { await event.send() } }
    await server.unblock()
    await sending.value
    await follow.value
    let expected = textPackets(text) + [
        [4, 1, 0, 0, 0, 0, 255, 13], [4, 0, 0, 0, 0, 0, 255, 13],
        [5, 1, 0, 0, 0, 1], [5, 0, 0, 0, 0, 1],
        [5, 1, 0, 0, 0, 1], [5, 0, 0, 3, 0, 1],
    ]
    await server.waitForReleaseAtFinish()
    // Only the intermediate move may be evicted to make room for a transition.
    let packets = await server.packets.filter { $0 != [5, 1, 0, 3, 0, 1] }
    #expect(packets == expected)
    await c.handle(.leave).send()
    await run.value
}

@Test(.timeLimit(.minutes(1))) func wheelBurstUsesSameAdmission() async throws {
    let server = Server(delay: .microseconds(100))
    let (screen, run) = try await attempt(server)
    let c = RemoteControl(screen: screen, viewport: fitted(4, 3, 400, 300))
    await server.unblock()
    await c.handle(.scroll(-300, at: finish)).send()
    await server.waitForPackets(600)
    let pair: [[UInt8]] = [[5, 8, 0, 3, 0, 1], [5, 0, 0, 3, 0, 1]]
    #expect(await server.packets == Array(repeating: pair, count: 300).flatMap { $0 })
    #expect(await server.closed == 0)
    await c.handle(.leave).send()
    await run.value
}

@Test(.timeLimit(.minutes(1))) func interruptedDictationDropsRemainder() async throws {
    for reason in [ScreenEnd.background, .closedByOwner, .routeLost, .cancelled] {
        let server = Server(blockAfter: 2)
        let (screen, run) = try await attempt(server)
        let c = RemoteControl(screen: screen, viewport: fitted(4, 3, 400, 300))
        await c.handle(.down(1, start)).send()
        await c.handle(.move(1, finish)).send()
        await server.waitForPackets(2)
        let dictation = c.handle(.edit(.commit(String(repeating: "A", count: 1000))))
        let sending = Task { await dictation.send() }
        await server.waitForBlockedWriter()
        switch reason {
        case .background: await c.handle(.background).send()
        case .closedByOwner: await c.handle(.leave).send()
        case .routeLost: await screen.linkLost(.routeLost)
        default: sending.cancel()
        }
        await sending.value
        await run.value
        #expect(await screen.next() == .closed(reason))
        #expect(await screen.next() == nil)
        await c.handle(.leave).send()
        #expect(await server.closed == 1)
        #expect(await server.packets == [[5, 1, 0, 0, 0, 1], [5, 1, 0, 3, 0, 1]])
    }
}

private func releaseOnFailure(_ screen: RemoteScreen) -> Task<Void, Error> {
    Task {
        try await Task.sleep(for: .seconds(5))
        Issue.record("Visit did not make progress")
        await screen.close()
    }
}

@MainActor
@Test(.timeLimit(.minutes(1))) func rotationKeepsAttemptSendingAndCallbacksResponsive() async throws {
    let server = Server()
    let (screen, run) = try await attempt(server)
    let fallback = releaseOnFailure(screen)
    defer { fallback.cancel() }
    let visit = ControlAttempt(screen: screen, viewport: fitted(4, 3, 400, 300))
    let text = String(repeating: "abcde", count: 100)
    let scene = Task { await screen.next() }
    let callbacks = AsyncStream<Void>.makeStream()
    let view = Task {
        visit.handle(.edit(.commit(text)))
        for await _ in callbacks.stream {}
    }
    await server.waitForBlockedWriter()
    view.cancel()
    await view.value
    let replacement = Task {
        #expect(visit.hasPendingInput)
        visit.handle(.edit(.action, at: 10))
        visit.handle(.resize(width: 300, height: 400))
    }
    await replacement.value
    visit.handle(.zoom(by: 2))
    visit.handle(.resize(width: 300, height: 150))
    #expect(visit.viewport.height == 150 && visit.viewport.scale == 100)
    visit.handle(.edit(.keyDown(.enter), at: 25))
    visit.handle(.edit(.commit("z")))
    await server.unblock()
    let enter: [[UInt8]] = [[4, 1, 0, 0, 0, 0, 255, 13], [4, 0, 0, 0, 0, 0, 255, 13]]
    let expected = textPackets(text) + enter + textPackets("z")
    await server.waitForPackets(expected.count)
    try await waitForAdmission(visit)
    #expect(!visit.lastInputMayNotHaveReachedMachine)
    visit.handle(.leave)
    await run.value
    #expect(await scene.value == .closed(.closedByOwner))
    #expect(await server.packets == expected)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func focusDuringAdmissionReleasesEverything() async throws {
    for stop in [ControlEvent.inactive, .focusLost] {
        let server = Server(blockAfter: 2)
        let (screen, run) = try await attempt(server)
        let fallback = releaseOnFailure(screen)
        defer { fallback.cancel() }
        let visit = ControlAttempt(screen: screen, viewport: fitted(4, 3, 400, 300))
        visit.handle(.down(1, start))
        visit.handle(.move(1, finish))
        await server.waitForPackets(2)
        let text = String(repeating: "x", count: 200)
        visit.handle(.edit(.commit(text)))
        await server.waitForBlockedWriter()
        visit.handle(.edit(.keyDown(.left)))
        visit.handle(.edit(.compose("q")))
        visit.handle(stop)
        #expect(visit.hasPendingInput && !visit.lastInputMayNotHaveReachedMachine)
        #expect(await server.closed == 0)
        if case .inactive = stop { visit.handle(.edit(.commit("ignored"))) }
        visit.handle(.active)
        visit.handle(.edit(.finish))
        visit.handle(.up(1, start))
        visit.handle(.edit(.commit("z")))
        let drag: [[UInt8]] = [[5, 1, 0, 0, 0, 1], [5, 1, 0, 3, 0, 1]]
        let release: [[UInt8]] = [[4, 1, 0, 0, 0, 0, 255, 81], [4, 0, 0, 0, 0, 0, 255, 81],
                                  [5, 0, 0, 3, 0, 1]]
        let expected = drag + textPackets(text) + release + textPackets("z")
        await server.unblock()
        await server.waitForPackets(expected.count)
        visit.handle(.leave)
        await run.value
        #expect(await server.packets == expected)
        #expect(await server.closed == 1)
    }
}

@MainActor
@Test(.timeLimit(.minutes(1))) func cancellingAttemptSenderEndsWithoutRetry() async throws {
    let server = Server()
    let (screen, run) = try await attempt(server)
    let fallback = releaseOnFailure(screen)
    defer { fallback.cancel() }
    let visit = ControlAttempt(screen: screen, viewport: fitted(4, 3, 400, 300))
    visit.handle(.edit(.commit(String(repeating: "x", count: 200))))
    await server.waitForBlockedWriter()
    visit.cancelSending()
    #expect(await screen.next() == .closed(.cancelled))
    #expect(!ScreenEnd.cancelled.canRetry)
    await run.value
    #expect(await server.closed == 1)
    #expect(await server.packets.isEmpty)
}

@MainActor
private func waitForAdmission(_ visit: ControlAttempt) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while visit.hasPendingInput {
        try #require(ContinuousClock.now < deadline)
        await Task.yield()
    }
}

@MainActor
@Test func prematureInputCannotDisableExit() async throws {
    for cancel in [true, false] {
        let server = Server()
        let screen = RemoteScreen(link: server)
        let run = Task { await screen.start() }
        try #require(await screen.next() == .passwordRequired)
        let fallback = releaseOnFailure(screen)
        defer { fallback.cancel() }
        let visit = ControlAttempt(screen: screen, viewport: fitted())
        expectRedaction(screen)
        let changed = Signal()
        withObservationTracking {
            _ = visit.lastInputMayNotHaveReachedMachine
        } onChange: { changed.fire() }
        visit.handle(.edit(.commit("x")))
        try await waitForAdmission(visit)
        #expect(changed.fired)
        #expect(visit.lastInputMayNotHaveReachedMachine)
        if cancel { visit.cancelSending() } else { visit.handle(.leave) }
        #expect(await screen.next() == .closed(cancel ? .cancelled : .closedByOwner))
        await run.value
    }
}

@MainActor
@Test func exitWithBlockedDictation() async throws {
    for reason in [ScreenEnd.background, .closedByOwner, .routeLost, .cancelled] {
        for blocked in [false, true] {
            let server = Server()
            let (screen, run) = try await attempt(server)
            let fallback = releaseOnFailure(screen)
            defer { fallback.cancel() }
            let visit = ControlAttempt(screen: screen, viewport: fitted())
            #expect(!visit.hasPendingInput && !visit.lastInputMayNotHaveReachedMachine)
            visit.handle(.edit(.commit(String(repeating: "private", count: 100))))
            if blocked { await server.waitForBlockedWriter() }
            #expect(visit.hasPendingInput && !visit.lastInputMayNotHaveReachedMachine)
            #expect(String(describing: visit) == "<redacted>")
            #expect(String(reflecting: visit) == "<redacted>")
            #expect(Mirror(reflecting: visit).children.isEmpty)
            switch reason {
            case .closedByOwner: visit.handle(.leave)
            case .background: visit.handle(.background)
            case .routeLost: await screen.linkLost(.routeLost)
            default: visit.cancelSending()
            }
            #expect(await screen.next() == .closed(reason))
            visit.handle(.closed)
            await run.value
            #expect(!visit.hasPendingInput && visit.lastInputMayNotHaveReachedMachine)
            #expect(await server.closed == 1)
            #expect(await server.packets.isEmpty)
        }
    }
}

private func expectRedaction(_ screen: RemoteScreen) {
    var output = ""
    dump(screen, to: &output)
    let safe = output == "- <redacted> #0\n"
    #expect(safe)
    #expect(Mirror(reflecting: screen).children.isEmpty)
    #expect(String(describing: screen) == "<redacted>")
    #expect(String(reflecting: screen) == "<redacted>")
}

@MainActor
@Test func admittedTextStillAtRisk() async throws {
    let server = Server()
    let (screen, run) = try await attempt(server)
    let fallback = releaseOnFailure(screen)
    defer { fallback.cancel() }
    let visit = ControlAttempt(screen: screen, viewport: fitted())
    visit.handle(.edit(.commit(String(repeating: "q", count: 100))))
    await server.waitForBlockedWriter()
    try await waitForAdmission(visit)
    expectRedaction(screen)
    visit.handle(.leave)
    await run.value
    #expect(visit.lastInputMayNotHaveReachedMachine)
    #expect(await server.packets.isEmpty)
}

private final class Signal: Sendable {
    private let value = Atomic<Bool>(false)
    func fire() { value.store(true, ordering: .relaxed) }
    var fired: Bool { value.load(ordering: .relaxed) }
}

@MainActor
@Test func viewportNotifiesOnZoom() {
    let visit = ControlAttempt(screen: RemoteScreen(link: Server()), viewport: fitted())
    let scale = visit.viewport.scale
    let change = Signal()
    withObservationTracking {
        _ = visit.viewport
    } onChange: { change.fire() }
    visit.handle(.zoom(by: 2))
    #expect(visit.viewport.scale == scale * 2)
    #expect(change.fired)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func blockedKeyReleaseStillAtRisk() async throws {
    let server = Server(blockAfter: 1)
    let (screen, run) = try await attempt(server)
    let visit = ControlAttempt(screen: screen, viewport: fitted())
    visit.handle(.edit(.commit("a")))
    await server.waitForBlockedWriter()
    try await waitForAdmission(visit)
    visit.handle(.leave)
    await run.value
    #expect(visit.lastInputMayNotHaveReachedMachine)
    #expect(await server.packets == Array(textPackets("a").prefix(1)))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func writtenDragLeavesNoPendingTransition() async throws {
    let server = Server()
    let (screen, run) = try await attempt(server)
    let visit = ControlAttempt(screen: screen, viewport: fitted(4, 3, 400, 300))
    visit.handle(.down(1, start))
    visit.handle(.move(1, finish))
    await server.unblock()
    await server.waitForPackets(2)
    try await waitForAdmission(visit)
    #expect(await server.packets == [[5, 1, 0, 0, 0, 1], [5, 1, 0, 3, 0, 1]])
    visit.handle(.leave)
    await run.value
    #expect(!visit.lastInputMayNotHaveReachedMachine)
}

@MainActor
@Test func pendingNotifiesBothEdges() async throws {
    let server = Server()
    let (screen, run) = try await attempt(server)
    let fallback = releaseOnFailure(screen)
    defer { fallback.cancel() }
    let visit = ControlAttempt(screen: screen, viewport: fitted())
    let rise = Signal(), fall = Signal()
    withObservationTracking {
        _ = visit.hasPendingInput
    } onChange: { rise.fire() }
    visit.handle(.edit(.commit(String(repeating: "a", count: 150))))
    await server.waitForBlockedWriter()
    #expect(rise.fired && visit.hasPendingInput)
    withObservationTracking {
        _ = visit.hasPendingInput
    } onChange: { fall.fire() }
    await server.unblock()
    try await waitForAdmission(visit)
    #expect(fall.fired && !visit.hasPendingInput)
    visit.handle(.leave)
    await run.value
}

// Hold the admission reply while the engine and the view keep making progress.
@MainActor
private final class HeldReply {
    private let gate = AsyncStream<Void>.makeStream()
    private(set) var result: Bool?

    func control(_ screen: RemoteScreen) -> ControlAttempt {
        ControlAttempt(screen: screen, viewport: fitted()) { batch, progress in
            let accepted = await screen.admit(batch, tracking: progress)
            self.result = accepted
            for await _ in self.gate.stream {}
            return accepted
        }
    }

    func release() { gate.continuation.finish() }
}

@MainActor
@Test func writtenBeforeAdmissionReply() async throws {
    let server = Server(blockAfter: 2)
    let (screen, run) = try await attempt(server)
    let fallback = releaseOnFailure(screen)
    defer { fallback.cancel() }
    let reply = HeldReply()
    defer { reply.release() }
    let visit = reply.control(screen)
    visit.handle(.edit(.commit("a")))
    await server.waitForPackets(2)
    // The writer cannot start another packet until both key writes have returned.
    await screen.send(.pointer(x: 0, y: 0, buttons: 0))
    await server.waitForBlockedWriter()
    #expect(visit.hasPendingInput)
    visit.handle(.leave)
    await run.value
    #expect(!visit.lastInputMayNotHaveReachedMachine)
    #expect(await server.packets == textPackets("a"))
}

@MainActor
@Test func rejectedTailNeverReachesMachine() async throws {
    let server = Server()
    let screen = RemoteScreen(link: server)
    let run = Task { await screen.start() }
    let fallback = releaseOnFailure(screen)
    defer { fallback.cancel() }
    try #require(await screen.next() == .passwordRequired)
    let reply = HeldReply()
    defer { reply.release() }
    let visit = reply.control(screen)
    visit.handle(.edit(.commit("x")))
    while reply.result == nil {
        try #require(await server.closed == 0)
        await Task.yield()
    }
    try #require(reply.result == false)
    visit.handle(.edit(.commit("y")))
    reply.release()
    try await waitForAdmission(visit)
    var units: [UInt16] = [65]
    await screen.submit(SecretBuffer(&units))
    try #require(await screen.next() == .connected(width: 4, height: 3))
    await server.unblock()
    visit.handle(.edit(.commit("z")))
    await server.waitForPackets(2)
    visit.handle(.leave)
    await run.value
    #expect(await server.packets == textPackets("z"))
    #expect(visit.lastInputMayNotHaveReachedMachine)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func endingOnlyOffersCharactersWithoutACompletedPress() async throws {
    let server = Server(blockAfter: 3)
    let (screen, run) = try await attempt(server)
    let fallback = releaseOnFailure(screen)
    defer { fallback.cancel() }
    let visit = ControlAttempt(screen: screen, viewport: fitted())
    visit.handle(.edit(.commit("abc")))
    await server.waitForBlockedWriter()
    visit.handle(.leave)
    #expect(await screen.next() == .closed(.closedByOwner))
    await run.value
    #expect(visit.recoverableText() == "c")
    #expect(visit.lastInputMayNotHaveReachedMachine)
    #expect(await server.packets == Array(textPackets("ab").prefix(3)))
}

@MainActor
@Test(.timeLimit(.minutes(1))) func recoverableTextFollowsWritesAndEditsAcrossBatches() async throws {
    let server = Server(blockAfter: 2)
    let (screen, run) = try await attempt(server)
    let fallback = releaseOnFailure(screen)
    defer { fallback.cancel() }
    let visit = ControlAttempt(screen: screen, viewport: fitted())
    visit.handle(.edit(.commit("abc")))
    await server.waitForBlockedWriter()
    visit.handle(.edit(.control(.enter)))
    visit.handle(.edit(.commit("def")))
    visit.handle(.edit(.control(.left)))
    visit.handle(.edit(.control(.backspace)))
    visit.handle(.edit(.compose("g")))
    visit.handle(.focusLost)
    #expect(visit.notice == .discardedComposition)
    let matches = visit.recoverableText() == "bc\ndeg"
    #expect(matches)
    #expect(!String(reflecting: visit).contains("bc\ndeg"))
    visit.handle(.edit(.control(.escape)))
    #expect(visit.notice == nil)
    visit.handle(.leave)
    await run.value
    let delivered = visit.takeRecoveredText()
    #expect(delivered == "bc\ndeg")
    #expect(visit.recoverableText().isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(1))) func pendingArrowsLeaveAWarningWithoutTextToCopy() async throws {
    let server = Server()
    let (screen, run) = try await attempt(server)
    let fallback = releaseOnFailure(screen)
    defer { fallback.cancel() }
    let visit = ControlAttempt(screen: screen, viewport: fitted())
    visit.handle(.edit(.control(.right)))
    visit.handle(.edit(.control(.down)))
    await server.waitForBlockedWriter()
    visit.handle(.leave)
    await run.value
    #expect(visit.lastInputMayNotHaveReachedMachine)
    #expect(visit.recoverableText().isEmpty)
}
