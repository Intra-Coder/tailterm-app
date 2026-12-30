#if TAILTERMTEST && targetEnvironment(simulator)
@testable import Machines
import Shell
import TerminalInput
import XCTest
@testable import Tailterm

/// The promise of the input: what the owner types arrives in order, once, only at the Machine and by the
/// window where it was typed, and only after the connection answered. What does not arrive takes what came
/// after it, and the owner hears of it. Random sequences in three windows, over a Machine opened by its
/// short name and the two that the tailnet reports with it.
@MainActor
final class InputPromiseTests: XCTestCase {
    func testWhatIsTypedArrivesInOrderOnceAndWhereItWasTyped() async throws {
        let environment = ProcessInfo.processInfo.environment
        let count = environment["PROMISE_SEEDS"].flatMap(UInt64.init) ?? 150
        var broken = 0
        for seed in 1...count {
            let world = World(seed)
            do { try await world.run() } catch {
                broken += 1
                XCTFail("Seed \(seed): \(error)\n\(world.log.joined(separator: "\n"))")
            }
            world.close()
            // One is enough to stop the check. All of them say how often a defect shows.
            if broken > 0, environment["PROMISE_ALL"] == nil { return }
        }
    }
}

private struct Broken: Error, CustomStringConvertible { let description: String }

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}

/// One Session as it should be, from the gestures alone. It never asks the app what happened. What it cannot
/// know, because nobody waited between two gestures, it calls `either`.
private struct Model {
    enum Kind { case key, paste, lines, drop }
    struct Item {
        let number: Int, kind: Kind
        /// What the Machine gets.
        let bytes: String
        /// Still only a place in the queue: its text has not come, or the owner has not answered.
        var waits: Bool
        /// Out of the hands of the keyboard, although not of the app yet.
        var committed = false
    }
    enum Token { case must(String), either([String]) }
    struct Notice { let texts: Set<String>, required: Bool }
    enum Grant { case none, coming, here }

    var past: [Token] = []
    var queue: [Item] = []
    /// Still in the hands of the keyboard.
    var composing: Item?
    /// The write that the connection has and cannot give back.
    var flying: Item?
    var isFull = false, ended = false, away = false
    /// On screen, in the active window.
    var inSight = false
    var holder: Int?
    var grant = Grant.none
    /// The check that counts, and whether the connection has answered it.
    var check: Int?, answered = false
    var notices: [Notice] = []
    var owed: Notice?

    var writes: Bool { grant == .here && check == nil && !away && !ended }
    /// Something is about to change by itself.
    var turns: Bool { !ended && (answered || grant == .coming || isFull && flying == nil && !queue.isEmpty) }
    /// The questions whose alert is open. It is over the page and its notices.
    var asked: Set<Int> = []
    var isAsking: Bool { writes && question.map { asked.contains($0.number) } == true }
    var question: Item? { queue.first { $0.waits }.flatMap { $0.kind == .lines ? $0 : nil } }

    static let typing = "O que você digitou ou colou por último pode não ter chegado a aurora."

    static func words(_ kind: Kind, later: Bool, refused: Bool = false) -> String {
        switch kind {
        case .key: typing
        case .drop: "O texto arrastado não chegou. Nada foi colado" + (later ? ", e o que você digitou depois foi descartado." : ".")
        case .paste, .lines:
            (refused ? "Colagem cancelada." : "A colagem foi cancelada.") + (later ? " O que você digitou depois também foi descartado." : "")
        }
    }

    /// A place that nothing fills takes all that came after it.
    mutating func giveUp(from index: Int, refused: Bool = false) {
        let later = queue.count > index + 1 || composing != nil
        composing = nil
        let kind = queue[index].kind
        queue.removeSubrange(index...)
        if !refused || later { owe(Notice(texts: [Self.words(kind, later: later, refused: refused)], required: true)) }
        tell()
    }

