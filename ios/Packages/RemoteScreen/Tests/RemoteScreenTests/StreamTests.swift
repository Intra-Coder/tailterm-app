import Testing
@testable import RemoteScreen

@Test func everyTruncationIsTerminal() async {
    let name = Bytes("private".utf8)
    let cut = hex("0300000000000003616263")
    let updateBytes = update(raw(2, 1, [1, 2]), rect(1, 0, 1, 1, 1) + u32(0))
    let setupBytes = success + setup(2, 1, name: name.count) + name
    let bytes = setupBytes + cut + updateBytes
    for end in bytes.indices {
        let (events, _) = await replay(Bytes(bytes.prefix(end)), chunk: 1)
        let before: [ScreenEvent] = end < setupBytes.count ? [] : [.connected(width: 2, height: 1)]
        #expect(events == before + [.closed(end == 0 ? .unreachable : .dropped)])
    }
    let complete = await replay(bytes, chunk: 1, expectFrame: true)
    #expect(complete.0 == [.connected(width: 2, height: 1), frame(2, 1, [1, 1]), .closed(.dropped)])
}

@Test func seededMalformedStreams() async {
    var seed: UInt64 = 0x524642
    func randomByte() -> UInt8 {
        seed = seed &* 6364136223846793005 &+ 1
        return UInt8(truncatingIfNeeded: seed >> 32)
    }
    let connected = success + setup()
    let prefixes = [[], version, success, connected, connected + [0, 0, 0, 1], connected + [3, 0, 0, 0]]
    for i in 0..<384 {
        let data = (0..<Int(randomByte())).map { _ in randomByte() }
        let (events, _) = await replay(prefixes[i % prefixes.count] + data, chunk: 1 + Int(randomByte() % 17))
        guard case .closed(let reason) = events.last else {
            Issue.record("Missing final event for case \(i)")
            continue
        }
        #expect([.dropped, .unreachable, .protocolError, .unsupportedVersion,
                 .authenticationFailed, .unsupportedAuthentication, .unauthenticatedRefused].contains(reason)
                || isEncodingError(reason))
        #expect(events.count <= 2)
    }
}

private func isEncodingError(_ reason: ScreenEnd) -> Bool {
    if case .unsupportedEncoding = reason { return true }
    return false
}
