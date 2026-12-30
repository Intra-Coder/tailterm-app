import Testing
@testable import Shell
@testable import TerminalInput

@MainActor @Test func sessionReaderStopsAtFirstEnd() async {
    let f = await Fixture()
    let copy = Array((e + "]52;c;b2s=\u{7}").utf8)
    #expect(await f.session.offer(.stdout(copy)))
    #expect(await f.session.offer(.stderr(Array("last".utf8))))
    await f.session.end(.remoteExit(7))

    // Cancellation stops only the reading. The next reader still gets the
    // pending copy, final output and end, even if the Session is now closed.
    let stopped = Task { await f.input.read { _, _ in Issue.record("cancelled reader consumed a copy") } }
    stopped.cancel()
    #expect(await stopped.value == nil)

    var copies: [String] = []
    var reasons: [EndReason] = []
    for _ in 0..<2 {
        if let reason = await f.input.read(onCopy: { text, _ in copies.append(text) }) {
            reasons.append(reason)
        }
    }
    #expect(copies == ["ok"])
    #expect(f.screen.received == Array("last".utf8))
    #expect(reasons == [.remoteExit(7)])
    // The Shell still reports the reason to a later reader.
    #expect(await f.session.next() == .ended(.remoteExit(7)))
}

/// A second reading comes when the first already has an event and did not apply it yet. It steps
/// aside, so nothing overtakes that event.
@MainActor @Test func aSecondReadingNeverOvertakes() async {
    let session = Handover()
    let screen = MemoryScreen()
    let input = TerminalInput(session: session, screen: screen)
    session.during = { #expect(await input.read { _, _ in } == nil) }
    // Whoever takes over cancels and waits for the first one, and only then reads.
    #expect(await input.read { _, _ in } == .dropped)
    #expect(screen.received == Array("onetwo".utf8))
}

/// The cancellation comes when the event was already taken from the Session. It is applied.
@MainActor @Test func aDeliveredEventSurvivesTheCancellation() async {
    let session = Handover()
    let screen = MemoryScreen()
    let input = TerminalInput(session: session, screen: screen)
    session.during = { withUnsafeCurrentTask { $0?.cancel() } }
    await Task { _ = await input.read { _, _ in } }.value
    #expect(screen.received.starts(with: Array("one".utf8)))
}

/// The view hears of output even while it shows older rows, and can tell that it is new.
@MainActor @Test func outputReachesTheViewWhileReadingBack() async {
    let f = await Fixture()
    f.input.scroll(rows: 1)
    var buttons: [EndButton] = []
    f.input.changed = { [input = f.input] in buttons.append(input.button(space: 100)) }
    // Away from the app the window has no Lease, but the reading goes on.
    f.input.setLease(nil)
    f.screen.lines.append(Row("five"))
    f.program("x")
    #expect(buttons.last == .newOutput)
    #expect(f.input.back == 2)
}

@MainActor private final class Handover: Session {
    var during: (@MainActor () async -> Void)?
    var events: [SessionEvent] = [.output(Array("one".utf8)), .output(Array("two".utf8)), .ended(.dropped)]
    func nextTerminalDelivery() async -> TerminalDelivery? {
        await next().map(TerminalDelivery.event)
    }

    func next() async -> SessionEvent? {
        // The end stays, for a second reader that should not be here.
        let event = events.count > 1 ? events.removeFirst() : events[0]
        let hook = during
        during = nil
        await hook?()
        return event
    }
    func write(_ key: KeyStroke, lease: Lease) {}
    func resize(_ size: Grid, lease: Lease) {}
    func preparePaste(_ text: String, lease: Lease) -> PasteDecision { .ignored }
    func decide(_ request: PasteRequest, allow: Bool, lease: Lease) -> SafePaste? { nil }
    func paste(_ value: SafePaste, lease: Lease) {}
    func close() {}
}