    /// Only for somebody who sees it and can type it again.
    mutating func tell() {
        guard writes, inSight, !isAsking, let owed else { return }
        // The one before it may still be on the page, and then this one says both.
        let before = notices.last?.texts.map { Self.andMore[$0] ?? $0 } ?? []
        notices.append(Notice(texts: owed.texts.union(before), required: owed.required))
        self.owed = nil
    }

    /// The latest notice may still be on the page. Whoever sees the Session next may read it again.
    mutating func hide() {
        inSight = false
        conceal()
    }

    mutating func conceal() {
        if let told = notices.last { owe(Notice(texts: told.texts, required: false)) }
    }

    /// It goes out before the next key, paste or drop.
    mutating func commit() {
        if let item = composing { queue.append(item) }
        composing = nil
    }

    /// Whoever had the Session no longer has it, or left the app. `moving` when the queue was on its way.
    mutating func lose(moving: Bool) {
        hide()
        if !isFull, let item = flying {
            past.append(.must(item.bytes))
            flying = nil
        }
        if moving, flying == nil, !queue.isEmpty {
            let free = queue.prefix { !$0.waits }
            if !free.isEmpty { past.append(.either(free.map(\.bytes))) }
            let texts = Set([Self.typing] + [true, false].flatMap { later in queue.map { Self.words($0.kind, later: later) } })
            owe(Notice(texts: texts, required: free.count < queue.count || composing != nil))
        } else if let first = queue.first {
            // The app may still hold a write that the Machine already has, and then only says the general one.
            owe(Notice(texts: first.committed ? [Self.typing] : [Self.typing, Self.words(first.kind, later: queue.count > 1 || composing != nil)], required: true))
        } else if composing != nil {
            owe(Notice(texts: [Self.typing], required: true))
        }
        (queue, composing) = ([], nil)
    }

    /// What was lost first, and that there is more. It hides nothing that was lost after it.
    mutating func owe(_ notice: Notice) {
        guard let old = owed else { return owed = notice }
        var texts = Set(old.texts.map { Self.andMore[$0] ?? $0 })
        if !old.required { texts.formUnion(notice.texts) }
        if !notice.required { texts.formUnion(old.texts) }
        owed = Notice(texts: texts, required: old.required || notice.required)
    }
    static let andMore = Dictionary(uniqueKeysWithValues: [Kind.paste, .drop].map { (words($0, later: false), words($0, later: true)) })

    /// Everything that can happen by itself has happened.
    mutating func rest() {
        guard !ended else { return }
        if !isFull, let item = flying {
            past.append(.must(item.bytes))
            flying = nil
        }
        if answered { (check, answered) = (nil, false) }
        if grant == .coming, flying == nil { grant = .here }
        guard writes else { return }
        tell()
        for index in queue.indices {
            if queue[index].waits { break }
            queue[index].committed = true
        }
        while let first = queue.first, first.committed, flying == nil {
            queue.removeFirst()
            if isFull { flying = first } else { past.append(.must(first.bytes)) }
        }
    }

    /// Whether these bytes are what the Machine may have by now, or must have if nothing moves any more.
    func allows(_ sent: String, atRest: Bool) -> Bool {
        var places: Set<Int> = [0]
        var seen = places
        let sent = Array(sent.utf8)
        func next(_ from: Set<Int>, _ text: String) -> Set<Int> {
            let bytes = Array(text.utf8)
            return Set(from.filter { sent.dropFirst($0).starts(with: bytes) }.map { $0 + bytes.count })
        }
        for token in past {
            switch token {
            case .must(let text): places = next(places, text)
            case .either(let texts):
                var step = places
                for text in texts { step = next(step, text); places.formUnion(step) }
            }
            seen.formUnion(places)
        }
        if atRest { return places.contains(sent.count) }
        for item in (flying.map { [$0] } ?? []) + queue.prefix(while: { !$0.waits }) {
            places = next(places, item.bytes)
            seen.formUnion(places)
        }
        return seen.contains(sent.count)
    }

