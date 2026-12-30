@testable import Editor
import Foundation
import Testing
@testable import Drafts

/// Short sequences over one file. No stored text may vanish unless this visit
/// had it in the editor, or offered it in the choice the person then confirmed.
private enum Step: CaseIterable {
    case typing, undo, second, retry, changed, keyLost, keyBack, reload, discardRecovered
    case leave, exit, diskFails, deleteFails, unconfirmed, diskBack, memory, stored, reopen, blindReopen
    case deleteUnconfirmed, matched

    /// Enough to reach every way of removing a copy in four steps.
    static let short: [Step] = [.typing, .changed, .keyLost, .keyBack, .reload, .leave, .diskFails, .reopen]

    /// Steps by which the person gives up the text in the editor.
    var consents: Bool { [.reload, .discardRecovered, .leave].contains(self) }
    var chooses: Bool { self == .memory || self == .stored }
}

private actor Person {
    let lab: Lab
    var editor: TextEditor?
    var count = 0
    var machine = "original"
    /// Texts that were in the editor during this visit.
    var edited: Set<String> = []
    var offered: Set<String> = []
    var trace: [String] = []
    var losses: [String] = []

    init(seed: Bool) async throws {
        lab = try await Lab()
        if seed { try await lab.seed("seeded") }
    }

    func texts() async throws -> Set<String> {
        let keys = lab.disk.keys.withLock { ring in
            defer { ring.content[1] = .available(contentKey) }
            return ring
        }
        defer { lab.disk.keys.withLock { $0 = keys } }
        return Set(try await lab.store.copies(lab.scope, path: path).map(\.edit.text))
    }

    func observe() async {
        guard let state = await editor?.state else { return }
        // A clean text without a recognized copy is just the Machine's reading.
        let holds = await editor?.holdsText == true
        if state.choice != .deferred, state.dirty || holds, let text = state.text { edited.insert(text) }
        offered = Set(state.copies.map(\.edit.text))
    }

    func key(_ available: Bool) {
        lab.disk.keys.withLock { $0.content[1] = available ? .available(contentKey) : .unavailableNow }
    }

    func healDisk() {
        lab.disk.fail.withLock { $0 = false }
        lab.disk.refuseDelete.withLock { $0 = false }
        lab.disk.failAfterWrite.withLock { $0 = false }
        lab.disk.failAfterDelete.withLock { $0 = false }
    }

    func open() async throws {
        edited = []
        offered = []
        editor = try await lab.open()
    }

    func perform(_ step: Step) async throws {
        let disk = lab.disk
        switch step {
        case .keyLost: key(false)
        case .keyBack: key(true)
        case .diskFails: disk.fail.withLock { $0 = true }
        case .deleteFails: disk.refuseDelete.withLock { $0 = true }
        case .unconfirmed: disk.failAfterWrite.withLock { $0 = true }
        case .deleteUnconfirmed: disk.failAfterDelete.withLock { $0 = true }
        case .diskBack: healDisk()
        case .matched:
            // Someone put the draft's own text on the Machine. No reading yet.
            machine = "seeded"
            await lab.machine.reading(Data("seeded\n".utf8), tag: 3)
            if editor == nil { return }
        case .reopen, .blindReopen:
            // The visit ends under the old conditions, then the key changes.
            // If the editor refuses to leave, the process dies.
            await editor?.endVisit()
            await editor?.close()
            key(step == .reopen)
            editor = nil
        default: break
        }
        guard let editor else { return try await open() }
        switch step {
        case .typing:
            count += 1
            await editor.type("typed\(count)")
            edited.insert("typed\(count)")
        case .undo: await editor.type(machine)
        case .second: await lab.clock.advance(1000)
        case .retry: await editor.retryDraft()
        case .changed:
            count += 1
            machine = "machine\(count)"
            await lab.machine.reading(Data("\(machine)\n".utf8), tag: UInt8(count % 200 + 4))
            await editor.retryDraft()
        case .reload: await editor.reload()
        case .discardRecovered:
            await editor.requestDiscardRecovered()
            await editor.confirmDiscardRecovered()
        case .leave:
            await editor.requestClose()
            await editor.discardAndClose()
        case .exit: await editor.endVisit()
        case .memory: await editor.choose(.memory)
        case .stored:
            if let copy = await editor.state.copies.first { await editor.choose(.stored(copy.reference)) }
        default: break
        }
        if await editor.state.closed { self.editor = nil }
    }

    func take(_ step: Step) async throws {
        if editor == nil, step != .reopen, step != .blindReopen, step != .matched { try await open() }
        await observe()
        let before = try await texts(), mine = edited, shown = offered
        var current = await editor?.state.text
        trace.append("\(step)")
        try await perform(step)
        if let text = await editor?.state.text { current = text }
        for text in before.subtracting(try await texts()) {
            // The person replaced the text, gave it up, or chose among the
            // copies. The chosen one stays. Text the Machine has now needs no second copy.
            let replaced = mine.contains(text) && text != current
            let allowed = replaced || step.consents && mine.contains(text) || step.chooses && shown.contains(text) && text != current
                || text == machine
            if !allowed { losses.append("\(text): \(trace.joined(separator: " "))") }
        }
    }

    /// Whatever survived must come back once key and disk are healthy.
    func finish() async throws {
        healDisk()
        await editor?.close()
        editor = nil
        key(true)
        let kept = try await texts()
        let next = try await lab.open()
        let state = await next.state
        let visible = Set(state.copies.map(\.edit.text) + [state.text ?? ""])
        for text in kept where !visible.contains(text) && text != machine {
            losses.append("\(text) not offered: \(trace.joined(separator: " "))")
        }
        await next.close()
    }
}

