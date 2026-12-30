import FileBrowser
import FileListing
import Foundation
@testable import Preview
import Synchronization
import Testing

/// Every path fails until `heal`. A held step waits for `release`, not for time.
private actor Machine: PreviewDownloads {
    enum Step { case stat, start, bytes }
    var stats: [String: Int] = [:]
    var held: Step?
    var waiting = false
    private var failing = true
    private var gate: CheckedContinuation<Void, Never>?

    func stat(_ path: RemotePath) async throws(FileError) -> Entry? {
        let name = Array(path.bytes.split(separator: 47).last ?? [])
        stats[String(decoding: name, as: UTF8.self), default: 0] += 1
        await pause(.stat)
        if failing, held == nil { throw .missing }
        return Entry(name: name, kind: .file, size: 10)
    }

    func preview(_ path: RemotePath, limit: UInt64,
                 accept: @escaping @Sendable (UInt64) async -> Bool) async throws(ImageFailure) -> URL {
        await pause(.start)
        guard await accept(1) else { throw .dropped }
        await pause(.bytes)
        if failing { throw .failed }
        return URL(string: "file:///copy.png")!
    }

    private func pause(_ step: Step) async {
        guard held == step else { return }
        waiting = true
        await withCheckedContinuation { gate = $0 }
    }

    func hold(_ step: Step) { held = step }
    func heal() { failing = false }
    func release() {
        held = nil
        waiting = false
        gate?.resume()
        gate = nil
    }
    func clear() async -> Bool { false }
}

/// A session whose 300 ms end only when the test releases them.
private final class Fixture: Sendable {
    let machine = Machine()
    let gate = RetryGate()
    let parser = ParseGate()
    let now = Mutex(ContinuousClock.now)
    let seen = Mutex<[PreviewState]>([])

    func session() -> MarkdownPreview {
        var clock = RetryClock()
        clock.now = { self.now.withLock { $0 } }
        clock.sleep = gate.sleep
        return MarkdownPreview(at: markdown, downloads: machine, clock: clock, analyze: parser.analyze) { state in
            self.seen.withLock { $0.append(state) }
        }
    }