    func explains(_ heard: [String], atRest: Bool) -> Bool {
        /// How many notices may be over by now.
        var places: Set<Int> = [0]
        for (index, text) in heard.enumerated() {
            var next: Set<Int> = []
            for place in places {
                for match in place..<notices.count {
                    if notices[match].texts.contains(text) { next.insert(match + 1) }
                    if notices[match].required { break }
                }
            }
            if next.isEmpty { return !atRest && owed?.texts.contains(text) == true && index == heard.count - 1 }
            places = next
        }
        return !atRest || places.contains { !notices[$0...].contains { $0.required } }
    }
}

@MainActor
private final class World {
    /// One Session with its connection.
    @MainActor final class Place {
        let machine: Machines.Machine, terminal = ScriptedTerminal(), live: LiveSession
        var model = Model()
        /// What the app said, apart from the output.
        var heard: [String] = []
        init(_ machine: Machines.Machine) {
            self.machine = machine
            terminal.state.withLock { $0.holdsProbe = true }
            live = LiveSession(machine, terminal)
            live.speak = { [weak self] text, later in if !later { self?.heard.append(text) } }
        }
        static let waits = ["Verificando a conexão…", "Trazendo a sessão para esta janela…"]
        var notices: [String] { heard.filter { !Self.waits.contains($0) && !$0.contains("ainda não recebeu") } }
    }

    private struct Dropped { let text: ExpectedText, number: Int, place: Place }

    private var dice: Dice
    private let windows = [ConnectionWindow(), ConnectionWindow(), ConnectionWindow()]
    /// The row that each window opened.
    private var rows: [Machines.Machine?] = [nil, nil, nil]
    private let machines: [Machines.Machine]
    private var places: [Place] = []
    private var dropped: [Dropped] = []
    private var number = 0
    private var away = false
    /// Something was on its way when the test last let go of the actor.
    private var moving = false
    var log: [String] = []

    init(_ seed: UInt64) {
        dice = Dice(state: seed)
        let named = [Machines.Machine(manual: "aurora")] + ["aurora.exemplo.ts.net", "aurora.outro.ts.net"].map {
            Machines.Machine(reported: $0)
        }
        // As the rows of the list: without a mark, a row does not lead back to its Session.
        machines = named.map {
            var row = $0
            row.mark = IdentityMark(epoch: nil, all: 0, own: 0)
            return row
        }
    }

    func close() {
        for window in windows { window.leave() }
        for item in dropped { item.text.arrive(nil) }
        for place in places { Sessions.shared.remove(place.live); place.live.disconnect() }
    }

    func run() async throws {
        try await open(0, dice.next() % 3 == 0 ? machines[0] : machines[1])
        for _ in 0..<40 {
            try await step()
            // Often nothing at all happens between two gestures, as with a fast typist.
            let pause = [0, 0, 0, 1, 5, 30].randomElement(using: &dice)!
            if pause > 0 { moving = true }
            for _ in 0..<pause { await Task.yield() }
            for place in places { try check(place, atRest: false) }
        }
        try await finish()
    }

    // MARK: Gestures

    private func step() async throws {
        // Who may write is about to change, or which write gets stuck. Nothing here says when, so the test waits.
        if moving, places.contains(where: { $0.model.turns }) { try await rest() }
        let window = Int(dice.next() % 3)
        switch dice.next() % 40 {
        case 0..<8: try type(window, "digitar", nil) { $0.press(.text($1), in: $2) }
        case 8, 9: try compose(window)
        case 10..<15: try type(window, "Enter", "\r") { live, _, id in live.send(.key(.enter), in: id) }
        case 15, 16:
            // Its result takes the place of the provisional text, so here that one goes first.
            try await reserve(window, "ditar", .paste) { $0.press(.dictation($1), in: $2) }
        case 17..<20: try await reserve(window, "colar", .paste) { $0.paste($1, from: .menu, in: $2) }
        case 20, 21: try await reserve(window, "colar linhas", .lines) { $0.paste($1, from: .commandV, in: $2) }
        case 22..<25: try await drop(window)
        case 25, 26: try await arrive(fails: false)
        case 27: try await arrive(fails: true)
        case 28: try await loseFocus(window)
        case 29: try await decide(dice.next() % 2 == 0)
        case 30: leaveApp()
        case 31: try await comeBack()
        case 32, 33: answer(latest: false)
        case 34: take(window)
        case 35: try await open(window, machines.randomElement(using: &dice)!)
        case 36, 37: try await fill()
        case 38 where dice.next() % 2 == 0: try await look()
        case 38: if dice.next() % 3 == 0 { try await fall() } else { try await reconnect(window) }
        default:
            log.append("espera")
            try await rest()
        }
    }

