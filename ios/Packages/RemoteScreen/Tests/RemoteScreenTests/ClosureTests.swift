import Testing
@testable import RemoteScreen

@Test func lateRouteLossKeepsFirstCause() async {
    for reason in [ScreenEnd.closedByOwner, .background, .protocolError, .authenticationFailed] {
        let peer = Peer(reason == .protocolError ? Bytes(repeating: 0, count: 12) : greeting + u32(1))
        await peer.dropRouteOnClose()
        let screen = RemoteScreen(link: peer)
        if reason == .authenticationFailed {
            async let run: Void = screen.start()
            #expect(await screen.next() == .passwordRequired)
            await submit(screen)
            await run
        } else if reason == .protocolError {
            await screen.start()
        } else if reason == .background {
            await screen.background()
        } else {
            await screen.close()
        }
        #expect(await screen.next() == .closed(reason))
        #expect(await screen.next() == nil)
    }
}

@available(macOS 26, iOS 26, *)
private func waitForEvent(_ screen: isolated RemoteScreen) -> Task<ScreenEvent?, Never> {
    Task.immediate { await screen.next() }
}

@available(macOS 26, iOS 26, *)
@Test(.timeLimit(.minutes(1))) func cancelledWaitLeavesPasswordForReplacement() async throws {
    let peer = Peer()
    let screen = RemoteScreen(link: peer)
    let run = Task { await screen.start() }
    await peer.waitForRead()
    let abandoned = await waitForEvent(screen)
    let rescue = Task {
        let deadline = ContinuousClock.now + .seconds(3)
        while !Task.isCancelled {
            if ContinuousClock.now >= deadline {
                await screen.background()
                return true
            }
            await Task.yield()
        }
        return false
    }
    abandoned.cancel()
    #expect(await abandoned.value == nil)
    rescue.cancel()
    try #require(await !rescue.value)
    #expect(await peer.closes == 0)
    let old = await waitForEvent(screen)
    old.cancel()
    let replacement = await waitForEvent(screen)
    await peer.feed(greeting)
    #expect(await old.value == nil)
    #expect(await replacement.value == .passwordRequired)
    #expect(await peer.closes == 0)
    await screen.close()
    await run.value
    #expect(await screen.next() == .closed(.closedByOwner))
    #expect(await screen.next() == nil)
}

@Test(.timeLimit(.minutes(1))) func productionDeadlineInterruptsBlockedRead() async {
    let peer = Peer()
    let screen = RemoteScreen(link: peer, remaining: .milliseconds(200))
    let fallback = Task {
        try await Task.sleep(for: .seconds(4))
        await screen.close()
    }
    await screen.start()
    fallback.cancel()
    #expect(await peer.reads == 1)
    #expect(await screen.next() == .closed(.timeout))
    #expect(await peer.closes == 1)
}

@Test(.timeLimit(.minutes(1))) func readCompletingAfterCloseCannotPublishPixels() async {
    // Suspend exactly on the raw pixel or on the count of an empty update.
    for (prefix, tail) in [(Bytes(update(raw(1, 1, [1])).dropLast(4)), u32(1)), ([0], [0, 0, 0])] {
        let peer = Peer(success + setup(1, 1) + prefix)
        let screen = RemoteScreen(link: peer)
        let run = Task { await screen.start() }
        #expect(await screen.next() == .passwordRequired)
        await submit(screen)
        #expect(await screen.next() == .connected(width: 1, height: 1))
        await peer.waitForRead()
        await peer.completeReadOnClose(tail)
        await screen.close()
        await run.value
        #expect(await screen.next() == .closed(.closedByOwner))
        #expect(await screen.next() == nil)
    }
}

// Run next() immediately on the actor. If nothing is queued, cancel the probe
// at its first suspension so a misplaced publication fails without a timer.
@available(macOS 26, iOS 26, *)
private func availableEvent(_ screen: isolated RemoteScreen) async -> ScreenEvent? {
    let probe = waitForEvent(screen)
    probe.cancel()
    return await probe.value
}

@available(macOS 26, iOS 26, *)
@Test func terminalPrecedesStalledClose() async {
    for reason in [ScreenEnd.background, .routeLost] {
        let peer = Peer()
        await peer.holdClose(true)
        let screen = RemoteScreen(link: peer)
        let run = Task { await screen.start() }
        await peer.waitForRead()
        let closing = Task {
            if reason == .background { await screen.background() }
            else { await peer.invalidate(.routeLost) }
        }
        await peer.waitForClose()
        let end = await availableEvent(screen)
        await peer.holdClose(false)
        #expect(end == .closed(reason))
        await closing.value
        await run.value
        #expect(await peer.closes == 1)
        #expect(await screen.next() == nil)
    }
}

@Test func retryPolicyForEveryEnd() {
    for end in [ScreenEnd.closedByOwner, .authenticationFailed, .background, .routeLost,
                .timeout, .unreachable, .dropped, .inputOverflow] {
        #expect(end.canRetry)
    }
    for end in [ScreenEnd.hostKeyMismatch, .identityReplaced, .machineRemoved, .cancelled,
                .unsupportedVersion, .unauthenticatedRefused, .unsupportedAuthentication,
                .protocolError, .unsupportedEncoding(42)] {
        #expect(!end.canRetry)
    }
}

@Test func revokedResponseRefusesBorrow() {
    let response = AuthenticationResponse(Array(repeating: 0, count: 16))
    response.wipe()
    #expect(throws: ScreenEnd.dropped) {
        try response.withBytes { _ in Issue.record("Borrow after revocation") }
    }
}
