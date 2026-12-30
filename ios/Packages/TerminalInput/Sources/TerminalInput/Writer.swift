import Foundation
import Shell

/// Something that the app accepted and that will not go out. The owner must hear of it.
public enum Loss: Sendable, Equatable {
    case typing
    /// Text that was pasted, dictated or typed in several lines. `later` when something typed after it went too.
    case paste(later: Bool)
    /// The owner said no, and what was typed after the question went too.
    case refusedPaste
    case drop(later: Bool)

    /// What to say when something typed after it was lost too.
    public var andMore: Loss {
        switch self {
        case .typing, .refusedPaste: self
        case .paste: .paste(later: true)
        case .drop: .drop(later: true)
        }
    }
}

/// The place of a text in the order of the input, while that text is still on its way.
@MainActor public final class ExpectedText {
    private var answer: String?
    private var waiting: CheckedContinuation<String?, Never>?
    public private(set) var isOver = false
    var failed: () -> Void = {}

    init(_ text: String? = nil) {
        answer = text
        isOver = text != nil
    }

    /// Only the first one counts. nil gives the place up, and with it all that was typed after it.
    public func arrive(_ text: String?) {
        guard !isOver else { return }
        isOver = true
        answer = text?.isEmpty == false ? text : nil
        if answer == nil { failed() }
        waiting?.resume(returning: answer)
        waiting = nil
    }

    func text() async -> String? {
        isOver ? answer : await withCheckedContinuation { waiting = $0 }
    }
}

enum Write: CustomStringConvertible, CustomReflectable {
    case reply(TerminalReply)
    case keys([KeyStroke], repeats: Int = 1, follow: Bool = true)
    /// A place for a text: a paste, a dictation, several lines, or a drop. The answer of the owner fills it too.
    case place(ExpectedText, isDrop: Bool)
    var description: String { "Write" }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// One gesture in the queue, until the Shell has it.
@MainActor final class Turn {
    let write: Write
    /// Nothing of its text went to the Shell yet.
    var isOpen: Bool
    var decision: CheckedContinuation<Bool, Never>?
    /// Of a turn of the wheel: the program that was there.
    let program: InputPeriod?

    init(_ write: Write, program: InputPeriod? = nil) {
        self.write = write
        self.program = program
        if case .place = write { isOpen = true } else { isOpen = false }
    }

    /// Automatic replies and wheel reports are silent when lost.
    var isTyped: Bool {
        switch write {
        case .reply, .keys(_, _, false): false
        case .keys, .place: true
        }
    }

    func loss(later: Bool) -> Loss {
        guard isOpen, case .place(_, let isDrop) = write else { return .typing }
        return isDrop ? .drop(later: later) : .paste(later: later)
    }

    /// Nobody waits for its text or its answer any more.
    func release() {
        if case .place(let text, _) = write { text.arrive(nil) }
        decision?.resume(returning: false)
        decision = nil
    }
}

struct PendingReply {
    weak var value: TerminalReply?
}

extension TerminalInput {
    /// Count replies still here or waiting in Shell. Admission under load does not reserve a place.
    func respond(to query: TerminalQuery, from origin: Lease?) {
        replies.removeAll { $0.value == nil }
        guard let origin, origin == lease, !ended, replies.count < 8, let reply = screen.reply(to: query) else { return }
        replies.append(PendingReply(value: reply))
        enqueue(.reply(reply))
    }

    /// Text dropped here. It goes where it was dropped, before any later key, or it takes them with it.
    /// Whoever drops it calls `arrive` in the end. A Lease or a focus that changes gives the place up.
    public func expectText() -> ExpectedText? {
        guard lease != nil else { return nil }
        send(.unmark)
        preparePaste()
        let text = ExpectedText()
        let turn = Turn(.place(text, isDrop: true))
        text.failed = { [weak self, weak turn] in if let turn { self?.giveUp(turn) } }
        enqueue(turn)
        return text
    }