    private func place(_ window: Int) -> Place? {
        guard let live = windows[window].session else { return nil }
        return places.first { $0.live === live }
    }

    /// Any window may try, also one whose page is on its way out. Says whether the gesture counts, and what
    /// the owner must see when it does not.
    private func accepts(_ place: Place, _ window: Int, _ name: String) throws -> Bool {
        guard rows[window] == place.machine else { throw Broken(description: "The window shows the Session of another Machine") }
        let model = place.model
        let accepted = model.holder == window && model.writes
        log.append("\(name) na janela \(window)\(accepted ? "" : ", que não escreve")")
        return accepted
    }

    /// The gesture did not count. The page of the window that should have the Session says why.
    private func explained(_ place: Place, _ window: Int, _ heard: Int) throws {
        guard place.model.holder == window, !place.model.ended else { return }
        place.model.owe(Model.Notice(texts: [Model.typing], required: true))
        if place.model.check != nil {
            if !place.live.showsCheck { throw Broken(description: "A key is ignored during the check, and nothing says so") }
        } else if !place.heard.contains("Trazendo a sessão para esta janela…") {
            throw Broken(description: "A key is ignored before the Session comes, and nothing says so")
        }
    }

    /// Provisional text, which the next one of these replaces.
    private func compose(_ window: Int) throws {
        guard !away, let place = place(window) else { return }
        number += 1
        let accepted = try accepts(place, window, "compor \(number)")
        let heard = place.heard.count
        place.live.send(.marked("<\(number)>"), in: windows[window].id)
        guard accepted else { return try explained(place, window, heard) }
        place.model.composing = Model.Item(number: number, kind: .key, bytes: "<\(number)>", waits: false)
    }

    private func type(_ window: Int, _ name: String, _ bytes: String?, _ perform: (LiveSession, String, SceneID) -> Void) throws {
        guard !away, let place = place(window) else { return }
        number += 1
        let accepted = try accepts(place, window, "\(name) \(number)")
        let heard = place.heard.count
        perform(place.live, "<\(number)>", windows[window].id)
        guard accepted else { return try explained(place, window, heard) }
        place.model.commit()
        place.model.queue.append(Model.Item(number: number, kind: .key, bytes: bytes ?? "<\(number)>", waits: false))
    }

    /// A paste or a dictation. Behind the question of another one it waits, as the keys do.
    private func reserve(_ window: Int, _ name: String, _ kind: Model.Kind, _ perform: (LiveSession, String, SceneID) -> Void) async throws {
        guard !away, let place = place(window) else { return }
        if moving, place.model.queue.contains(where: { $0.kind == .lines && $0.waits }) { try await rest() }
        number += 1
        let accepted = try accepts(place, window, "\(name) \(number)")
        let heard = place.heard.count
        let text = kind == .lines ? "<\(number)\n\n\n\n\n\n>" : "<\(number)>"
        perform(place.live, text, windows[window].id)
        // It may have begun when this window had the Session, so whoever has it now hears that it did not arrive.
        if place.model.holder != window, !place.model.ended {
            place.model.owe(Model.Notice(texts: [Model.typing], required: true))
            return place.model.tell()
        }
        guard accepted else { return try explained(place, window, heard) }
        place.model.commit()
        place.model.queue.append(Model.Item(number: number, kind: kind, bytes: text.replacingOccurrences(of: "\n", with: "\r"),
                                            waits: kind == .lines))
    }

