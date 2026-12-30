import Testing
@testable import Shell
@testable import TerminalInput

private let sixLines = "1\n2\n3\n4\n5\n6"

@MainActor @Test func virtualReturn() async {
    for bracketed in [false, true] {
        let f = await Fixture()
        for newline in ["\n", "\r", "\r\n"] {
            f.input.send(.text("ls"))
            f.input.send(.text(newline))
            #expect(await f.sent(bracketed: bracketed) == "ls\r")
            f.input.select(.line)
            f.input.send(.marked("ni"))
            f.input.send(.text(newline))
            #expect(f.input.selection == nil)
            #expect(await f.sent(bracketed: bracketed) == "ni\r")
            f.input.toggle(.alt)
            f.input.send(.text(newline, .control))
            #expect(await f.sent(bracketed: bracketed) == e + "[13;7u")
            f.program(e + "[20h")
            f.input.send(.text(newline))
            #expect(await f.sent(bracketed: bracketed) == "\r\n")
            f.program(e + "[20l")
        }
        f.input.send(.dictation("\n"))
        #expect(await f.sent(bracketed: bracketed) == (bracketed ? e + "[200~\r" + e + "[201~" : "\r"))
        f.input.send(.text("ls\n"))
        #expect(await f.sent(bracketed: bracketed) == (bracketed ? e + "[200~ls\r" + e + "[201~" : "ls\r"))
        f.input.send(.text(sixLines))
        #expect(await f.sent(bracketed: bracketed) == "")
        #expect(f.input.pending?.lineCount == 6)
    }
}

@MainActor @Test func resumePaste() async throws {
    for action in 0...3 {
        let f = await Fixture()
        let lease = try #require(f.input.lease)
        f.input.send(.paste(.menu, sixLines))
        await f.input.drain()
        let stale = try #require(f.input.pending)
        f.input.toggle([.control, .alt])
        f.input.send(.marked("old"))
        if action == 1 { f.input.send(.lostFocus) }
        if action == 2 { f.input.send(.answer(stale, true)) }
        f.input.setLease(nil)
        if action != 3 { await f.input.drain() }
        #expect(f.input.pending == nil)
        #expect(f.input.latched.isEmpty)
        f.input.setLease(lease)
        f.input.send(.unmark)
        f.input.send(.answer(stale, true))
        f.input.send(.paste(.menu, "a"))
        f.input.send(.dictation("b"))
        f.input.send(.paste(.menu, sixLines))
        #expect(await f.sent() == "ab")
        #expect(f.input.pending?.lineCount == 6)
        let next = await f.session.move(to: SceneID())
        f.input.setLease(next)
        f.input.send(.text("new"))
        #expect(await f.sent() == "new")
    }
}

@MainActor @Test func discardSuspendedKey() async throws {
    let f = await Fixture()
    let lease = try #require(f.input.lease)
    f.input.send(.text("old"))
    f.input.send(.paste(.view, "old"))
    f.input.setLease(nil)
    f.input.setLease(lease)
    f.input.send(.text("new"))
    #expect(await f.sent() == "new")
}

@MainActor @Test func emptyComposition() async {
    let f = await Fixture()
    f.input.send(.text("ab"))
    f.input.send(.marked("n"))
    for _ in 0..<3 { f.input.send(.key(.backspace)) }
    f.input.send(.marked(""))
    f.input.send(.key(.escape))
    f.input.send(.marked(""))
    f.input.send(.key(.backspace))
    #expect(await f.sent() == "ab\u{7f}\u{7f}" + e + "\u{7f}")
}

@MainActor @Test func committedScalars() async {
    let f = await Fixture()
    f.input.send(.text("a\u{303}"))
    f.input.toggle(.control)
    f.input.send(.text("a\u{303}o"))
    f.input.toggle(.control)
    f.input.send(.text("🇧🇷abc"))
    f.input.send(.text("a\tb"))
    f.input.send(.text("\t", .shift))
    f.input.send(.text("x\t\u{1b}bad"))
    let expected = "ã" + e + "[227;5uo🇧🇷abc" + e + "[200~a\tb" + e + "[201~" + e + "[Z"
    let sanitized = e + "[200~x\t bad" + e + "[201~"
    #expect(await f.sent(bracketed: true).utf8.elementsEqual((expected + sanitized).utf8))
    #expect(f.input.latched.isEmpty)
    f.input.send(.paste(.menu, "a\u{303}"))
    #expect(await f.sent().utf8.elementsEqual("a\u{303}".utf8))
}

@MainActor @Test func pasteEndsSelection() async {
    let f = await Fixture()
    f.input.select(.line)
    for event in [InputEvent.paste(.menu, nil), .paste(.view, ""), .dictation("")] {
        f.input.send(event)
        #expect(f.input.selection != nil)
    }
    f.input.send(.paste(.menu, sixLines))
    #expect(f.input.selection == nil)
    await f.input.drain()
    f.input.select(.line)
    f.input.send(.dictation("behind the question"))
    #expect(f.input.selection == nil)
    if let request = f.input.pending { f.input.send(.answer(request, false)) }
    for event in [InputEvent.paste(.selection, "ls"), .dictation("ls")] {
        f.input.select(.word)
        f.input.send(event)
        #expect(f.input.selection == nil)
        f.input.send(.key(.enter))
        #expect(await f.sent() == "ls\r")
    }
}

