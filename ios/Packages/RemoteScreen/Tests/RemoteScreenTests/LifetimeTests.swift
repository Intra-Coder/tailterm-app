import Foundation
import Testing
@testable import RemoteScreen

/// Deliver even cancelled alarms, modelling a callback already on its way.
final class ManualClock: HandshakeClock, @unchecked Sendable {
    private let lock = NSLock()
    private var instant = Duration.zero
    private var alarms: [(Duration, @Sendable () async -> Void)] = []
    var now: Duration { lock.withLock { instant } }

    func schedule(at deadline: Duration, _ action: @escaping @Sendable () async -> Void) -> @Sendable () -> Void {
        lock.withLock { alarms.append((deadline, action)) }
        return {}
    }

    func advance(_ offset: Duration) async {
        let due = lock.withLock {
            instant += offset
            let ready = alarms.filter { $0.0 <= instant }
            alarms.removeAll { $0.0 <= instant }
            return ready
        }
        for (_, action) in due { await action() }
    }
}

@Test func remainingBudgetPausesOnlyForPassword() async {
    let clock = ManualClock()
    let peer = Peer()
    let screen = RemoteScreen(link: peer, clock: clock, remaining: .seconds(7))
    async let run: Void = screen.start()
    await peer.waitForRead()
    await clock.advance(.seconds(5))
    await peer.feed(greeting)
    #expect(await screen.next() == .passwordRequired)
    await clock.advance(.seconds(300))
    await submit(screen)
    await peer.waitForRead()
    await clock.advance(.seconds(1))
    #expect(await peer.closes == 0)
    await clock.advance(.seconds(1))
    #expect(await peer.closes == 1)
    await screen.close()
    #expect(await screen.next() == .closed(.timeout))
    await run
}

@Test func deadlineInterruptsReadAndWrite() async {
    for writing in [true, false] {
        let clock = ManualClock()
        let peer = Peer(writing ? version : [])
        await peer.gate(writing)
        let screen = RemoteScreen(link: peer, clock: clock)
        async let run: Void = screen.start()
        if writing { await peer.waitForWrite() } else { await peer.waitForRead() }
        await clock.advance(.seconds(30))
        #expect(await peer.closes == 1)
        await screen.close()
        await run
        #expect(await screen.next() == .closed(.timeout))
        #expect(await peer.output.isEmpty)
    }
}

@Test(.timeLimit(.minutes(1))) func oneTerminalEventPerAttempt() async {
    let oldPeer = Peer(greeting)
    let old = RemoteScreen(link: oldPeer)
    let first = Task { await old.start() }
    #expect(await old.next() == .passwordRequired)
    first.cancel()
    await first.value
    // Cancellation closes in its own task, which can outlive the one that ran the motor.
    await oldPeer.waitForClose()
    #expect(await old.next() == .closed(.cancelled))
    let peer = Peer(success + setup())
    let clock = ManualClock()
    let fresh = RemoteScreen(link: peer, clock: clock)
    async let run: Void = fresh.start()
    #expect(await fresh.next() == .passwordRequired)
    await submit(fresh)
    #expect(await fresh.next() == .connected(width: 4, height: 3))
    await clock.advance(.seconds(100))
    await old.linkLost(.routeLost)
    await old.close()
    await submit(old)
    await old.start()
    #expect(await old.next() == nil)
    #expect(await oldPeer.closes == 1)
    #expect(await oldPeer.output == choice)
    #expect(await peer.closes == 0)
    await fresh.linkLost(.routeLost)
    await fresh.close()
    await run
    #expect(await fresh.next() == .closed(.routeLost))
    #expect(await fresh.next() == nil)
    #expect(await peer.closes == 1)
}

@Test func lossBeforeStartPreventsVersionReply() async {
    let peer = Peer(greeting)
    let screen = RemoteScreen(link: peer)
    await screen.linkLost(.routeLost)
    await screen.start()
    #expect(await screen.next() == .closed(.routeLost))
    #expect(await peer.output.isEmpty)
    #expect(await peer.closes == 1)
}

