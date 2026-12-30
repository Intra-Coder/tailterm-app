import Testing
@testable import RemoteScreen

private func waitingAttempt() async throws -> (RemoteScreen, Peer, Task<Void, Never>) {
    let peer = Peer(success + setup())
    let screen = RemoteScreen(link: peer)
    let run = Task { await screen.start() }
    try #require(await screen.next() == .passwordRequired)
    await submit(screen)
    try #require(await screen.next() == .connected(width: 4, height: 3))
    await peer.gate(true)
    await screen.send(.key(keysym: 65, pressed: true))
    await peer.waitForWrite()
    return (screen, peer, run)
}

private let release = RemoteInput.key(keysym: 65, pressed: false)
private let click = [RemoteInput.pointer(x: 2, y: 1, buttons: 1), .pointer(x: 2, y: 1, buttons: 0)]

// Start on the target actor itself so each request reaches its suspension point
// before the next request, without sleeps or assumptions about task scheduling.
@available(macOS 26, iOS 26, *)
private func begin(_ screen: isolated RemoteScreen, _ batch: [RemoteInput]) -> Task<Bool, Never> {
    Task.immediate { await screen.admit(batch) }
}

@available(macOS 26, iOS 26, *)
@Test func admissionIsFIFOAcrossBatches() async throws {
    let (screen, peer, run) = try await waitingAttempt()
    let first = await begin(screen, Array(repeating: release, count: 300))
    let second = await begin(screen, click)
    let third = await begin(screen, [.key(keysym: 66, pressed: true)])
    #expect(await !screen.admit([release], waitForSpace: false))
    #expect(await peer.closes == 0)
    await peer.gate(false)
    #expect(await first.value)
    #expect(await second.value)
    #expect(await third.value)
    // A missing transition must fail the packet comparison instead of waiting forever.
    let deadline = Task {
        try await Task.sleep(for: .seconds(5))
        await screen.close()
    }
    await peer.waitForOutput(309)
    deadline.cancel()
    await screen.close()
    await run.value
    let packets = await peer.writes.dropFirst(5)
    let expected = [hex("0401000000000041")] + Array(repeating: hex("0400000000000041"), count: 300)
        + [hex("050100020001"), hex("050000020001"), hex("0401000000000042")]
    #expect(Array(packets) == expected)
}

@available(macOS 26, iOS 26, *)
@Test func terminationWakesEveryAdmission() async throws {
    for reason in [ScreenEnd.background, .closedByOwner, .routeLost, .cancelled] {
        let (screen, peer, run) = try await waitingAttempt()
        let first = await begin(screen, Array(repeating: release, count: 300))
        let second = await begin(screen, click)
        let third = await begin(screen, [release])
        switch reason {
        case .background: await screen.background()
        case .closedByOwner: await screen.close()
        case .routeLost: await screen.linkLost(.routeLost)
        default: second.cancel()
        }
        #expect(await !first.value)
        #expect(await !second.value)
        #expect(await !third.value)
        #expect(await !screen.admit(click))
        await run.value
        await screen.close()
        #expect(await screen.next() == .closed(reason))
        #expect(await screen.next() == nil)
        #expect(await peer.closes == 1)
        #expect(await peer.writes.count == 5)
    }
}

@Test func admissionNeedsConnectionAndRetainsMotionPolicy() async throws {
    let unopened = RemoteScreen(link: Peer())
    #expect(await !unopened.admit(click))
    let (screen, peer, run) = try await waitingAttempt()
    let drag = [click[0], RemoteInput.pointer(x: 3, y: 1, buttons: 1)]
    #expect(await screen.admit(drag + Array(repeating: release, count: 254)))
    #expect(await screen.admit([click[1]], waitForSpace: false))
    #expect(await !screen.admit([release], waitForSpace: false))
    await peer.gate(false)
    await peer.waitForOutput(262)
    await screen.close()
    await run.value
    let packets = await peer.writes.dropFirst(5)
    #expect(packets.count == 257)
    #expect(packets.dropFirst().first == hex("050100020001"))
    #expect(packets.last == hex("050000020001"))
    #expect(!packets.contains(hex("050100030001")))
}
