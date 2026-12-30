import Testing
@testable import RemoteScreen

private func press(_ x: Int, _ buttons: UInt8 = 1) -> RemoteInput {
    .pointer(x: x, y: 1, buttons: buttons)
}

private let down = RemoteInput.key(keysym: 0x01000041, pressed: true)
private let up = RemoteInput.key(keysym: 0x01000041, pressed: false)
private let keyDown = hex("0401000001000041")
private let keyUp = hex("0400000001000041")

private func gatedAttempt() async -> (RemoteScreen, Peer, Task<Void, Never>) {
    let peer = Peer(success + setup())
    let screen = RemoteScreen(link: peer)
    await screen.send(down)
    let run = Task { await screen.start() }
    #expect(await screen.next() == .passwordRequired)
    await screen.send(press(2))
    await submit(screen)
    #expect(await screen.next() == .connected(width: 4, height: 3))
    await screen.send(press(-1))
    await screen.send(press(4))
    await screen.send(.pointer(x: 0, y: 3, buttons: 1))
    await peer.gate(true)
    await screen.send(down)
    await peer.waitForWrite()
    #expect(await peer.writes.count == 5)
    return (screen, peer, run)
}

@Test func inputRequiresCompleteInitialization() async {
    let peer = Peer(success + setup(name: 1))
    let screen = RemoteScreen(link: peer)
    async let run: Void = screen.start()
    #expect(await screen.next() == .passwordRequired)
    await screen.send(down)
    await submit(screen)
    await peer.waitForRead()
    await screen.send(press(0))
    await screen.send(up)
    #expect(await peer.output == authenticated)
    await peer.feed([0])
    #expect(await screen.next() == .connected(width: 4, height: 3))
    await screen.send(down)
    await peer.waitForOutput(6)
    #expect(await peer.writes.dropFirst(5) == [keyDown])
    await screen.close()
    await run
}

@Test func coalescesOnlyConsecutiveMoves() async {
    let (screen, peer, run) = await gatedAttempt()
    await screen.send(press(0))
    for i in 0..<1000 { await screen.send(press(i % 4)) }
    await screen.send(up)
    await screen.send(press(2))
    await screen.send(press(1, 0))
    await screen.send(press(3, 0))
    await peer.gate(false)
    await peer.waitForOutput(12)
    let expected = [
        keyDown, hex("050100000001"), hex("050100030001"), keyUp,
        hex("050100020001"), hex("050000010001"), hex("050000030001"),
    ]
    #expect(await peer.writes.dropFirst(5) == expected[...])
    await screen.close()
    await run.value
}

@Test func evictsMotionForKeyAndButtonRelease() async {
    for release in [up, press(2, 0)] {
        let (screen, peer, run) = await gatedAttempt()
        await screen.send(press(0))
        await screen.send(press(1))
        for _ in 0..<254 { await screen.send(down) }
        await screen.send(release)
        await peer.gate(false)
        await peer.waitForOutput(262)
        let delivered = await peer.writes.dropFirst(5)
        #expect(delivered.count == 257)
        #expect(delivered.prefix(2) == [keyDown, hex("050100000001")])
        #expect(delivered.dropFirst(2).dropLast().allSatisfy { $0 == keyDown })
        #expect(delivered.last == (release == up ? keyUp : hex("050000020001")))
        await screen.close()
        await run.value
    }
}

@Test func saturationAndLossAbortBlockedWrites() async {
    for loss in [true, false] {
        let (screen, peer, run) = await gatedAttempt()
        for i in 0..<256 { await screen.send(press(0, i % 2 == 0 ? 1 : 0)) }
        #expect(await peer.closes == 0)
        if loss { await screen.linkLost(.routeLost) } else { await screen.send(up) }
        #expect(await screen.next() == .closed(loss ? .routeLost : .inputOverflow))
        await screen.send(down)
        await screen.close()
        await run.value
        #expect(await peer.closes == 1)
        #expect(await peer.writes.count == 5)
        #expect(await screen.next() == nil)
    }
}