    /// The question is on the screen: everything before it has left the keyboard, and somebody waited for it.
    private func asks(_ place: Place) -> Bool {
        place.model.isAsking
    }

    private func drop(_ window: Int) async throws {
        guard !away, let place = place(window) else { return }
        if moving, place.model.queue.contains(where: { $0.kind == .lines && $0.waits }) { try await rest() }
        number += 1
        let accepted = try accepts(place, window, "soltar \(number)")
        let heard = place.heard.count
        let text = place.live.drop(in: windows[window].id, limit: .seconds(60))
        guard accepted else {
            if text != nil { throw Broken(description: "A drop counts where nothing may be typed") }
            return try explained(place, window, heard)
        }
        guard let text else { throw Broken(description: "The drop \(number) is ignored") }
        place.model.commit()
        dropped.append(Dropped(text: text, number: number, place: place))
        place.model.queue.append(Model.Item(number: number, kind: .drop, bytes: "<\(number)>", waits: true))
    }

    private func arrive(fails: Bool) async throws {
        guard !dropped.isEmpty else { return }
        // Whether the question is already over the page.
        if fails, moving, places.contains(where: { $0.model.question != nil }) { try await rest() }
        let item = dropped.remove(at: Int(dice.next() % UInt64(dropped.count)))
        log.append("\(fails ? "falha" : "chega") \(item.number)")
        item.text.arrive(fails ? nil : "<\(item.number)>")
        guard let index = item.place.model.queue.firstIndex(where: { $0.number == item.number }) else { return }
        if fails { item.place.model.giveUp(from: index) } else { item.place.model.queue[index].waits = false }
    }

    /// The question takes the focus too, and that one does not count.
    private func loseFocus(_ window: Int) async throws {
        guard !away, let place = place(window), place.model.holder == window else { return }
        if moving { try await rest() }
        guard place.model.writes, !asks(place) else { return }
        log.append("perde o foco")
        place.live.send(.lostFocus, in: windows[window].id)
        if let index = place.model.queue.firstIndex(where: { $0.kind != .key && !$0.committed }) {
            place.model.giveUp(from: index)
        } else if place.model.composing != nil {
            place.model.composing = nil
            place.model.owe(Model.Notice(texts: [Model.typing], required: true))
            place.model.tell()
        }
    }

    /// A notification center over the window, or another app in front, and back.
    private func look() async throws {
        guard !away, let place = places.randomElement(using: &dice), place.model.holder != nil, !place.model.ended else { return }
        if moving { try await rest() }
        log.append(place.model.inSight ? "sai de vista" : "volta à vista")
        if place.model.inSight { place.model.hide() } else {
            place.model.inSight = true
            place.model.tell()
        }
        place.live.setVisible(place.model.inSight)
    }

    /// As the canvas does when its window has the Session.
    private func show(_ place: Place) {
        guard place.model.holder != nil, !away else { return }
        place.model.inSight = true
        place.live.setVisible(true)
    }

    private func decide(_ allow: Bool) async throws {
        guard !away, places.contains(where: { $0.model.question != nil }) else { return }
        try await rest()
        for place in places where asks(place) {
            guard let index = place.model.queue.firstIndex(where: { $0.waits }), let question = place.live.status.question else {
                throw Broken(description: "No question")
            }
            log.append("\(allow ? "aceita" : "recusa") a colagem \(place.model.queue[index].number)")
            place.live.send(.answer(question, allow))
            place.live.isCovered = false
            if allow { place.model.queue[index].waits = false } else { place.model.giveUp(from: index, refused: true) }
            place.model.asked = []
            place.model.tell()
        }
    }

    // MARK: The app, the windows and the connection

