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
    let stopped = Task { await f.input.read { _ in Issue.record("cancelled reader consumed a copy") } }
    stopped.cancel()
    #expect(await stopped.value == nil)

    var copies: [String] = []
    var reasons: [EndReason] = []
    for _ in 0..<2 {
        if let reason = await f.input.read(onCopy: { copies.append($0) }) {
            reasons.append(reason)
        }
    }
    #expect(copies == ["ok"])
    #expect(f.screen.received == Array("last".utf8))
    #expect(reasons == [.remoteExit(7)])
    // The Shell still reports the reason to a later reader.
    #expect(await f.session.next() == .ended(.remoteExit(7)))
}
