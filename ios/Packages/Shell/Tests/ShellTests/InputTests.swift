import Foundation
import Synchronization
import Testing
@testable import Shell

extension TerminalSession {
    func takeWrite(bracketed: Bool = false) async -> PTYWrite? {
        let captured = Mutex<PTYWrite?>(nil)
        await transmitNext(whenReady: { true }, bracketed: { bracketed }) { write in
            captured.withLock { $0 = write }
        }
        return captured.withLock { $0 }
    }
}

private let six = "a\nb\nc\nd\ne\nf"

@Test func pasteTable() async throws {
    let session = TerminalSession()
    let lease = await session.move(to: SceneID())
    for breaks in [["\n"], ["\r\n"], ["\r"], ["\r\n", "\n", "\r"]] {
        for count in [5, 6] {
            for terminated in [true, false] {
                for bracketed in [true, false] {
                    let pieces = ["ç🍏", "", "a", "", "b", "c"].prefix(count)
                    var text = ""
                    for (i, piece) in pieces.enumerated() {
                        text += piece
                        if terminated || i < count - 1 { text += breaks[i % breaks.count] }
                    }
                    var expected = pieces.joined(separator: "\r") + (terminated ? "\r" : "")
                    if bracketed { expected = "\u{1b}[200~" + expected + "\u{1b}[201~" }
                    let decision = try await session.preparePaste(text, lease: lease)
                    let value: SafePaste
                    switch decision {
                    case .ask(let request):
                        #expect(count == 6)
                        #expect(request.lineCount == count)
                        #expect(await session.takeWrite() == nil)
                        let approved = try await session.decide(request, allow: true, lease: lease)
                        value = try #require(approved)
                        await #expect(throws: InputError.spent) {
                            _ = try await session.decide(request, allow: true, lease: lease)
                        }
                    case .ready(let safe):
                        #expect(count == 5)
                        value = safe
                    case .ignored:
                        Issue.record("missing paste")
                        return
                    }
                    try await session.paste(value, lease: lease)
                    await #expect(throws: InputError.spent) { try await session.paste(value, lease: lease) }
                    #expect(await session.takeWrite(bracketed: bracketed) == .bytes(bytes(expected)))
                    #expect(await session.takeWrite() == nil)
                }
            }
        }
    }
}

@Test func controlsAndCancellation() async throws {
    let session = TerminalSession()
    let lease = await session.move(to: SceneID())
    guard case .ignored = try await session.preparePaste("", lease: lease),
          case .ask(let request) = try await session.preparePaste(six, lease: lease),
          case .ignored = try await session.preparePaste("other", lease: lease)
    else { Issue.record("unexpected prompt"); return }
    #expect(try await session.decide(request, allow: false, lease: lease) == nil)
    await #expect(throws: InputError.spent) { _ = try await session.decide(request, allow: true, lease: lease) }
    let text = "\0a\u{4}b\u{5}c\u{8}d\u{1b}[201~e\u{7f}\t"
    guard case .ready(let value) = try await session.preparePaste(text, lease: lease)
    else { Issue.record("missing paste"); return }
    try await session.paste(value, lease: lease)
    #expect(await session.takeWrite(bracketed: true) == .bytes(bytes("\u{1b}[200~ a b c d [201~e \t\u{1b}[201~")))
    #expect(await session.takeWrite() == nil)
}

@Test func typedInputAndLatestGrid() async throws {
    for unsafe in ["", "a\rb", "a\nb", "\u{1b}", "\u{7f}", "\u{9d}", "\u{2028}", "\u{2029}", "\0"] {
        #expect(KeyStroke.text(unsafe) == nil)
    }
    let session = TerminalSession()
    let lease = await session.move(to: SceneID())
    let text = try #require(KeyStroke.text("ç🍎"))
    let interrupt = try #require(KeyStroke.control("c"))
    for key in [text, .enter, .escape, interrupt] { try await session.write(key, lease: lease) }
    for expected in [bytes("ç🍎"), [13], [27], [3]] {
        #expect(await session.takeWrite() == .bytes(expected))
    }
    for n in 80...150 { try await session.resize(Grid(columns: n, rows: 24), lease: lease) }
    #expect(await session.takeWrite() == .resize(Grid(columns: 150, rows: 24)))
    #expect(await session.takeWrite() == nil)
}