@MainActor @Test func moveFinishedSelection() async {
    let f = await Fixture()
    f.input.select(.character, at: Cell(1, 0))
    let row = f.input.firstVisibleRow
    f.input.send(.key(.right))
    #expect(f.input.selection?.range == Cell(1, row)...Cell(2, row))
    f.input.send(.key(.enter))
    f.input.send(.key(.right))
    #expect(f.input.selection?.range == Cell(2, row)...Cell(3, row))
    f.input.send(.key(.up))
    #expect(f.input.selection?.range == Cell(2, row - 1)...Cell(3, row - 1))
    #expect(f.input.selection?.finished == true)
    #expect(f.input.selectedText()?.text == "o")
    f.input.send(.key(.enter))
    for _ in 0..<4 { f.input.send(.key(.left)) }
    #expect(f.input.selection?.range == Cell(0, row - 1)...Cell(1, row - 1))
    for mode in [SelectionMode.line, .all, .visible] {
        f.input.select(mode)
        let before = f.input.selection?.range
        f.input.send(.key(.enter))
        f.input.send(.key(.right))
        #expect(f.input.selection?.range == before)
        f.input.send(.key(.up))
        #expect(f.input.selection?.range == (mode == .line ? Cell(0, row - 1)...Cell(19, row - 1) : before))
    }
    f.input.select(.word)
    f.input.send(.key(.enter))
    f.input.send(.key(.right))
    #expect(f.input.selectedText()?.text == "hree")
    f.input.send(.key(.escape))
    #expect(f.input.selection == nil)
    #expect(await f.sent() == "")
    f.input.select(.line)
    f.input.send(.text("a"))
    #expect(f.input.selection == nil)
    #expect(await f.sent() == "a")
}

/// Pause at a chosen Session boundary without timing assumptions.
private final class PausedSession: Session {
    enum Stop: CaseIterable { case write, prepare, decide, paste, question }
    let stop: Stop
    init(_ stop: Stop = .question) { self.stop = stop }

    func pause(_ point: Stop) async {
        guard point == stop else { return }
        reached.continuation.finish()
        for await _ in resume.stream {}
    }

    let session = TerminalSession()
    let reached = AsyncStream<Void>.makeStream()
    let resume = AsyncStream<Void>.makeStream()

    func preparePaste(_ text: String, lease: Lease) async throws(InputError) -> PasteDecision {
        await pause(.prepare)
        let decision = try await session.preparePaste(text, lease: lease)
        if case .ask = decision { await pause(.question) }
        return decision
    }

    func decide(_ request: PasteRequest, allow: Bool, lease: Lease) async throws(InputError) -> SafePaste? {
        await pause(.decide)
        return try await session.decide(request, allow: allow, lease: lease)
    }
    func paste(_ value: SafePaste, lease: Lease) async throws(InputError) {
        await pause(.paste)
        try await session.paste(value, lease: lease)
    }
    func nextTerminalDelivery() async -> TerminalDelivery? {
        await next().map(TerminalDelivery.event)
    }

    func next() async -> SessionEvent? { await session.next() }
    func write(_ key: KeyStroke, lease: Lease) async throws(InputError) {
        await pause(.write)
        try await session.write(key, lease: lease)
    }
    func resize(_ size: Grid, lease: Lease) async throws(InputError) { try await session.resize(size, lease: lease) }
    func close() async { await session.close() }
}

@MainActor @Test func rejectLateQuestion() async {
    let delayed = PausedSession()
    let input = TerminalInput(session: delayed, screen: MemoryScreen())
    input.setLease(await delayed.session.move(to: SceneID()))
    input.send(.paste(.menu, sixLines))
    for await _ in delayed.reached.stream {}
    input.send(.lostFocus)
    delayed.resume.continuation.finish()
    await input.drain()
    #expect(input.pending == nil)
    input.send(.paste(.menu, "ok"))
    await input.drain()
    #expect(await transmitted(delayed.session) == "ok")
}

@MainActor @Test func suspendDuringAdmission() async throws {
    for point in PausedSession.Stop.allCases {
        let delayed = PausedSession(point)
        let input = TerminalInput(session: delayed, screen: MemoryScreen())
        let lease = await delayed.session.move(to: SceneID())
        input.setLease(lease)
        switch point {
        case .write: input.send(.text("old", .alt))
        case .prepare, .paste: input.send(.paste(.drop, "old"))
        case .question: input.send(.paste(.view, sixLines))
        case .decide:
            input.send(.paste(.menu, sixLines))
            await input.drain()
            let request = try #require(input.pending)
            input.send(.answer(request, true))
        }
        for await _ in delayed.reached.stream {}
        input.send(.text("queued"))
        input.setLease(nil)
        input.setLease(lease)
        delayed.resume.continuation.finish()
        input.send(.text("new"))
        input.send(.dictation("ok"))
        await input.drain()
        #expect(await transmitted(delayed.session) == "newok")
        #expect(input.pending == nil)
    }
}

@MainActor @Test func suspendBeforeTransmission() async throws {
    let f = await Fixture()
    let lease = try #require(f.input.lease)
    f.input.send(.text("old"))
    f.input.send(.paste(.view, "old"))
    await f.input.drain()
    await f.session.transmitNext(whenReady: {
        await MainActor.run {
            f.input.setLease(nil)
            f.input.setLease(lease)
        }
        return true
    }, bracketed: { false }) { _ in Issue.record("suspended input reached the PTY") }
    f.input.send(.text("new"))
    #expect(await f.sent() == "new")
}