@Test func onlyLatestCompleteFramePending() async {
    for reason in [ScreenEnd.dropped, .routeLost, .closedByOwner, .background, .protocolError] {
        let peer = Peer(success + setup(1, 1))
        let screen = RemoteScreen(link: peer)
        async let run: Void = screen.start()
        #expect(await screen.next() == .passwordRequired)
        await submit(screen)
        #expect(await screen.next() == .connected(width: 1, height: 1))
        for i in 1...8 {
            await peer.feed(update(raw(1, 1, [UInt32(i)])))
            await peer.waitForRead()
        }
        guard case .frame(let displayed) = await screen.next() else {
            Issue.record("Missing latest frame")
            return
        }
        #expect(displayed.pixels == [0xff000008])
        await peer.feed(update(raw(1, 1, [0xabcdef])))
        await peer.waitForRead()
        switch reason {
        case .background: await screen.background()
        case .protocolError: await peer.feed([99])
        case .routeLost: await screen.linkLost(.routeLost)
        case .closedByOwner: await screen.close()
        default: await peer.feed(update(raw(1, 1, [9]), rect(0, 0, 1, 1)), eof: true)
        }
        await run
        #expect(displayed.pixels == nil)
        #expect(await screen.next() == .closed(reason))
        #expect(await screen.next() == nil)
    }
}

@Test func mismatchTakesPrecedenceAndCannotRetry() async {
    for stage in 0...2 {
        let peer = Peer(success + setup(1, 1))
        let screen = RemoteScreen(link: peer)
        if stage == 0 { await peer.invalidate(.hostKeyMismatch) }
        let run = Task { await screen.start() }
        if stage > 0 { #expect(await screen.next() == .passwordRequired) }
        if stage == 2 {
            await submit(screen)
            #expect(await screen.next() == .connected(width: 1, height: 1))
            await peer.feed(update(raw(1, 1, [0xabcdef])))
            #expect(await screen.next() == frame(1, 1, [0xabcdef]))
        }
        if stage > 0 {
            await peer.invalidate(.hostKeyMismatch)
            // The generic channel-close notification may arrive first.
            await screen.linkLost(.routeLost)
        }
        await run.value
        #expect(await screen.next() == .closed(.hostKeyMismatch))
        #expect(!ScreenEnd.hostKeyMismatch.canRetry)
        #expect(await screen.next() == nil)
        #expect(await peer.closes == 1)
        if stage == 0 {
            #expect(await peer.output.isEmpty)
            #expect(await peer.reads == 0)
        }
    }
}

@Test func lateSubmissionCannotAnswerAnotherMachine() async {
    let a = Peer(greeting), b = Peer(greeting)
    let first = RemoteScreen(link: a), second = RemoteScreen(link: b)
    async let old: Void = first.start()
    #expect(await first.next() == .passwordRequired)
    var units = Array("password".utf16)
    let delayed = SecretBuffer(&units)
    let reads = await a.reads
    await first.start()
    #expect(await a.reads == reads)
    await first.linkLost(.routeLost)
    await old
    async let fresh: Void = second.start()
    #expect(await second.next() == .passwordRequired)
    await first.start()
    await first.submit(delayed)
    #expect(await a.output == choice)
    #expect(await b.output == choice)
    await second.close()
    await fresh
    #expect(await b.output == choice)
}

@Test func transportTextCannotClassifyPortOrPolicy() async {
    for detail in ["Connection refused", "administratively prohibited", "private detail"] {
        let peer = Peer(success + setup())
        let screen = RemoteScreen(link: peer)
        async let run: Void = screen.start()
        #expect(await screen.next() == .passwordRequired)
        await submit(screen)
        #expect(await screen.next() == .connected(width: 4, height: 3))
        await peer.fail(detail)
        await run
        #expect(await screen.next() == .closed(.dropped))
        #expect(await screen.next() == nil)
    }
}

@Test func expiredBudgetNeverStartsRFB() async {
    let clock = ManualClock()
    let peer = Peer(greeting)
    let screen = RemoteScreen(link: peer, clock: clock, remaining: .seconds(2))
    await clock.advance(.seconds(2))
    await screen.start()
    #expect(await peer.reads == 0)
    #expect(await peer.output.isEmpty)
    #expect(await screen.next() == .closed(.timeout))
}