@Test func staleAuthority() async throws {
    let id = SessionID()
    let session = TerminalSession(id: id)
    let scene = SceneID()
    let old = await session.move(to: scene)
    guard case .ready(let ready) = try await session.preparePaste("short", lease: old),
          case .ask(let request) = try await session.preparePaste(six, lease: old)
    else { Issue.record("missing paste"); return }
    try await session.write(.enter, lease: old)
    try await session.resize(Grid(columns: 90, rows: 25), lease: old)
    let current = await session.move(to: SceneID())
    await #expect(throws: InputError.stale) { try await session.write(.enter, lease: old) }
    await #expect(throws: InputError.stale) { try await session.resize(Grid(), lease: old) }
    await #expect(throws: InputError.spent) { try await session.paste(ready, lease: current) }
    await #expect(throws: InputError.spent) { _ = try await session.decide(request, allow: true, lease: current) }
    #expect(await session.takeWrite() == nil)
    for target in [TerminalSession(id: id), TerminalSession()] {
        let other = await target.move(to: scene)
        await #expect(throws: InputError.stale) { try await target.write(.enter, lease: old) }
        await #expect(throws: InputError.spent) { try await target.paste(ready, lease: other) }
        await #expect(throws: InputError.spent) { _ = try await target.decide(request, allow: true, lease: other) }
        #expect(await target.takeWrite() == nil)
    }
    try await session.write(.escape, lease: current)
    #expect(await session.takeWrite() == .bytes(esc))
    let returned = await session.move(to: scene)
    await #expect(throws: InputError.stale) { try await session.write(.escape, lease: old) }
    await session.detach(scene)
    await #expect(throws: InputError.stale) { try await session.write(.escape, lease: returned) }
    await session.close()
    await #expect(throws: InputError.closed) { try await session.write(.escape, lease: returned) }
}

@Test func recheckAtSendAndOneWriter() async throws {
    for action in 0...2 {
        for operation in 0...2 {
            let session = TerminalSession()
            let scene = SceneID()
            let lease = await session.move(to: scene)
            switch operation {
            case 0: try await session.write(.enter, lease: lease)
            case 1: try await session.resize(Grid(), lease: lease)
            default:
                guard case .ready(let safe) = try await session.preparePaste("a", lease: lease)
                else { Issue.record("missing paste"); return }
                try await session.paste(safe, lease: lease)
            }
            try await session.write(.escape, lease: lease)
            await session.transmitNext(whenReady: {
                #expect(await session.takeWrite() == nil)
                switch action {
                case 0: _ = await session.move(to: SceneID())
                case 1: await session.detach(scene)
                default: await session.close()
                }
                return true
            }, bracketed: { false }) { _ in Issue.record("revoked input reached PTY") }
            #expect(await session.takeWrite() == nil)
        }
    }
}

@Test func saturationAndFinalStderr() async throws {
    for block in [Array(repeating: UInt8(65), count: 4096), bytes(String(repeating: "\u{1b}]52;;\u{7}", count: 32))] {
        let session = TerminalSession()
        let lease = await session.move(to: SceneID())
        var accepted = 0
        while accepted < 1024, await session.offer(.stdout(block)) { accepted += 1 }
        let cost = block.count == 4096 ? 4096 + 64 : 32 * 64
        #expect((1_048_576..<(1_048_576 + cost)).contains(cost * accepted))
        try await session.write(.escape, lease: lease)
        try await session.resize(Grid(), lease: lease)
        #expect(await session.takeWrite() == .bytes(esc))
        #expect(await session.takeWrite() == .resize(Grid()))
        let events = block.count == 4096 ? accepted : accepted * 32
        var valid = 0
        for _ in 0..<events {
            switch await session.next() {
            case .output(block)? where block.count == 4096: valid += 1
            case .copy("", _)? where block.count != 4096: valid += 1
            default: break
            }
        }
        #expect(valid == events)
        #expect(await session.offer(.stderr(bytes("end"))))
        await session.end(.remoteSignal("TERM"))
        await session.close()
        #expect(await session.next() == .output(bytes("end")))
        for _ in 0..<2 { #expect(await session.next() == .ended(.remoteSignal("TERM"))) }
        #expect(await session.offer(.stdout([1])) == false)
    }
}

@Test func typedEndAndWaitingReader() async {
    for reason: EndReason in [.remoteExit(0), .remoteExit(2), .dropped, .hostKeyMismatch, .closedByOwner] {
        let session = TerminalSession()
        async let first = session.next()
        if reason == .closedByOwner { await session.close() } else { await session.end(reason) }
        let end = await first
        #expect(end == .ended(reason))
        // A screen that arrives late still learns why.
        for _ in 0..<2 { #expect(await session.next() == .ended(reason)) }
    }
}

@Test func anAbandonedReaderDoesNotEndTheSession() async {
    let session = TerminalSession()
    for _ in 0..<20 {
        let returned = Mutex(false)
        let abandoned = Task {
            _ = await session.next()
            returned.withLock { $0 = true }
        }
        await Task.yield()
        abandoned.cancel()
        for _ in 0..<200 where !returned.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(1)) }
        guard returned.withLock({ $0 }) else { Issue.record("the cancelled reader still waits"); return }
        async let next = session.next()
        await Task.yield()
        #expect(await session.offer(.stdout([65])))
        #expect(await next == .output([65]))
    }
}