    /// Every state published for the image since the last call, without repetitions.
    func states(of image: PreviewImage) -> [ImageState] {
        let published = seen.withLock { seen in
            defer { seen.removeAll() }
            return seen.map { $0.image(image) }
        }
        return published.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    /// End the wait that is pending now and return once the session has dealt with it.
    func endWait(_ session: MarkdownPreview, number: Int = 1) async throws {
        let wait = await session.delay
        try await until { await gate.deadlines.count == number }
        await gate.release()
        await wait?.value
    }
}

private func fail(_ image: PreviewImage, in session: MarkdownPreview) async throws {
    await session.request(image)
    try await until { await session.state.image(image) == .unavailable(.missing) }
}

/// The nth check of the image has started and nothing is left running.
private func finished(_ check: Int, in session: MarkdownPreview, _ machine: Machine) async throws {
    try await until {
        guard await machine.stats == ["a.png": check] else { return false }
        return await session.running.isEmpty
    }
}

private let ready = ImageState.ready(URL(string: "file:///copy.png")!)

@Test(arguments: ["unrequested", "failed", "edited"]) func reconnectCancelsRetry(after: String) async throws {
    let fixture = Fixture()
    let session = fixture.session(), machine = fixture.machine
    let old = try await show(session).images[0]
    try await fail(old, in: session)
    let image = try await show(session, "novo ![](a.png)").images[0]
    await session.request(image)
    let wait = await session.delay
    try await until { await fixture.gate.deadlines.count == 1 }

    await session.reconnect()
    // The new connection may fail too, and another edit may start a wait of its own.
    if after != "unrequested" { try await fail(image, in: session) }
    if after == "edited" {
        await session.request(try await show(session, "mais ![](a.png)").images[0])
        try await until { await fixture.gate.deadlines.count == 2 }
    }
    await fixture.gate.release()
    await wait?.value

    // The old wait ended and must not read anything by itself.
    #expect(await session.running.isEmpty)
    #expect(await session.state.image(image) == (after == "unrequested" ? .idle : .unavailable(.missing)))
    #expect(await !session.state.recheckedByEdit(image))
    #expect(await machine.stats == ["a.png": after == "unrequested" ? 1 : 2])
    if after == "edited" {
        try await fixture.endWait(session, number: 2)
        try await finished(3, in: session, machine)
    }
}

@Test func removedPathIsNotRetried() async throws {
    let fixture = Fixture()
    let session = fixture.session(), machine = fixture.machine
    let images = try await show(session, "![](a.png) ![](b.png) ![](c.png)").images
    for image in images { try await fail(image, in: session) }

    // Both asked for during the wait. One leaves on the next edit, another while it is analyzed.
    _ = try await show(session, "um ![](a.png) ![](b.png) ![](c.png)")
    for image in await session.state.document?.images ?? [] { await session.request(image) }
    let old = await session.delay
    let middle = try await show(session, "dois ![](a.png) ![](b.png)")
    await session.edit("hold ![](a.png)")
    try await until { await fixture.parser.waiting }
    for image in middle.images { await session.request(image) }
    await fixture.parser.release()
    await session.settled()
    for image in images.dropFirst() { #expect(await session.state.image(image) == .idle) }

    await machine.heal()
    try await until { await fixture.gate.deadlines.count == 3 }
    let last = await session.delay
    for _ in 1...3 { await fixture.gate.release() }
    await old?.value
    await last?.value
    try await until { await session.state.image(images[0]) == ready }
    for image in images.dropFirst() { #expect(await session.state.image(image) == .idle) }
    #expect(await machine.stats == ["a.png": 2, "b.png": 1, "c.png": 1])
}

@Test(arguments: [true, false]) func recheckKeepsFailure(whileWaiting: Bool) async throws {
    let fixture = Fixture()
    let session = fixture.session(), machine = fixture.machine
    let old = try await show(session).images[0]
    #expect(fixture.states(of: old) == [.idle])
    try await fail(old, in: session)
    #expect(fixture.states(of: old) == [.queued, .starting, .unavailable(.missing)])
    let missing = ImageState.unavailable(.missing)

    // The same answer again. Asked for before or after the wait, only the failure shows.
    let image = try await show(session, "um ![](a.png)").images[0]
    if whileWaiting { await session.request(image) }
    try await fixture.endWait(session)
    await session.request(image)
    try await finished(2, in: session, fixture.machine)
    #expect(fixture.states(of: image) == [missing])

    // Known metadata is not a byte. The first byte shows progress, and then the result.
    await machine.hold(.start)
    let next = try await show(session, "dois ![](a.png)").images[0]
    if whileWaiting { await session.request(next) }
    try await fixture.endWait(session, number: 2)
    await session.request(next)
    try await until { await machine.waiting }
    #expect(fixture.states(of: next) == [missing])
    // Typing goes on during the check.
    _ = try await show(session, "tres ![](a.png)")
    #expect(fixture.states(of: next) == [missing])
    await machine.release()
    try await until { await session.state.image(next) == .unavailable(.failed) }
    #expect(fixture.states(of: next) == [.loading(received: 1, total: 10), .unavailable(.failed)])
    await session.close()
}

@Test func recheckAfterSlowAnalysis() async throws {
    let fixture = Fixture()
    let session = fixture.session()
    let image = try await show(session).images[0]
    try await fail(image, in: session)
    _ = fixture.states(of: image)
    for round in 2...3 {
        await session.edit("hold \(round) ![](a.png)")
        try await until { await fixture.parser.waiting }
        fixture.now.withLock { $0 += .milliseconds(300) }
        await fixture.parser.release()
        await session.settled()
        // The screen asks only after it sees the new document.
        let next = try #require(await session.state.document?.images.first)
        #expect(await session.state.image(next) == .unavailable(.missing))
        await session.request(next)
        try await finished(round, in: session, fixture.machine)
        #expect(fixture.states(of: next) == [.unavailable(.missing)])
    }
    #expect(await fixture.gate.deadlines.isEmpty)
}

@Test func editDelaysUnrequestedRetry() async throws {
    let fixture = Fixture()
    let session = fixture.session(), machine = fixture.machine
    let image = try await show(session).images[0]
    try await fail(image, in: session)
    _ = try await show(session, "um ![](a.png)")
    try await fixture.endWait(session)
    #expect(await session.state.image(image) == .unavailable(.missing))

    // Nobody asked for it, and the person types again. The request waits for the new deadline.
    let next = try await show(session, "dois ![](a.png)").images[0]
    await session.request(next)
    #expect(await session.running.isEmpty)
    #expect(await machine.stats == ["a.png": 1])
    await machine.heal()
    try await fixture.endWait(session, number: 2)
    try await until { await session.state.image(next) == ready }
    // The arrival ends the check, so a later failure to decode is not the edit's.
    #expect(await !session.state.recheckedByEdit(next))
    #expect(await machine.stats == ["a.png": 2])
}

@Test func recheckedByEdit() async throws {
    let fixture = Fixture()
    let session = fixture.session(), machine = fixture.machine
    var image = try await show(session).images[0]
    try await fail(image, in: session)
    #expect(await !session.state.recheckedByEdit(image))

    for event in ["reconnect", "reopen", "reinsert"] {
        // The edit's check, through its bytes and to its result.
        let waits = await fixture.gate.deadlines.count
        await machine.hold(.bytes)
        image = try await show(session, "\(event) ![](a.png)").images[0]
        #expect(await !session.state.recheckedByEdit(image))
        await session.request(image)
        try await fixture.endWait(session, number: waits + 1)
        try await until { await machine.waiting }
        #expect(await session.state.image(image) == .loading(received: 1, total: 10))
        #expect(await session.state.recheckedByEdit(image))
        await machine.release()
        try await until { await session.state.image(image) == .unavailable(.failed) }
        #expect(await session.state.recheckedByEdit(image))

        // What the person does next shows the loading and may be announced.
        switch event {
        case "reconnect": await session.reconnect()
        case "reopen": await session.leave(); image = try await show(session).images[0]
        default: _ = try await show(session, "sem imagem"); image = try await show(session).images[0]
        }
        try #require(await session.state.image(image) == .idle)
        _ = fixture.states(of: image)
        try await fail(image, in: session)
        #expect(await !session.state.recheckedByEdit(image))
        #expect(fixture.states(of: image) == [.queued, .starting, .unavailable(.missing)])
    }
}

@Test func reconnectShowsRunningRecheck() async throws {
    let fixture = Fixture()
    let session = fixture.session(), machine = fixture.machine
    let old = try await show(session).images[0]
    try await fail(old, in: session)
    await machine.hold(.stat)
    let image = try await show(session, "um ![](a.png)").images[0]
    await session.request(image)
    try await fixture.endWait(session)
    try await until { await machine.waiting }
    #expect(await session.state.image(image) == .unavailable(.missing))
    await session.reconnect()
    #expect(await session.state.image(image) == .starting)
    #expect(await !session.state.recheckedByEdit(image))
    await machine.heal()
    await machine.release()
    try await until { await session.state.image(image) == ready }
}

@Test func nulInLanguage() throws {
    for (word, language) in [("sw\0ift", "sw�ift"), ("\0", "�"), ("\0\0c", "��c"), ("c\0\u{301} \0x", "c�\u{301}"),
                             ("a&amp;\0&#0;", "a&��"), ("swift", "swift")] {
        for fence in ["```", "~~~"] {
            let text = "\(fence)\(word)\nx\n\(fence)\n\nfim"
            let doc = try #require(PreviewDocument.parse(text, at: markdown).document)
            let code = try #require(doc.blocks.first?.code)
            #expect(code.language.map { Array($0.unicodeScalars) } == Array(language.unicodeScalars))
            #expect(code.copy() == "x")
            #expect(doc.position(of: 1) == text.utf16.count - 3)
        }
    }
}
