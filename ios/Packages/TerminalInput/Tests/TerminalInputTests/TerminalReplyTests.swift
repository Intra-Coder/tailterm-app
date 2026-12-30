#if canImport(SwiftTerm)
import Synchronization
import Testing
@testable import Shell
@testable import TerminalInput

private let esc = "\u{1b}"

@MainActor private func transmit(_ session: TerminalSession, complete: Bool = true) async -> [UInt8]? {
    let captured = Mutex<[UInt8]?>(nil)
    await session.transmitNext(whenReady: { true }, bracketed: { false }) { write in
        if case .bytes(let bytes) = write { captured.withLock { $0 = bytes } }
        if complete { InputPeriod.current?.left() }
    }
    return captured.withLock { $0 }
}

@MainActor private func deliver(_ session: TerminalSession, _ input: TerminalInput, count: Int) async {
    let marker: [UInt8] = [0]
    #expect(await session.offer(.stdout(marker)))
    var delivered = 0
    while let delivery = await session.nextTerminalDelivery() {
        switch delivery {
        case .event(.output(let bytes)) where bytes == marker:
            #expect(delivered == count)
            return
        case .query(let query, let lease): input.respond(to: query, from: lease)
        case .event(let event): input.receive(event)
        }
        delivered += 1
    }
    Issue.record("Expected output")
}

@MainActor @Test(arguments: [
    ("", "[c", "[?1;2c"), ("", "[>c", "[>0;100;0c"),
    ("", "[5n", "[0n"), ("", "[?5n", "[?0n"),
    ("\u{1b}[3;5H", "[6n", "[3;5R"), ("\u{1b}[3;5H", "[?6n", "[?3;5R"),
    ("\u{1b}[3;6r\u{1b}[?6h\u{1b}[2;5H", "[6n", "[4;5R"),
    ("\u{1b}[?2004h", "[?2004$p", "[?2004;1$y"),
    ("\u{1b}[?2004l", "[?2004$p", "[?2004;2$y"),
    ("\u{1b}[?1049h", "[?1047$p", "[?1047;1$y"),
    ("", "[?009999$p", "[?9999;0$y"), ("", "[?8$p", "[?8;0$y"),
])
func realTerminalReplies(prelude: String, question: String, expected: String) async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 12, rows: 8)
    input.setLease(await session.move(to: SceneID()))
    input.send(.text("a"))
    #expect(await session.offer(.stdout(Array((prelude + esc + question).utf8))))
    await deliver(session, input, count: prelude.isEmpty ? 1 : 2)
    input.send(.text("b"))
    await input.drain()
    #expect(await transmit(session) == Array("a".utf8))
    #expect(await transmit(session) == Array((esc + expected).utf8))
    #expect(await transmit(session) == Array("b".utf8))
    #expect(await transmit(session) == nil)
}

@MainActor @Test(arguments: [1, 5, 6, 7, 12, 25, 69, 1000, 1002, 1003, 1004, 1005, 1006, 1015, 1047, 2004])
func realPrivateModes(number: Int) async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 12, rows: 8)
    input.setLease(await session.move(to: SceneID()))
    for (change, answer) in [("h", 1), ("l", 2)] {
        #expect(await session.offer(.stdout(Array((esc + "[?\(number)\(change)" + esc + "[?\(number)$p").utf8))))
        await deliver(session, input, count: 2)
        await input.drain()
        #expect(await transmit(session) == Array((esc + "[?\(number);\(answer)$y").utf8))
    }
}

@MainActor @Test func aReplyStormLeavesRoomForTyping() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 12, rows: 4)
    input.setLease(await session.move(to: SceneID()))
    #expect(await session.offer(.stdout(Array(String(repeating: esc + "[5n", count: 256).utf8))))
    await deliver(session, input, count: 256)
    await input.drain()
    // There is still no room on the PTY. The next batch must not enlarge the queue.
    #expect(await session.offer(.stdout(Array(String(repeating: esc + "[6n", count: 256).utf8))))
    await deliver(session, input, count: 256)
    input.send(.key(.enter))
    await input.drain()
    for _ in 0..<8 { #expect(await transmit(session) == Array((esc + "[0n").utf8)) }
    #expect(await transmit(session) == [13])
    #expect(await transmit(session) == nil)
    #expect(await session.offer(.stdout(Array((esc + "[5n").utf8))))
    await deliver(session, input, count: 1)
    await input.drain()
    #expect(await transmit(session) == Array((esc + "[0n").utf8))
}