private func losses(_ steps: [Step], seed: Bool) async throws -> [String] {
    let person = try await Person(seed: seed)
    for step in steps { try await person.take(step) }
    try await person.finish()
    return await person.losses
}

/// Independent sequences share nothing, so a few run at the same time.
private func losses(in sequences: [[Step]], seed: Bool) async throws -> [String] {
    try await withThrowingTaskGroup(of: [String].self) { group in
        for lane in 0..<4 {
            group.addTask {
                var found: [String] = []
                for index in stride(from: lane, to: sequences.count, by: 4) {
                    found += try await losses(sequences[index], seed: seed)
                }
                return found
            }
        }
        return try await group.reduce(into: []) { $0 += $1 }
    }
}

@Test func everyShortSequenceKeepsUnseenText() async throws {
    // Without the key the opening hides the draft, so it needs one more step.
    // In the last start the hidden draft equals the reading of the opening.
    let starts: [([Step], Int)] = [([.reopen], 3), ([.blindReopen], 4), ([.matched, .blindReopen], 3)]
    for (start, length) in starts {
        var sequences = [start]
        for _ in 0..<length { sequences = sequences.flatMap { prefix in Step.short.map { prefix + [$0] } } }
        let found = try await losses(in: sequences, seed: true)
        #expect(found.isEmpty, "\(found.count) losses, first: \(found.min { $0.count < $1.count } ?? "")")
    }
}

@Test func longSequencesKeepUnseenText() async throws {
    // The second start is a conflict with the stored draft still hidden.
    let starts: [(UInt64, [Step])] = [(1071, [.blindReopen]), (1072, [.blindReopen, .typing, .changed])]
    for (seed, start) in starts {
        var state = seed
        let sequences = (0..<800).map { _ in
            start + (0..<12).map { _ in
                state ^= state << 13; state ^= state >> 7; state ^= state << 17
                return Step.allCases[Int(state % UInt64(Step.allCases.count))]
            }
        }
        let found = try await losses(in: sequences, seed: true)
        #expect(found.isEmpty, "\(found.count) losses, first: \(found.min { $0.count < $1.count } ?? "")")
    }
}
