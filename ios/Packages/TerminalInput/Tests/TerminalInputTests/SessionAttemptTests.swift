import Foundation
import Synchronization
import Testing
@testable import Shell
@testable import TerminalInput

private let esc = "\u{1B}"

@MainActor @Test(arguments: [false, true])
func endingATabReportsQueuedOrInFlightInput(inFlight: Bool) async throws {
    let owner = TerminalSession()
    let tab = SessionAttempt(owner)
    let input = TerminalInput(session: tab, screen: MemoryScreen())
    input.setLease(await owner.move(to: SceneID()))
    var losses: [Loss] = []
    input.lost = { losses.append($0) }
    input.send(.text("a"))
    await input.drain()
    if inFlight {
        // The socket took the byte but has not reported it written.
        let claimed = Mutex(false)
        await owner.transmitNext(whenReady: { true }, bracketed: { false }) { write in
            if case .bytes(let bytes) = write { claimed.withLock { $0 = bytes == [97] } }
        }
        try #require(claimed.withLock { $0 })
    }
    await owner.end(.dropped)
    #expect(await input.read { _, _ in } == .dropped)
    #expect(losses == [.typing])
}

@MainActor @Test(arguments: [false, true])
func aDeliveryFromAnOldAttemptCannotReachItsTab(ending: Bool) async {
    let old = HeldDelivery()
    let tab = SessionAttempt(old)
    let screen = MemoryScreen()
    let input = TerminalInput(session: tab, screen: screen)
    let reader = Task { await input.read { _, _ in } }
    for await _ in old.waiting.stream { break }
    let fresh = TerminalSession()
    tab.replace(with: fresh)
    old.deliver(ending ? .event(.ended(.dropped)) : .event(.output(Array("antiga".utf8))))
    #expect(await reader.value == nil)
    #expect(await fresh.offer(.stdout(Array("nova".utf8))))
    await fresh.end(.remoteExit(7))
    #expect(await input.read { _, _ in } == .remoteExit(7))
    #expect(screen.received == Array("nova".utf8))
}

@MainActor private final class HeldDelivery: Session {
    let waiting = AsyncStream<Void>.makeStream()
    private var continuation: CheckedContinuation<TerminalDelivery?, Never>?

    func deliver(_ value: TerminalDelivery) { continuation?.resume(returning: value); continuation = nil }
    func next() async -> SessionEvent? { nil }
    func nextTerminalDelivery() async -> TerminalDelivery? {
        await withCheckedContinuation { pending in
            continuation = pending
            waiting.continuation.yield(())
        }
    }
    func write(_ key: KeyStroke, lease: Lease) {}
    func resize(_ size: Grid, lease: Lease) {}
    func preparePaste(_ text: String, lease: Lease) -> PasteDecision { .ignored }
    func decide(_ request: PasteRequest, allow: Bool, lease: Lease) -> SafePaste? { nil }
    func paste(_ value: SafePaste, lease: Lease) {}
    func close() {}
}

#if canImport(SwiftTerm)
@MainActor @Test(arguments: ["normal", "alternativa", "sem cursor salvo"])
func aTabReconnectsBelowItsPreviousOutput(mode: String) async {
    let original = TerminalSession()
    let tab = SessionAttempt(original)
    let input = TerminalInput(session: tab, columns: 32, rows: 8)
    let saved = mode == "sem cursor salvo" ? "" : esc + "7"
    let alternate = mode == "alternativa" ? esc + "[?1047h" + esc + "[1;1H" + "tela alternativa" : ""
    let output = saved + "primeira linha\r\núltima saída" + alternate
    #expect(await original.offer(.stdout(Array(output.utf8))))
    await original.end(.dropped)
    #expect(await input.read { _, _ in } == .dropped)

    let fresh = TerminalSession()
    tab.replace(with: fresh)
    input.beginAttempt()
    #expect(await fresh.offer(.stdout(Array("nova saída".utf8))))
    await fresh.end(.closedByOwner)
    #expect(await input.read { _, _ in } == .closedByOwner)
    #expect(input.visibleLine(0)?.text.trimmingCharacters(in: .whitespaces) == "primeira linha")
    #expect(input.visibleLine(1)?.text.trimmingCharacters(in: .whitespaces) == "última saída")
    #expect(input.visibleLine(2)?.text.trimmingCharacters(in: .whitespaces) == "nova saída")
}

@MainActor @Test(arguments: [false, true])
func reconnectResetDoesNotRestoreTheSavedCursor(saved: Bool) {
    let terminal = TerminalSession()
    let input = TerminalInput(session: SessionAttempt(terminal), columns: 32, rows: 8)
    input.receive(.output(Array(((saved ? esc + "7" : "") + "linha\r\noutra").utf8)))
    let cursor = input.cursor
    #expect(cursor == Cell(5, 1))
    input.resetModesForAttempt()
    #expect(input.cursor == cursor)
}

@MainActor @Test func aProgramReceivesItsReplyThroughATab() async {
    let owner = TerminalSession()
    let tab = SessionAttempt(owner)
    let input = TerminalInput(session: tab, columns: 32, rows: 8)
    input.setLease(await owner.move(to: SceneID()))
    let shown = AsyncStream<Void>.makeStream()
    input.received = { [weak input] in
        if input?.visibleLine(2)?.text.contains("pronto") == true { shown.continuation.yield(()) }
    }
    let reader = Task { await input.read { _, _ in } }
    #expect(await owner.offer(.stdout(Array((esc + "[3;5H" + esc + "[6n" + esc + "[3;1Hpronto").utf8))))
    for await _ in shown.stream { break }
    await input.drain()
    let written = Mutex<[UInt8]?>(nil)
    await owner.transmitNext(whenReady: { true }, bracketed: { false }) { write in
        if case .bytes(let bytes) = write { written.withLock { $0 = bytes } }
    }
    #expect(written.withLock { $0 } == Array((esc + "[3;5R").utf8))
    await owner.end(.closedByOwner)
    #expect(await reader.value == .closedByOwner)
}
#endif
