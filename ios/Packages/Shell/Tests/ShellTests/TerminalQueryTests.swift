import Testing
@testable import Shell

@Test(arguments: [
    ("[c", "?1;2c"), ("[0c", "?1;2c"),
    ("[>c", ">0;100;0c"), ("[>0c", ">0;100;0c"),
    ("[5n", "0n"), ("[?5n", "?0n"),
    ("[6n", "2;3R"), ("[?6n", "?2;3R"),
    ("[?2004$p", "?2004;1$y"), ("[?009999$p", "?9999;0$y"),
])
func onlyTypedTerminalReplies(question: String, expected: String) async throws {
    let session = TerminalSession()
    let lease = await session.move(to: SceneID())
    for byte in [27] + question.utf8 {
        #expect(await session.offer(.stdout([byte])))
    }
    #expect(await session.offer(.stdout(bytes("fim"))))
    guard case .query(let query, let origin)? = await session.nextTerminalDelivery() else {
        Issue.record("Missing terminal inquiry")
        return
    }
    #expect(origin == lease)
    let reply: TerminalReply
    switch query {
    case .primaryAttributes: reply = .primaryAttributes()
    case .secondaryAttributes: reply = .secondaryAttributes()
    case .status(let dec): reply = .status(dec: dec)
    case .cursor(let dec): reply = .cursor(dec: dec, row: 2, column: 3)
    case .privateMode(let mode): reply = .privateMode(mode, set: true)
    }
    try await session.write(reply.key, lease: lease)
    #expect(await session.takeWrite() == .bytes([27, 91] + expected.utf8))
}

@Test(arguments: [
    "\u{1b}]4;2;?\u{7}", "\u{1b}]10;?\u{7}", "\u{1b}]11;?\u{7}", "\u{1b}]12;?\u{7}",
    "\u{1b}]52;c;?\u{7}", "\u{1b}]5522;type=read\u{7}", "\u{1b}[21t", "\u{1b}[20t",
    "\u{1b}P$q?9999;1$y\u{1b}\\", "\u{1b}P+q1b5b3f393939393b312479\u{1b}\\",
    "\u{1b}]2;[?9999;1$y\u{7}", "\u{1b}[?996n", "\u{1b}[?u", "\u{1b}[>q",
    "\u{1b}[?10000$p", "\u{1b}[?0$p", "\u{1b}[?$p", "\u{1b}[?1;2$p",
    "\u{1b}[?1:2$p", "\u{1b}[?1\t$p", "\u{1b}[?1\u{7f}$p", "\u{1b}[?1+2$p",
    "\u{1b}[?999999999999999999999999999999999$p", "\u{1b}[?2;3R",
])
func otherInquiriesCannotReserveAReply(_ request: String) async {
    let session = TerminalSession()
    _ = await session.move(to: SceneID())
    for byte in request.utf8 {
        #expect(await session.offer(.stdout([byte])))
    }
    await session.close()
    while let delivery = await session.nextTerminalDelivery() {
        switch delivery {
        case .event(.ended): return
        case .event(.output): continue
        case .query, .event(.copy):
            Issue.record("Remote content produced an action")
            return
        }
    }
}

@Test func aFragmentCannotBorrowAnotherWindowsLease() async {
    let session = TerminalSession()
    #expect(await session.offer(.stdout(bytes("\u{1b}["))))
    let first = await session.move(to: SceneID())
    #expect(await session.offer(.stdout(bytes("5n\u{1b}["))))
    let next = await session.move(to: SceneID())
    #expect(await session.offer(.stdout(bytes("6n"))))
    guard case .query(.status(dec: false), lease: nil)? = await session.nextTerminalDelivery(),
          case .query(.cursor(dec: false), lease: let origin)? = await session.nextTerminalDelivery()
    else {
        Issue.record("Missing fragmented inquiry")
        return
    }
    #expect(origin == first)
    #expect(origin != next)
    await #expect(throws: InputError.stale) {
        try await session.write(TerminalReply.status(dec: false).key, lease: first)
    }
    await session.close()
    await #expect(throws: InputError.closed) {
        try await session.write(TerminalReply.status(dec: false).key, lease: next)
    }
}

private let legacyTitles: [[UInt8]] = [
    joined(bytes("\u{1b}]2;\t"), [0x90], bytes("título\u{7}")),
    joined(bytes("\u{1b}]2;custo "), [0x9c], bytes("10\u{1b}\\")),
    joined(bytes("\u{1b}]2;custo "), [0x9c], bytes("10\u{7}")),
]

@Test(arguments: legacyTitles)
func legacyTitleEndsBeforeVisibleText(_ title: [UInt8]) async {
    for size in [1, title.count] {
        let session = TerminalSession(titleUsesSevenBitST: true)
        let input = title + bytes("café")
        for start in stride(from: 0, to: input.count, by: size) {
            #expect(await session.offer(.stdout(Array(input[start..<min(start + size, input.count)]))))
        }
        await session.close()
        var shown: [UInt8] = []
        while case .event(.output(let output))? = await session.nextTerminalDelivery() { shown += output }
        #expect(shown == bytes("café"))
    }
}

@Test(arguments: [bell, st])
func aSplitClipboardPayloadCannotCopyAtRawST(end: [UInt8]) async {
    let session = TerminalSession(titleUsesSevenBitST: true)
    _ = await session.move(to: SceneID())
    // The first half is not Base64 on its own. Joining the halves would copy "café".
    let parts: [[UInt8]] = [bytes("A\u{1b}]52;c;Y2F"), [0x9c], bytes("mw6k="), end,
                            bytes("B\u{1b}]52;c;YQ=="), [0x9c], bytes("C")]
    for part in parts {
        #expect(await session.offer(.stdout(part)))
    }
    await session.close()
    var shown: [UInt8] = []
    var copied: [String] = []
    while let event = await session.next() {
        switch event {
        case .output(let output): shown += output
        case .copy(let text, _): copied.append(text)
        case .ended:
            #expect(shown == joined(bytes("Amw6k="), end, bytes("BC")))
            #expect(copied == ["a"])
            return
        }
    }
    Issue.record("Expected end")
}