extension TerminalSession {
    enum Handover: CaseIterable { case replaced, nextFirst, outputFirst, outputThenCancel }

    /// Runs inside one turn of the actor. Nothing the cancelled reader does can come between.
    func handOver(_ old: Task<SessionEvent?, Never>, _ order: Handover) async -> SessionEvent? {
        switch order {
        case .replaced: break // No cancellation at all.
        case .nextFirst: old.cancel()
        case .outputFirst:
            old.cancel()
            _ = offer(.stdout([65]))
        case .outputThenCancel:
            _ = offer(.stdout([65]))
            old.cancel()
        }
        return await next()
    }
}

@Test(arguments: TerminalSession.Handover.allCases)
func theNextReaderLosesNothing(order: TerminalSession.Handover) async {
    for ends in [false, true] {
        let session = TerminalSession()
        let old = Task { await session.next() }
        while await !session.hasReader { await Task.yield() }
        let new = Task { await session.handOver(old, order) }
        #expect(await old.value == nil)
        if order == .nextFirst || order == .replaced {
            // The new reader waits by now: replacing and waiting share one turn.
            if ends { await session.end(.remoteExit(3)) } else { #expect(await session.offer(.stdout([65]))) }
            #expect(await new.value == (ends ? .ended(.remoteExit(3)) : .output([65])))
        } else {
            #expect(await new.value == .output([65]))
        }
        await session.end(.remoteExit(3))
        #expect(await session.next() == .ended(.remoteExit(3)))
    }
}

extension TerminalSession {
    /// Output wakes the reader, which has not run yet when the rest of this turn happens.
    func wakeThenCancel(_ old: Task<SessionEvent?, Never>) {
        #expect(offer(.stdout([65])))
        old.cancel()
    }
    func wakeThenReplace() async -> SessionEvent? {
        #expect(offer(.stdout([65])))
        #expect(offer(.stderr([66])))
        return await next()
    }
}

@Test func aWokenReaderLeavesTheOutputItNoLongerOwns() async {
    for replaced in [false, true] {
        let session = TerminalSession()
        let old = Task { await session.next() }
        while await !session.hasReader { await Task.yield() }
        if replaced { #expect(await session.wakeThenReplace() == .output([65])) } else { await session.wakeThenCancel(old) }
        #expect(await old.value == nil)
        await session.end(.dropped) // Lost output shows up as an early end, not as a wait.
        #expect(await session.next() == .output([replaced ? 66 : 65]))
    }
}

@Test func manyReadersGetEverythingOnce() async {
    let session = TerminalSession()
    let total = 400
    @Sendable func number(_ data: [UInt8]) -> Int { Int(String(decoding: data, as: UTF8.self)) ?? -1 }
    var readers: [Task<[Int], Never>] = []
    for round in 0..<40 {
        let previous = readers.last
        readers.append(Task {
            var seen: [Int] = []
            while case .output(let data)? = await session.next() { seen.append(number(data)) }
            return seen
        })
        for n in (round * 10)..<(round * 10 + 10) {
            #expect(await session.offer(n.isMultiple(of: 2) ? .stdout(bytes("\(n)")) : .stderr(bytes("\(n)"))))
            if n % 10 == 5 && round.isMultiple(of: 2) { previous?.cancel() }
        }
    }
    await session.end(.dropped)
    // Earlier readers may still be reading; the last word belongs to whoever replaced them.
    var seen: [Int] = []
    for reader in readers {
        let own = await reader.value
        #expect(own == own.sorted())
        seen += own
    }
    while case .output(let data)? = await session.next() { seen.append(number(data)) }
    #expect(seen.sorted() == Array(0..<total))
    #expect(await session.next() == .ended(.dropped))
}

@Test func aFullQueueResumesWithTheNextReader() async {
    let session = TerminalSession()
    var sent = 0
    while await session.offer(.stdout([UInt8(65 + sent % 26)] + Array(repeating: 0x41, count: 4095))) { sent += 1 }
    let stopped = Task { await session.next() }
    stopped.cancel()
    var received = await stopped.value == nil ? 0 : 1
    var signal = session.readable.makeAsyncIterator()
    while received < sent {
        guard case .output(let data)? = await session.next() else { Issue.record("output lost"); return }
        #expect(data[0] == UInt8(65 + received % 26))
        received += 1
    }
    #expect(await session.offer(.stdout([66])))
    #expect(await session.next() == .output([66]))
    await session.end(.dropped)
    #expect(await signal.next() != nil, "Access was never told to resume")
}

@Test func movingTheSessionKeepsItsReader() async throws {
    let session = TerminalSession()
    let scene = SceneID()
    let old = await session.move(to: SceneID())
    let reading = Task { await session.next() }
    while await !session.hasReader { await Task.yield() }
    let current = await session.move(to: scene)
    await #expect(throws: InputError.stale) { try await session.write(.enter, lease: old) }
    try await session.write(.escape, lease: current)
    #expect(await session.takeWrite() == .bytes(esc))
    #expect(await session.hasReader)
    #expect(await session.offer(.stdout([65])))
    #expect(await reading.value == .output([65]))
    // Output that arrives with nobody reading waits for the next reader.
    #expect(await session.offer(.stderr([66])))
    await session.detach(scene)
    #expect(await session.offer(.stdout([67])))
    #expect(await session.next() == .output([66]))
    #expect(await session.next() == .output([67]))
}

@Test func gridChangesDuringBackpressure() async throws {
    let session = TerminalSession()
    let lease = await session.move(to: SceneID())
    try await session.resize(Grid(), lease: lease)
    let latest = Grid(columns: 110, rows: 35, widthPixels: 800, heightPixels: 480)
    let sent = Mutex<[PTYWrite]>([])
    await session.transmitNext(whenReady: {
        try? await session.resize(latest, lease: lease)
        return true
    }, bracketed: { false }) { write in sent.withLock { $0.append(write) } }
    #expect(sent.withLock { $0 } == [.resize(latest)])
    #expect(await session.takeWrite() == nil)
    await #expect(throws: InputError.invalidGrid) { try await session.resize(Grid(rows: 0), lease: lease) }
}

@Test func sixelAndOtherDeviceControls() async {
    for start: [UInt8] in [[27, 80], [0x90]] {
        let input = bytes("A") + start + bytes("1;2q#1~\u{1b}\\B")
        let result = await observe(input.map { [$0] })
        // The emulator prints a raw 90 and what follows, so there is no image to remove.
        #expect(result.output == (start.count == 1 ? input : [65, 66]))
    }
    let ordinary = bytes("\u{1b}P$qm\u{1b}\\\u{1b}]2;title\u{7}after")
    #expect(await observe([ordinary]).output == ordinary)
}

private final class Tally: Sendable { let count = Mutex(0) }

/// The pump of Access waits on this, and must hear of what is already queued.
@Test func theWriterIsToldOfEveryInput() async throws {
    let session = TerminalSession()
    let lease = await session.move(to: SceneID())
    let told = Tally()
    let pump = Task { for await _ in session.writable { told.count.withLock { $0 += 1 } } }
    func wait(for count: Int) async {
        for _ in 0..<2000 where told.count.withLock({ $0 }) < count { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(told.count.withLock { $0 } == count)
    }
    try await session.write(.enter, lease: lease)
    await wait(for: 1)
    try await session.write(.escape, lease: lease)
    await wait(for: 2)
    // One input is left after this one, so the pump is told again, and not after the last.
    #expect(await session.takeWrite() == .bytes([13]))
    await wait(for: 3)
    #expect(await session.takeWrite() == .bytes(esc))
    #expect(await session.takeWrite() == nil)
    await session.close()
    await pump.value // The stream finishes with the Session.
    #expect(told.count.withLock { $0 } == 3)
}

/// Access has no way to send any more. What it delivered before stays, and so does the
/// reason, when the reader of Access got to say it first.
@Test func aConnectionThatCannotSendKeepsWhatItDelivered() async throws {
    for reason: EndReason? in [nil, .remoteExit(3)] {
        let session = TerminalSession()
        let lease = await session.move(to: SceneID())
        try await session.write(.enter, lease: lease)
        try await session.write(.escape, lease: lease)
        await session.transmitNext(whenReady: {
            #expect(await session.offer(.stderr(bytes("last words"))))
            if let reason { await session.end(reason) }
            return false
        }, bracketed: { false }) { _ in Issue.record("sent without a connection") }
        #expect(await session.takeWrite() == nil)
        await session.close() // Too late to be the reason. Without one it shows as another end, not as a wait.
        #expect(await session.next() == .output(bytes("last words")))
        for _ in 0..<2 { #expect(await session.next() == .ended(reason ?? .dropped)) }
    }
}

@Test func aNewPasteReplacesTheOneApproved() async throws {
    for text in ["b", six] {
        let session = TerminalSession()
        let lease = await session.move(to: SceneID())
        guard case .ready(let old) = try await session.preparePaste("a", lease: lease) else { Issue.record("missing paste"); return }
        _ = try await session.preparePaste(text, lease: lease)
        await #expect(throws: InputError.self) { try await session.paste(old, lease: lease) }
        #expect(await session.takeWrite() == nil)
    }
}