    /// The one rule of every place in the queue. If its text does not go in, nothing that came after it goes
    /// out: it was typed for a line that had that text, and an Enter would run another one. The provisional
    /// text and Ctrl or Alt came after it too, because every place commits what was there before it.
    func giveUp(_ turn: Turn, refused: Bool = false) {
        guard let index = queue.firstIndex(where: { $0 === turn }) else { return }
        let gone = queue[index...]
        queue.removeSubrange(index...)
        let later = keyboard.marked != nil || gone.dropFirst().contains(where: \.isTyped)
        let loss = refused ? .refusedPaste : turn.loss(later: later)
        release(Array(gone))
        dropComposition()
        if (!refused && turn.isTyped) || later { lost?(loss) }
    }

    /// Everything on its way, here or already in the Shell, was for a Lease that this window no longer has.
    func giveUpAll(composing: Bool = false) {
        let gone = queue
        queue = []
        var unsent = period.invalidate()
        leaving = (leaving + [period]).filter(\.isLeaving)
        // What the connection had goes out all the same, unless this is its end.
        if ended, !leaving.isEmpty { unsent = true }
        release(gone)
        let typed = gone.filter(\.isTyped)
        if unsent { lost?(.typing) }
        else if let first = typed.first { lost?(first.loss(later: composing || typed.count > 1)) }
        else if composing { lost?(.typing) }
    }

    private func release(_ gone: [Turn]) {
        if gone.contains(where: { $0 === asking }) {
            asking = nil
            pending = nil
        }
        for turn in gone { turn.release() }
    }

    func enqueue(_ write: Write) { enqueue(Turn(write)) }

    func enqueueWheel(_ key: KeyStroke, times: Int) {
        enqueue(Turn(.keys([key], repeats: times, follow: false), program: program))
    }

    /// A single ordered chain. Always with the authority of the gesture, never that of a later window.
    private func enqueue(_ turn: Turn) {
        guard let lease else { return }
        let previous = tail
        let period = period
        queue.append(turn)
        running += 1
        tail = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if holds(turn) {
                await InputPeriod.$current.withValue(period) { await self.submit(turn, lease, period) }
                queue.removeAll { $0 === turn }
            }
            running -= 1
            wakeDrains()
        }
    }

    private func holds(_ turn: Turn) -> Bool { queue.contains { $0 === turn } }

    private func submit(_ turn: Turn, _ lease: Lease, _ period: InputPeriod) async {
        do {
            switch turn.write {
            case .reply(let answer):
                try await session.write(answer.key, lease: lease)
                return
            case .keys(let keys, let repeats, let follow):
                for _ in 0..<repeats {
                    for key in keys {
                        guard holds(turn) else { return }
                        try await InputPeriod.$program.withValue(turn.program) { try await session.write(key, lease: lease) }
                    }
                }
                if !follow { return }
            case .place(let expected, _):
                guard let text = await expected.text(), holds(turn),
                      let safe = try await approval(of: text, turn, lease) else { return giveUp(turn) }
                guard holds(turn) else { return }
                turn.isOpen = false
                try await session.paste(safe, lease: lease)
            }
            if self.period === period { toEnd() }
        } catch InputError.spent {
            // Only this paste is over. The window still has the Session.
            turn.isOpen = true
            giveUp(turn)
        } catch {
            if self.period === period { setLease(nil) }
        }
    }

    /// The Shell hears the answer to its question even if nobody waits for that paste any more.
    private func approval(of text: String, _ turn: Turn, _ lease: Lease) async throws -> SafePaste? {
        switch try await session.preparePaste(text, lease: lease) {
        case .ignored: return nil
        case .ready(let safe): return safe
        case .ask(let request):
            var allow = false
            if holds(turn) {
                asking = turn
                pending = request
                wakeDrains()
                allow = await withCheckedContinuation { turn.decision = $0 }
            }
            return try await session.decide(request, allow: allow && holds(turn), lease: lease)
        }
    }

    func answer(_ request: PasteRequest, _ allow: Bool) {
        guard pending == request, let turn = asking else { return }
        guard allow else { return giveUp(turn, refused: true) }
        asking = nil
        pending = nil
        turn.decision?.resume(returning: true)
        turn.decision = nil
    }

    /// Returns when nothing here goes on without the owner: all of it went, or a paste waits for the answer.
    public func drain() async {
        while running > 0, pending == nil { await withCheckedContinuation { drains.append($0) } }
    }

    private func wakeDrains() {
        for waiter in drains { waiter.resume() }
        drains = []
    }
}