    private func leaveApp() {
        guard !away else { return }
        log.append("sair")
        away = true
        for place in places where !place.model.ended {
            place.live.suspend()
            place.live.isCovered = false // The question went with the queue, and the page closes its alert.
            place.model.lose(moving: moving)
            place.model.away = true
            (place.model.check, place.model.answered) = (-1, false)
        }
    }

    private func comeBack() async throws {
        guard away else { return }
        log.append("voltar")
        away = false
        for place in places where !place.model.ended {
            place.model.check = place.terminal.state.withLock { $0.probed }
            place.model.away = false
            place.live.resume()
            show(place)
        }
        moving = true
        try await until("a check at each return") {
            places.allSatisfy { place in place.model.ended || place.terminal.state.withLock { $0.probed } == place.model.check! + 1 }
        }
    }

    /// The connection answers a check: any that is still open, however late.
    private func answer(latest: Bool) {
        guard !away else { return }
        for place in places where !place.model.ended {
            let open = place.terminal.state.withLock { $0.probes.keys.sorted() }
            guard let probe = latest ? open.last : open.randomElement(using: &dice) else { continue }
            log.append("responde a verificação \(probe)\(probe == place.model.check ? "" : ", atrasada")")
            if probe == place.model.check { place.model.answered = true }
            place.terminal.answer(probe)
        }
    }

    private func give(_ place: Place, to window: Int?) {
        if !place.model.ended { place.model.lose(moving: moving) }
        place.model.holder = window
        place.model.grant = window == nil ? .none : .coming
        place.heard.removeAll { $0 == "Trazendo a sessão para esta janela…" }
    }

    private func take(_ window: Int) {
        guard !away, let place = place(window), place.model.holder != window, !place.model.ended else { return }
        log.append("traz a Sessão para a janela \(window)")
        give(place, to: window)
        place.live.take(windows[window].id)
        show(place)
    }

    /// A tap on a row. The real window decides whether there is a Session to go back to.
    private func open(_ window: Int, _ machine: Machines.Machine, again: Bool = false) async throws {
        guard !away else { return }
        log.append("abre \(machine.magicDNSName ?? "aurora") na janela \(window)")
        if let old = place(window), old.model.holder == window { give(old, to: nil) }
        if Sessions.shared[machine] == nil || again {
            let place = Place(machine)
            places.append(place)
            Sessions.shared.add(place.live)
        }
        rows[window] = machine
        windows[window].connect(machine, user: "demo", access: nil)
        guard let place = place(window) else { throw Broken(description: "No Session") }
        if place.model.holder == nil {
            give(place, to: window)
            show(place)
        }
        guard place.live.holder == place.model.holder.map({ windows[$0].id }) else { throw Broken(description: "Another window has it") }
    }

    private func reconnect(_ window: Int) async throws {
        guard let place = place(window), place.model.ended, let row = rows[window], Sessions.shared[row] === place.live else { return }
        log.append("reconecta")
        Sessions.shared.remove(place.live)
        try await open(window, row, again: true)
    }

    private func fill() async throws {
        guard let place = places.randomElement(using: &dice), !place.model.ended else { return }
        // What is on its way may find room or not, so nothing is.
        if moving, !place.model.isFull { try await rest() }
        let full = place.model.isFull
        log.append("\(full ? "abre" : "acaba o") espaço em \(place.machine.magicDNSName ?? "aurora")")
        // The connection goes on at once, in its own thread.
        if full { place.terminal.makeRoom(); moving = true } else { place.terminal.state.withLock { $0.isFull = true } }
        place.model.isFull = !full
    }

