import Testing
@testable import RemoteScreen

private enum Stage { case banner, authentication, image }

/// Stop at a specific read. After an image, also wait for the incremental
/// request so no writer can report a failure ahead of the operation under test.
private func suspendedRead(_ stage: Stage, clock: ManualClock = ManualClock()) async
    -> (RemoteScreen, Peer, Task<Void, Never>) {
    let peer: Peer = switch stage {
    case .banner: Peer()
    case .authentication: Peer(greeting)
    case .image: Peer(success + setup(1, 1))
    }
    let screen = RemoteScreen(link: peer, clock: clock)
    let run = Task { await screen.start() }
    if stage != .banner {
        #expect(await screen.next() == .passwordRequired)
        await submit(screen)
    }
    if stage == .image {
        #expect(await screen.next() == .connected(width: 1, height: 1))
        await peer.feed(update(raw(1, 1, [1])))
        #expect(await screen.next() == frame(1, 1, [1]))
        await peer.waitForOutput(6)
    }
    await peer.waitForRead()
    return (screen, peer, run)
}

private func checkEnd(_ expected: ScreenEnd, _ screen: RemoteScreen, _ peer: Peer,
                      _ run: Task<Void, Never>, at location: SourceLocation = #_sourceLocation) async {
    let end = await screen.next()
    #expect(end == .closed(expected), sourceLocation: location)
    await run.value
    #expect(await screen.next() == nil, sourceLocation: location)
    #expect(await peer.closes == 1, sourceLocation: location)
}

@Test func retainedRouteLossBeforeReadFailure() async {
    for stage in [Stage.banner, .image] {
        for eof in [false, true] {
            let (screen, peer, run) = await suspendedRead(stage)
            if eof { await peer.completeRead([], retaining: .routeLost) }
            else { await peer.invalidate(.routeLost) }
            await checkEnd(.routeLost, screen, peer, run)
        }
    }
}

@Test func retainedRouteLossBeforeWriteFailure() async {
    for password in [true, false] {
        let screen: RemoteScreen, peer: Peer, run: Task<Void, Never>
        if password {
            peer = Peer(greeting)
            screen = RemoteScreen(link: peer, clock: ManualClock())
            run = Task { await screen.start() }
            #expect(await screen.next() == .passwordRequired)
            await peer.gate(true)
            await submit(screen)
        } else {
            (screen, peer, run) = await suspendedRead(.image)
            await peer.gate(true)
            await screen.send(.key(keysym: 65, pressed: true))
        }
        await peer.waitForWrite()
        // Only the writer wakes. A connected reader cannot resume until close.
        await peer.retainLoss(.routeLost)
        await peer.gate(false)
        await checkEnd(.routeLost, screen, peer, run)
    }
}

private func checkSpecificEnds(with loss: LinkLoss) async {
    for reason in [ScreenEnd.closedByOwner, .background, .protocolError, .authenticationFailed,
                   .cancelled, .timeout, .inputOverflow] {
        let clock = ManualClock()
        let stage: Stage = switch reason {
        case .authenticationFailed: .authentication
        case .inputOverflow: .image
        default: .banner
        }
        let (screen, peer, run) = await suspendedRead(stage, clock: clock)
        switch reason {
        case .authenticationFailed: await peer.completeRead(u32(1), retaining: loss)
        case .protocolError: await peer.completeRead(Bytes(repeating: 0, count: 12), retaining: loss)
        case .inputOverflow:
            let input = RemoteInput.key(keysym: 65, pressed: true)
            await peer.gate(true)
            await screen.send(input)
            await peer.waitForWrite()
            await peer.retainLoss(loss)
            for _ in 0...256 { await screen.send(input) }
        default:
            await peer.retainLoss(loss)
            switch reason {
            case .closedByOwner: await screen.close()
            case .background: await screen.background()
            case .timeout: await clock.advance(.seconds(30))
            default: await screen.cancel()
            }
        }
        await checkEnd(loss == .hostKeyMismatch ? .hostKeyMismatch : reason, screen, peer, run)
    }
}

@Test func retainedRouteLossKeepsSpecificEnds() async {
    await checkSpecificEnds(with: .routeLost)
}

@Test func retainedMismatchOverridesOtherEnds() async {
    await checkSpecificEnds(with: .hostKeyMismatch)
    let (screen, peer, run) = await suspendedRead(.image)
    await peer.invalidate(.hostKeyMismatch)
    await checkEnd(.hostKeyMismatch, screen, peer, run)
    #expect(!ScreenEnd.hostKeyMismatch.canRetry)
}