@MainActor @Test func aDiscardedPlaceTakesItsReplyAndLaterKeys() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 12, rows: 4)
    input.setLease(await session.move(to: SceneID()))
    var losses: [Loss] = []
    input.lost = { losses.append($0) }
    let dropped = input.expectText()
    #expect(await session.offer(.stdout(Array((esc + "[5n").utf8))))
    await deliver(session, input, count: 1)
    input.send(.key(.enter))
    dropped?.arrive(nil)
    await input.drain()
    #expect(losses == [.drop(later: true)])
    #expect(await transmit(session) == nil)
}

@MainActor @Test func repliesCannotOutliveTheirLease() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 12, rows: 4)
    let query = Array((esc + "[5n").utf8)
    #expect(await session.offer(.stdout(query)))
    let lease = await session.move(to: SceneID())
    input.setLease(lease)
    await deliver(session, input, count: 1)

    #expect(await session.offer(.stdout(query)))
    input.setLease(await session.move(to: SceneID()))
    await deliver(session, input, count: 1)
    await input.drain()
    #expect(await transmit(session) == nil)

    #expect(await session.offer(.stdout(query)))
    await deliver(session, input, count: 1)
    await input.drain()
    await session.close()
    if case .event(let event)? = await session.nextTerminalDelivery() { input.receive(event) }
    else { Issue.record("Expected end") }
    #expect(await transmit(session) == nil)
}

@MainActor @Test(arguments: [false, true])
func changingWindowsDiscardsAnAutomaticReplySilently(admitted: Bool) async {
    let session = TerminalSession()
    let input = TerminalInput(session: session)
    let lease = await session.move(to: SceneID())
    input.setLease(lease)
    var losses: [Loss] = []
    input.lost = { losses.append($0) }

    input.respond(to: .status(dec: false), from: lease)
    if admitted { await input.drain() }
    // The old canvas loses authority before Shell finishes granting the next one.
    input.setLease(nil)
    input.setLease(await session.move(to: SceneID()))
    await input.drain()

    #expect(losses.isEmpty)
    #expect(await transmit(session) == nil)
}

@MainActor @Test(arguments: [false, true])
func aDropDiscardsAnAutomaticReplySilently(inFlight: Bool) async {
    let session = TerminalSession()
    let input = TerminalInput(session: session)
    let lease = await session.move(to: SceneID())
    input.setLease(lease)
    var losses: [Loss] = []
    input.lost = { losses.append($0) }

    input.respond(to: .status(dec: false), from: lease)
    await input.drain()
    if inFlight {
        #expect(await transmit(session, complete: false) == Array((esc + "[0n").utf8))
    }
    await session.end(.dropped)
    #expect(await input.read { _, _ in } == .dropped)

    #expect(losses.isEmpty)
    #expect(await transmit(session) == nil)
}

@MainActor @Test func aReplyBehindAbandonedTextIsSilent() async throws {
    let session = TerminalSession()
    let input = TerminalInput(session: session)
    let lease = await session.move(to: SceneID())
    input.setLease(lease)
    var losses: [Loss] = []
    input.lost = { losses.append($0) }

    let dropped = try #require(input.expectText())
    input.respond(to: .status(dec: false), from: lease)
    dropped.arrive(nil)
    await input.drain()

    #expect(losses == [.drop(later: false)])
    #expect(await transmit(session) == nil)
}

@MainActor @Test func aLostKeyStillWarnsWhenQueuedWithAReply() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session)
    let lease = await session.move(to: SceneID())
    input.setLease(lease)
    var losses: [Loss] = []
    input.lost = { losses.append($0) }

    input.respond(to: .status(dec: false), from: lease)
    input.send(.key(.enter))
    await input.drain()
    await session.end(.dropped)
    #expect(await input.read { _, _ in } == .dropped)

    #expect(losses == [.typing])
    #expect(await transmit(session) == nil)
}

@MainActor @Test func rawEmulatorAnswersNeverEnterTheWriter() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 12, rows: 4)
    input.setLease(await session.move(to: SceneID()))
    let hostile = [
        "]4;1;?\u{7}", "]10;?\u{7}", "]11;?\u{7}", "]12;?\u{7}",
        "]52;c;?\u{7}", "]5522;type=read\u{7}", "[20t", "[21t", "P$q[?1;2c\u{1b}\\",
        "P+q1b5b356e\u{1b}\\", "[?996n", "[>q", "[c", "[?2004$p",
    ]
    for request in hostile {
        input.receive(.output(Array((esc + request).utf8)))
        input.send(.text("a"))
        await input.drain()
        #expect(await transmit(session) == [97])
        #expect(await transmit(session) == nil)
    }
}
#endif