    private func fall() async throws {
        guard let place = places.randomElement(using: &dice), !place.model.ended else { return }
        // What was only just typed may leave before the end or not, so nothing is on its way.
        if moving || !place.model.queue.isEmpty { try await rest() }
        log.append("cai \(place.machine.magicDNSName ?? "aurora")")
        place.terminal.end(.dropped)
        try await until("the end") { place.live.hasEnded }
        // The panel is the notice: why it ended, and that something typed did not leave.
        // It also covers the notice of a loss that nobody may have read yet.
        let model = place.model
        let unsent = !model.queue.isEmpty || model.flying != nil || model.composing != nil || model.owed?.required == true || model.notices.contains(where: \.required)
        guard case .ended(let ending) = place.live.state,
              ending.text.hasSuffix(SessionEnding.unsent) == unsent || !unsent && (model.owed != nil || !model.notices.isEmpty) else {
            throw Broken(description: "The panel is wrong about what did not leave")
        }
        place.model.flying = nil
        place.model.lose(moving: true)
        // The end lets the Session come to the window that waited, which may hear of it a moment before the panel.
        if let owed = place.model.owed { place.model.notices.append(Model.Notice(texts: owed.texts, required: false)) }
        (place.model.owed, place.model.ended) = (nil, true)
    }

    // MARK: The promise

    private func check(_ place: Place, atRest: Bool) throws {
        let sent = place.terminal.sent, model = place.model
        guard model.allows(sent, atRest: atRest) else {
            throw Broken(description: "The Machine got \(sent.debugDescription), against \(model.past), then \(model.queue.map(\.bytes))")
        }
        guard model.explains(place.notices, atRest: atRest) else {
            throw Broken(description: "The owner heard \(place.notices), instead of \(model.notices.map { $0.texts.sorted().joined(separator: " | ") })")
        }
        if place.live.status.canWrite, model.check != nil && !model.answered || model.holder == nil {
            throw Broken(description: "It writes before it may")
        }
    }

    /// Waits until nothing moves by itself any more, as the model says. It answers nothing and brings nothing.
    private func rest() async throws {
        for place in places {
            place.model.rest()
            let model = place.model
            if model.writes, let question = model.question, !model.asked.contains(question.number) {
                // The page opens the alert some time after the question is there.
                try? await until("the question") { place.live.status.question != nil }
                place.live.isCovered = true
                place.model.asked.insert(question.number)
                place.model.conceal()
            }
            do {
                try await until("rest") {
                    let state = place.terminal.state.withLock { ($0.waiting.count, $0.isFull) }
                    return (model.ended || place.live.status.canWrite == model.writes)
                        && (!model.writes || (place.live.status.question != nil) == (model.question != nil))
                        && (model.ended || state.0 == (model.flying == nil ? 0 : 1))
                        && model.allows(place.terminal.sent, atRest: true) && model.explains(place.notices, atRest: true)
                }
            } catch {
                try check(place, atRest: true)
                throw Broken(description: "\(error). Writes: \(place.live.status.canWrite), not \(model.writes). Question: \(place.live.status.question != nil), not \(model.question != nil)")
            }
        }
        // The Machine may have the last write before the app knows that it left.
        for place in places where place.model.writes && place.model.queue.isEmpty { await place.live.input.drain() }
        for _ in 0..<50 { await Task.yield() }
        for place in places { try check(place, atRest: true) }
        moving = false
    }

    /// Everything that the owner could wait for happens.
    private func finish() async throws {
        log.append("fim")
        try await comeBack()
        while !dropped.isEmpty { try await arrive(fails: false) }
        for place in places where !place.model.ended {
            place.terminal.makeRoom()
            place.model.isFull = false
            show(place)
        }
        answer(latest: true)
        try await rest()
        for _ in 0..<40 where places.contains(where: { asks($0) }) { try await decide(true); try await rest() }
        for place in places where !place.model.queue.isEmpty { throw Broken(description: "\(place.model.queue.map(\.bytes)) never left") }
    }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        for round in 0... {
            if condition() { return }
            guard ContinuousClock.now < deadline else { throw Broken(description: "Never: \(what)") }
            if round < 200 { await Task.yield() } else { try await Task.sleep(for: .milliseconds(1)) }
        }
    }
}
#endif
