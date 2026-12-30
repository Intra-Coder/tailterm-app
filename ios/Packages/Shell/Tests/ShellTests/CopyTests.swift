import Foundation
import Synchronization
import Testing
@testable import Shell

/// One Session on screen, with a clipboard that only counts.
private final class Scene {
    let count = Counter()
    let watch: CopyWatch
    let session: TerminalSession
    var copies: CopyRequests
    var lease: Lease

    final class Counter: Sendable {
        let value = Mutex(0)
        func bump() { value.withLock { $0 += 1 } }
    }

    init() async {
        watch = CopyWatch { [count] in count.value.withLock { $0 } }
        session = TerminalSession(copies: watch)
        copies = CopyRequests(watch)
        lease = await session.move(to: SceneID())
        watch.setInUse(true)
    }

    /// As the Machine sends it, through the real filter.
    func send(_ text: String) async {
        #expect(await session.offer(.stdout(bytes("\u{1b}]52;c;\(Array(text.utf8).base64)\u{7}"))))
    }
    /// As the app applies it. A change of the clipboard by the Machine is not the owner's.
    func apply(as lease: Lease?) async -> String? {
        while let event = await session.next() {
            guard case .copy(let text, let origin) = event else { continue }
            let result = copies.received(text, from: origin, lease: lease)
            if result != nil { watch.write { count.bump() } }
            return result
        }
        Issue.record("no copy")
        return nil
    }
}

private extension [UInt8] {
    var base64: String { Data(self).base64EncodedString() }
}

/// As in Android, no key has to come first: a selection with the mouse in tmux is neither a key nor a paste.
@Test func aCopyFromAMouseSelectionIsWrittenAtOnce() async {
    let f = await Scene()
    #expect(await f.session.offer(.stdout(bytes("\u{1b}[?1002h\u{1b}[?1006h"))))
    await f.send("selected")
    #expect(await f.apply(as: f.lease) == "selected")
    #expect(f.copies.waiting == nil)
}

/// One key, a lot of output, and the copy only at the end.
@Test func aCopyAtTheEndOfALongCommandIsWrittenAtOnce() async throws {
    let f = await Scene()
    try await f.session.write(.enter, lease: f.lease)
    for row in 0..<2_000 {
        #expect(await f.session.offer(.stdout(bytes("row \(row)\r\n"))))
        _ = await f.session.next()
    }
    await f.send("result")
    #expect(await f.apply(as: f.lease) == "result")
    #expect(f.copies.waiting == nil)
}

/// The first one changes the clipboard after the second was produced. That change is the Machine's.
@Test func copiesInARowAreAllWrittenInOrder() async {
    let f = await Scene()
    for text in ["one", "two", "two", ""] { await f.send(text) }
    #expect(await f.apply(as: f.lease) == "one")
    #expect(await f.apply(as: f.lease) == "two")
    #expect(await f.apply(as: f.lease) == "two")
    #expect(await f.apply(as: f.lease) == "")
    #expect(f.copies.waiting == nil)
}

@Test func aDirectCopyReplacesTheOneThatWaits() async {
    let f = await Scene()
    f.watch.setInUse(false)
    await f.send("old")
    #expect(await f.apply(as: f.lease) == nil)
    #expect(f.copies.waiting == "old")
    f.watch.setInUse(true)
    await f.send("direct")
    #expect(await f.apply(as: f.lease) == "direct")
    #expect(f.copies.takeWaiting() == nil)
}

@Test func emptyTextNeverWaits() async {
    let f = await Scene()
    f.watch.setInUse(false)
    await f.send("")
    #expect(await f.apply(as: f.lease) == nil)
    #expect(f.copies.waiting == nil)
}

/// A hidden tab, a locked device and a suspended app are the same here: out of use.
@Test func aCopyProducedOutOfUseWaits() async {
    let f = await Scene()
    f.watch.setInUse(false)
    await f.send("hidden")
    #expect(await f.apply(as: f.lease) == nil)
    #expect(f.copies.waiting == "hidden")
    // Produced out of use, applied after the return.
    await f.send("on return")
    f.watch.setInUse(true)
    #expect(await f.apply(as: f.lease) == nil)
    #expect(f.copies.waiting == "on return")
}

@Test func anInterruptionBetweenProductionAndUseMakesItWait() async {
    let f = await Scene()
    await f.send("before")
    f.watch.setInUse(false)
    f.watch.setInUse(true)
    #expect(await f.apply(as: f.lease) == nil)
    #expect(f.copies.waiting == "before")
    await f.send("now")
    f.watch.setInUse(true)  // still the same period
    #expect(await f.apply(as: f.lease) == "now")
}

@Test func anotherWindowMakesItWait() async {
    let f = await Scene()
    await f.send("moved")
    f.lease = await f.session.move(to: SceneID())
    #expect(await f.apply(as: f.lease) == nil)
    #expect(f.copies.waiting == "moved")
    await f.send("may not write")
    #expect(await f.apply(as: nil) == nil)
    #expect(f.copies.takeWaiting() == "may not write")
    // Nobody had the Session when it was produced, and nobody has it now.
    let nobody = CopyOrigin(session: SessionID(), lease: nil, number: 9, moment: f.watch.now)
    #expect(f.copies.received("nobody", from: nobody, lease: nil) == nil)
}

@Test func whatTheOwnerCopiedMeanwhileStays() async {
    let f = await Scene()
    await f.send("remote")
    f.count.bump()
    #expect(await f.apply(as: f.lease) == nil)
    #expect(f.copies.waiting == "remote")
}

@Test func onlyTheLatestOfTwoLateCopiesStays() async {
    let f = await Scene()
    f.watch.setInUse(false)
    await f.send("first")
    await f.send("second")
    #expect(await f.apply(as: f.lease) == nil)
    #expect(await f.apply(as: f.lease) == nil)
    #expect(f.copies.waiting == "second")
    // An older origin never replaces a newer one, and one without an origin is never applied.
    let old = CopyOrigin(session: SessionID(), lease: f.lease, number: 1, moment: f.watch.now)
    #expect(f.copies.received("first", from: old, lease: f.lease) == nil)
    #expect(f.copies.waiting == "second")
    f.watch.setInUse(true)
    #expect(f.copies.received("unknown", from: nil, lease: f.lease) == nil)
    #expect("\(f.copies)" == "CopyRequests")
}
