import Testing
@testable import RemoteScreen

@Test func versionsAndSecurityStyles() async {
    for minor in ["000", "003", "006", "007", "008", "009", "889", "999"] {
        let reply = ["008", "889"].contains(minor) ? "008" : (minor == "007" ? "007" : "003")
        let legacy = reply == "003"
        let banner = Bytes("RFB 003.\(minor)\n".utf8)
        let offer: Bytes = legacy ? u32(2) : [3, 1, 19, 2]
        let (events, output) = await replay(banner + offer + challenge + u32(1), chunk: 1)
        #expect(events == [.closed(.authenticationFailed)])
        let prefix = Bytes("RFB 003.\(reply)\n".utf8) + (legacy ? [] : [2])
        #expect(output == prefix + hex("b866924125c8eebb9debc1db61c538e2"))
    }
}

@Test func refusesOtherSecurityAndMalformedVersions() async {
    for banner in ["RTB 003.008\n", "RFB 0-3.008\n", "RFB 003. 08\n", "RFB 003,008\n", "RFB 003.008 "] {
        let (events, output) = await replay(Bytes(banner.utf8))
        #expect(events == [.closed(.protocolError)])
        #expect(output.isEmpty)
    }
    let unsupported = await replay(Bytes("RFB 004.008\n".utf8))
    #expect(unsupported.0 == [.closed(.unsupportedVersion)])
    #expect(unsupported.1.isEmpty)
    let old = Bytes("RFB 003.003\n".utf8)
    for (banner, offer, reason) in [
        (old, u32(1), ScreenEnd.unauthenticatedRefused), (old, u32(0), .unsupportedAuthentication),
        (old, u32(258), .unsupportedAuthentication), (version, [0], .unsupportedAuthentication),
        (version, [2, 1, 1], .unauthenticatedRefused), (version, [2, 1, 19], .unsupportedAuthentication),
    ] {
        let (events, output) = await replay(banner + offer)
        #expect(events == [.closed(reason)])
        #expect(output == banner)
    }
}

@Test func passwordOnlyOnceAfterFullChallenge() async {
    let peer = Peer(Bytes(greeting.dropLast()))
    let screen = RemoteScreen(link: peer)
    await submit(screen, "early")
    async let run: Void = screen.start()
    await peer.waitForRead()
    await submit(screen, "still early")
    #expect(await peer.output == choice)
    await peer.feed([15])
    #expect(await screen.next() == .passwordRequired)
    await submit(screen, "")
    await submit(screen)
    await submit(screen, "again")
    await peer.waitForRead()
    #expect(await peer.output == authenticated.dropLast())
    await peer.feed(u32(1) + u32(10) + Bytes("untrusted!".utf8))
    #expect(await screen.next() == .closed(.authenticationFailed))
    #expect(await screen.next() == nil)
    await run
    #expect(await peer.output == authenticated.dropLast())
    await submit(screen, "late")
    let retry = await replay(success + setup())
    #expect(retry.0 == [.connected(width: 4, height: 3), .closed(.dropped)])
}