@Test func mismatchReportedBeforePublicationWins() async {
    let (screen, peer, run) = await suspendedRead(.banner)
    await peer.afterNextLossSnapshot {
        // The snapshot is already stale, but the actor hears the mismatch
        // before it can resume finish() and publish the owner's departure.
        await peer.retainLoss(.hostKeyMismatch)
        await screen.linkLost(.hostKeyMismatch)
    }
    await screen.close()
    await checkEnd(.hostKeyMismatch, screen, peer, run)
}

@Test func delayedLossCannotReplaceOrRepeatEnd() async {
    let (screen, peer, run) = await suspendedRead(.banner)
    await screen.close()
    await screen.linkLost(.routeLost)
    #expect(await screen.next() == .closed(.closedByOwner))
    await screen.linkLost(.hostKeyMismatch)
    await run.value
    #expect(await screen.next() == nil)
    #expect(await peer.closes == 1)
}

@Test func readFailureWithoutRetainedLoss() async {
    for stage in [Stage.banner, .image] {
        for eof in [false, true] {
            let (screen, peer, run) = await suspendedRead(stage)
            if eof { await peer.completeRead([], retaining: nil) }
            else { await peer.fail("channel failed") }
            await checkEnd(stage == .banner && eof ? .unreachable : .dropped, screen, peer, run)
        }
    }
}

@Test func retainedVisitReasonsOnlyExplainGenericFailures() async {
    for loss in [LinkLoss.machineRemoved, .identityReplaced, .timeout, .cancelled] {
        for stage in [Stage.banner, .image] {
            let (screen, peer, run) = await suspendedRead(stage)
            if stage == .banner { await peer.completeRead([], retaining: loss) }
            else { await peer.invalidate(loss) }
            await checkEnd(loss.reason, screen, peer, run)
        }
        await checkSpecificEnds(with: loss)
        #expect(loss.reason.canRetry == (loss == .timeout))
    }
}

/// Every pair of causes with the screen open, in both orders. A loss on record that the motor has
/// not heard of gives way to what the motor accepts itself (RL3), and explains only a generic
/// failure (RL1, RL2). Another key wins until the end is published (RL4), and nothing after (RL5).
private enum OpenCause: CaseIterable {
    case mismatch, withdrawn, routeLost, deadline, cancelled, refused, dropped

    var loss: LinkLoss? {
        switch self {
        case .mismatch: .hostKeyMismatch
        case .withdrawn: .machineRemoved
        case .routeLost: .routeLost
        case .deadline, .cancelled, .refused, .dropped: nil
        }
    }

    var end: ScreenEnd {
        switch self {
        case .deadline: .timeout
        case .cancelled: .cancelled
        case .refused: .authenticationFailed
        case .dropped: .dropped
        default: loss!.reason
        }
    }

    func occurs(at stage: Stage) -> Bool {
        switch self {
        case .refused: stage == .authentication
        // The count ends when the connection is complete.
        case .deadline: stage != .image
        default: true
        }
    }
}

@Test(.timeLimit(.minutes(1))) func everyPairOfCausesWithTheScreenOpen() async {
    var checked = 0
    for stage in [Stage.banner, .authentication, .image] {
        for first in OpenCause.allCases where first.occurs(at: stage) {
            for second in OpenCause.allCases where second != first && second.occurs(at: stage) {
                let clock = ManualClock()
                let (screen, peer, run) = await suspendedRead(stage, clock: clock)
                await peer.holdClose(true)
                for cause in [first, second] {
                    switch cause {
                    case .mismatch, .withdrawn, .routeLost:
                        // The link keeps its first cause, except for another key.
                        if await peer.loss == nil || cause == .mismatch { await peer.retainLoss(cause.loss!) }
                    case .cancelled: Task { await screen.cancel() }
                    case .deadline: Task { await clock.advance(.seconds(30)) }
                    case .refused where cause == first || first.loss != nil:
                        await peer.completeRead(u32(1), retaining: await peer.loss)
                    case .dropped where cause == first || first.loss != nil:
                        await peer.fail("channel failed")
                    case .refused, .dropped: break // The motor no longer reads.
                    }
                    // The end is out, and the link is still closing.
                    if cause.loss == nil { await peer.waitForClose() }
                }
                // Two losses: the motor hears of them now. After an end, it hears in vain.
                if second.loss != nil {
                    let loss = await peer.loss!
                    Task { await screen.linkLost(loss) }
                    await peer.waitForClose()
                }
                let expected: OpenCause = if first.loss == nil { first }
                    else if first == .mismatch || second == .mismatch { .mismatch }
                    else if second.loss != nil || second == .dropped { first }
                    else { second }
                let end = await screen.next()
                #expect(end == .closed(expected.end), "\(stage): \(first) → \(second)")
                await peer.holdClose(false)
                await run.value
                #expect(await screen.next() == nil)
                #expect(await peer.closes == 1)
                checked += 1
            }
        }
    }
    #expect(checked == 30 + 42 + 20)
}
