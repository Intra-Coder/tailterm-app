#if TAILTERMTEST && targetEnvironment(simulator)
@testable import Machines
import Shell
import TerminalInput
import XCTest
@testable import Tailterm

/// Each state of a Session against each thing that may happen in it, over the real queue, the real Shell and
/// the real window. The table in contracts/App/estados.md is this one: contracts/App/estados.py writes it.
@MainActor
final class SessionTableTests: XCTestCase {
    func testEveryCell() async throws {
        var cells: [(State, Event)] = []
        for state in State.allCases {
            for event in Event.allCases where Table.impossible(state, event) == nil { cells.append((state, event)) }
        }
        XCTAssertEqual(Set(Table.cells.keys), Set(cells.map { Table.key($0, $1) }), "A cell has no line in the table, or a line has no cell")
        // They wait far more than they work, so they wait together.
        let running = cells.map { state, event in
            Task { await Self.look(state, event) }
        }
        var wrong: [String] = [], table = ""
        for (one, cell) in zip(running, cells) {
            let key = Table.key(cell.0, cell.1), got = await one.value, wanted = Table.cells[key]
            table += "    \(key)\t\(got)\n"
            if got != wanted { wrong.append("\(key): \(got)\n    instead of \(wanted ?? "nothing")") }
        }
        // Where to write what it saw, for whoever changes the table.
        if let path = ProcessInfo.processInfo.environment["TABLE"] { try table.write(toFile: path, atomically: true, encoding: .utf8) }
        XCTAssertEqual(wrong, [], wrong.joined(separator: "\n"))
    }

    private static func look(_ state: State, _ event: Event) async -> String {
        let bench = Bench()
        defer { bench.close() }
        return await bench.run(state, event, Table.cells[Table.key(state, event)]).line
    }
}

private enum State: String, CaseIterable {
    case first = "À espera da primeira saída", typing = "Digitando", composing = "Compondo", place = "Texto arrastado pendente"
    case question = "Colagem pendente", stuck = "Escrita presa, sem espaço"
    case flying = "Escrita presa, sem nada atrás", away = "Fora do app", checking = "Verificação na volta do fundo"
    case passing = "Posse passando para outra janela", dropped = "Queda", reconnecting = "Reconexão, antes da resposta da lista"
    case ended = "Encerrada", outside = "Fora da lista"
    var isOver: Bool { [.dropped, .reconnecting, .ended].contains(self) }
}

private enum Event: String, CaseIterable {
    case key = "Tecla e Enter", paste = "Colagem e Enter", symbol = "Tecla extra de texto e Enter"
    case dictation = "Ditado e Enter", refuse = "Recusar a colagem", own = "O texto esperado falha"
    case goesOn = "O texto esperado falha, e a linha continua depois do aviso", arrives = "Texto arrastado que chega", fails = "Texto arrastado que falha"
    case expires = "Texto arrastado que vence o prazo", focus = "Perda de foco", resize = "Ajuste de tamanho"
    case output = "Saída da Máquina", away = "Ida e volta do fundo", window = "Abrir em outra janela", drop = "Queda"
    case zero = "O shell sai com zero", gone = "A janela fecha, e outra volta à Sessão"
    case reconnect = "Reconectar", disconnect = "Desconectar", close = "Fechar a aba"
}

/// What a cell shows: what goes out at once, what goes out when the state is over, what never does, what is on the
/// page and what VoiceOver says.
private struct Outcome: Equatable {
    var now = "", later = "", lost = "", shows = "", says = ""
    var line: String { [now, later, lost, shows, says].map { $0.isEmpty ? "—" : $0 }.joined(separator: " | ") }
}

@MainActor
private final class Bench {
    private static var number = 0
    private let machine: Machine
    private let terminal = ScriptedTerminal()
    private let live: LiveSession
    private let here = ConnectionWindow(), there = ConnectionWindow()
    private var said: [String] = [], typed: [String] = [], seen: [String] = []
    private var waiting: [ExpectedText] = []
    private var base = 0, grids = 0
    private var isOut = false, isGone = false
    private lazy var reconnectAccess = TestAccess()
    private var reconnectAnswer: AsyncStream<Void>.Continuation?
    private var waitingForList = false

    init() {
        Self.number += 1
        machine = Machine(manual: "m\(Self.number)")
        live = LiveSession(machine, terminal, comingLimit: .milliseconds(900))
        live.hears = { true }
        live.speak = { [weak self] text, _ in
            self?.said.append(text)
            self?.live.spoke()
        }
        Sessions.shared.add(live)
    }

    func close() {
        for text in waiting { text.arrive(nil) }
        if let new = here.session, new !== live {
            Sessions.shared.remove(new)
            new.disconnect()
        }
        here.leave()
        reconnectAnswer?.finish()
        there.leave()
        Sessions.shared.remove(live)
        live.disconnect()
        terminal.makeRoom()
    }

    func run(_ state: State, _ event: Event, _ wanted: String?) async -> Outcome {
        _ = here.goBack(to: live)
        live.setVisible(true)
        await until { self.live.status.canWrite }
        await enter(state)
        said.removeAll { $0 != "Verificando a conexão…" }
        base = terminal.sent.count
        grids = terminal.state.withLock { $0.grids.count }
        await perform(event, state)

        let want = wanted?.components(separatedBy: " | ").map { $0 == "—" ? "" : $0 }
        func look() { if let notice = live.notice, !seen.contains(notice) { seen.append(notice) } }
        // What the page shows while the state lasts.
        func current() -> String { look(); return page }
        var outcome = Outcome()
        await settle(want == nil) {
            guard let want else { return false }
            let page = current()
            return bytes == want[0] && !page.isEmpty && want[3].hasPrefix(page)
        }
        outcome.now = bytes
        let during = current()
        let repeatedReconnect = state == .reconnecting && event == .reconnect
        if repeatedReconnect {
            XCTAssertTrue(here.reconnecting)
            XCTAssertTrue(here.session === live)
            XCTAssertTrue(reconnectAccess.calls.isEmpty)
            reconnectAnswer?.yield(())
            reconnectAnswer?.finish()
        }
        finish()
        await settle(want == nil) {
            look()
            return after(outcome.now) == want?[1] && shown(during) == want?[3] && words == want?[4]
        }
        outcome.later = after(outcome.now)
        outcome.lost = typed.filter { !self.bytes.components(separatedBy: " ").contains($0) }.joined(separator: " ")
        outcome.shows = shown(during)
        outcome.says = words
        if repeatedReconnect {
            XCTAssertEqual(reconnectAccess.calls.count, 1)
            XCTAssertNotNil(here.session)
            XCTAssertFalse(here.session === live)
            XCTAssertFalse(Sessions.shared.has(live))
            if let id = machine.id { XCTAssertEqual(Sessions.shared.open(on: id), 1) }
        }
        return outcome
    }

    // MARK: States

    private func enter(_ state: State) async {
        guard state != .first else { return }
        terminal.say("$ ")
        await until { self.said == ["$"] }
        func type(_ text: String) { live.send(.text(text), in: here.id); typed.append(text) }
        switch state {
        case .first, .typing: break
        case .outside: if !Sessions.shared.outside([]).contains(live) { typed.append("na lista") }
        case .place:
            if let text = live.drop(in: here.id, limit: .seconds(60)) { waiting.append(text) }
            typed.append("solto0")
            type("a")
        case .question:
            live.paste("linhas\n\n\n\n\n\n", from: .menu, in: here.id)
            typed.append("linhas")
            await until { self.live.status.question != nil }
            type("a")
        case .composing:
            live.send(.marked("ni"), in: here.id)
            typed.append("ni")
        case .away:
            live.suspend()
            isOut = true
        case .stuck, .passing, .flying:
            terminal.state.withLock { $0.isFull = true }
            type("a")
            await until { self.terminal.state.withLock { $0.waiting.count } == 1 }
            if state == .flying { return await live.input.drain() }
            type("b")
            guard state == .passing else { return }
            await live.input.drain()
            _ = there.goBack(to: live)
            live.take(there.id)
            live.setVisible(true)
        case .checking:
            terminal.state.withLock { $0.holdsProbe = true }
            live.suspend()
            live.resume()
            live.setVisible(true)
            await until { self.terminal.state.withLock { $0.probed } == 1 && self.live.showsCheck }
        case .dropped, .reconnecting:
            terminal.end(.dropped)
            await until { self.live.hasEnded }
            if state == .reconnecting {
                let (response, answer) = AsyncStream<Void>.makeStream()
                reconnectAnswer = answer
                here.retry(user: { _ in "demo" }, access: reconnectAccess, reopening: { [weak self] machine in
                    self?.waitingForList = true
                    for await _ in response { return .open(machine) }
                    return .removed
                })
                await until { self.waitingForList }
                XCTAssertTrue(waitingForList)
            }
        case .ended:
            terminal.end(.remoteExit(7))
            await until { self.live.hasEnded }
        }
    }

    /// Whoever would write now.
    private var window: SceneID { live.holder ?? here.id }

    // MARK: Events

    private func perform(_ event: Event, _ state: State) async {
        func enterKey() { live.send(.key(.enter), in: window); typed.append("Enter") }
        func drop(_ limit: Duration = .seconds(60)) -> ExpectedText? {
            typed.append("solto")
            let text = live.drop(in: window, limit: limit)
            enterKey()
            return text
        }
        switch event {
        case .key:
            live.press(.text("x"), in: window)
            typed.append("x")
            enterKey()
        case .paste:
            live.paste("colado", from: .menu, in: window)
            typed.append("colado")
            enterKey()
        case .symbol:
            live.press(.text("/"), in: window)
            typed.append("/")
            enterKey()
        case .dictation:
            live.press(.dictation("ditado"), in: window)
            typed.append("ditado")
            enterKey()
        case .refuse: if let question = live.status.question { live.send(.answer(question, false), in: window) }
        case .own: waiting.removeFirst().arrive(nil)
        case .goesOn:
            waiting.removeFirst().arrive(nil)
            // The notice comes in the same step as the loss, so no key fits between them.
            if live.notice == nil || said.isEmpty { typed.append("sem aviso") }
            live.send(.text("x"), in: window)
            typed.append("x")
            enterKey()
        case .zero: terminal.end(.remoteExit(0))
        case .gone:
            let old = [here, there].first { $0.id == window }
            old?.leave()
            isGone = true
        case .arrives: drop()?.arrive("solto")
        case .fails: drop()?.arrive(nil)
        case .expires: _ = drop(.milliseconds(50))
        case .focus: live.send(.lostFocus, in: window)
        case .resize: live.resize(Shell.Grid(columns: 30, rows: 5))
        case .output: terminal.say("\r\nSenha: ")
        case .away:
            live.suspend()
            live.resume()
            live.setVisible(true)
        case .window:
            // The third one, when two of them are already in this.
            let other = state == .passing ? here : there
            _ = other.goBack(to: live)
            live.take(other.id)
            live.setVisible(true)
        case .drop: terminal.end(.dropped)
        // The Session that ended goes only when the new connection opens.
        case .reconnect:
            let first = here.attemptID
            here.retry(user: { _ in "demo" }, access: reconnectAccess, reopening: { .open($0) })
            if state == .reconnecting {
                XCTAssertNotNil(first)
                XCTAssertEqual(here.attemptID, first)
            }
        case .disconnect: live.disconnect()
        case .close:
            Sessions.shared.remove(live)
            here.leave()
        }
    }

    /// Whatever the state waited for comes.
    private func finish() {
        if isOut {
            isOut = false
            live.resume()
            live.setVisible(true)
        }
        if isGone, here.goBack(to: live) {
            // As the page of a window that waited does.
            if live.holder == nil { live.take(here.id) }
            live.setVisible(true)
        }
        live.send(.unmark, in: window)
        for (index, text) in waiting.enumerated() { text.arrive("solto\(index)") }
        if let question = live.status.question { live.send(.answer(question, true), in: window) }
        terminal.makeRoom()
        let probes = terminal.state.withLock { state in
            state.holdsProbe = false
            return state.probes.keys.sorted()
        }
        for probe in probes { terminal.answer(probe) }
    }

    // MARK: What there is to see

    private var bytes: String {
        var rest = Substring(terminal.sent.dropFirst(base)), words: [String] = []
        while !rest.isEmpty {
            let word = ["linhas\r\r\r\r\r\r", "solto0", "solto", "colado", "ditado", "ni", "\r"].first { rest.hasPrefix($0) } ?? String(rest.prefix(1))
            words.append(word == "\r" ? "Enter" : word.trimmingCharacters(in: .newlines))
            rest = rest.dropFirst(word.count)
        }
        if terminal.state.withLock({ $0.grids.dropFirst(grids).contains { $0.columns == 30 } }) { words.append("tamanho") }
        return words.joined(separator: " ")
    }

    private func after(_ now: String) -> String {
        var rest = bytes.components(separatedBy: " ")
        for word in now.components(separatedBy: " ") { if let index = rest.firstIndex(of: word) { rest.remove(at: index) } }
        return rest.joined(separator: " ")
    }

    private var page: String {
        let window = [here, there].first { $0.id == live.holder } ?? here
        if live.isClosed || !Sessions.shared.has(live) {
            if let new = here.session, new !== live { return "conexão nova, sem a saída anterior" }
            return live.isClosed ? "Desconectado" : "Máquinas"
        }
        if isOut { return "nada, o app está fora" }
        if window.session !== live { return "Máquinas" }
        var parts: [String] = []
        if case .ended(let ending) = live.state { parts.append("saída e painel “\(short(ending.title))”" + (ending.text.hasSuffix(SessionEnding.unsent) ? ", que avisa do que não chegou" : "")) }
        if live.showsCheck { parts.append("“Verificando a conexão…”") }
        else if let coming = live.coming { parts.append(coming == .soon ? "“\(LiveSession.coming)”" : "aviso da espera, com Desconectar") }
        if live.status.question != nil { parts.append("Confirmar colagem") }
        return parts.isEmpty ? "terminal" : parts.joined(separator: " e ")
    }

    private func shown(_ during: String) -> String {
        ([during] + (page == during || page == "terminal" ? [] : [page]) + seen.map { "“\(short($0))”" }).joined(separator: ", depois ")
    }

    /// The end also lets go of the write that held the Session back. The window may then get it, and tell the
    /// loss, a moment before the end arrives. The panel says it in any case.
    private var words: String {
        let said = live.hasEnded ? said.filter { !$0.hasPrefix(SessionEnding.unsent.dropLast()) } : said
        // A block of output may come before or after a notice.
        let inOrder = said.filter { $0 != "Senha:" } + said.filter { $0 == "Senha:" }
        return inOrder.map { "“\(short($0))”" }.joined(separator: ", ")
    }
    private func short(_ text: String) -> String { text.replacingOccurrences(of: machine.name, with: "{máquina}").replacingOccurrences(of: "\n", with: " / ") }

    // MARK: Waiting

    /// Until it is as the table says, and then a little more, for what should not come. Without a table, long enough.
    private func settle(_ blind: Bool, _ done: @MainActor () -> Bool) async {
        if blind { try? await Task.sleep(for: .milliseconds(1500)) } else { await until(done) }
        try? await Task.sleep(for: .milliseconds(100))
        _ = done()
    }

    private func until(_ done: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(6)
        while !done(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

private enum Table {
    static func key(_ state: State, _ event: Event) -> String { "\(state.rawValue) · \(event.rawValue)" }

    static func impossible(_ state: State, _ event: Event) -> String? {
        switch event {
        case .reconnect, .close: state.isOver ? nil : "Só aparece no painel do fim"
        case .output, .drop, .disconnect: state.isOver ? "A conexão já acabou" : state == .away && event == .disconnect ? "Ninguém toca num app que está fora" : nil
        case .refuse where state != .question: "Não há pergunta"
        case .own where state != .place, .goesOn where state != .place: "Nenhum texto é esperado"
        case .zero where state.isOver: "A conexão já acabou"
        case .focus where state == .question: "Só a pergunta toma o foco, e o app não conta isso como perda"
        case .key, .paste, .symbol, .arrives, .fails, .expires, .focus, .away, .window: state == .away ? "Ninguém toca num app que está fora" : nil
        default: nil
        }
    }

    static let cells: [String: String] = Dictionary(uniqueKeysWithValues: text.split(separator: "\n").map { line in
        let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
        return (parts[0], parts[1])
    })

    /// State and event, a tab, then: goes out at once | goes out later | discarded | page | VoiceOver.
    static let text = """
    À espera da primeira saída · Tecla e Enter	x Enter | — | — | terminal | —
    À espera da primeira saída · Colagem e Enter	colado Enter | — | — | terminal | —
    À espera da primeira saída · Tecla extra de texto e Enter	/ Enter | — | — | terminal | —
    À espera da primeira saída · Ditado e Enter	ditado Enter | — | — | terminal | —
    À espera da primeira saída · Texto arrastado que chega	solto Enter | — | — | terminal | —
    À espera da primeira saída · Texto arrastado que falha	— | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    À espera da primeira saída · Texto arrastado que vence o prazo	— | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    À espera da primeira saída · Perda de foco	— | — | — | terminal | —
    À espera da primeira saída · Ajuste de tamanho	tamanho | — | — | terminal | —
    À espera da primeira saída · Saída da Máquina	— | — | — | terminal | “Senha:”
    À espera da primeira saída · Ida e volta do fundo	— | — | — | terminal | —
    À espera da primeira saída · Abrir em outra janela	— | — | — | terminal | —
    À espera da primeira saída · Queda	— | — | — | saída e painel “A conexão com {máquina} caiu” | —
    À espera da primeira saída · O shell sai com zero	— | — | — | Desconectado | —
    À espera da primeira saída · A janela fecha, e outra volta à Sessão	— | — | — | Máquinas | —
    À espera da primeira saída · Desconectar	— | — | — | Desconectado | —
    Digitando · Tecla e Enter	x Enter | — | — | terminal | —
    Digitando · Colagem e Enter	colado Enter | — | — | terminal | —
    Digitando · Tecla extra de texto e Enter	/ Enter | — | — | terminal | —
    Digitando · Ditado e Enter	ditado Enter | — | — | terminal | —
    Digitando · Texto arrastado que chega	solto Enter | — | — | terminal | —
    Digitando · Texto arrastado que falha	— | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Digitando · Texto arrastado que vence o prazo	— | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Digitando · Perda de foco	— | — | — | terminal | —
    Digitando · Ajuste de tamanho	tamanho | — | — | terminal | —
    Digitando · Saída da Máquina	— | — | — | terminal | “Senha:”
    Digitando · Ida e volta do fundo	— | — | — | terminal | —
    Digitando · Abrir em outra janela	— | — | — | terminal | —
    Digitando · Queda	— | — | — | saída e painel “A conexão com {máquina} caiu” | —
    Digitando · O shell sai com zero	— | — | — | Desconectado | —
    Digitando · A janela fecha, e outra volta à Sessão	— | — | — | Máquinas | —
    Digitando · Desconectar	— | — | — | Desconectado | —
    Compondo · Tecla e Enter	ni x Enter | — | — | terminal | —
    Compondo · Colagem e Enter	ni colado Enter | — | — | terminal | —
    Compondo · Tecla extra de texto e Enter	ni / Enter | — | — | terminal | —
    Compondo · Ditado e Enter	ni ditado Enter | — | — | terminal | —
    Compondo · Texto arrastado que chega	ni solto Enter | — | — | terminal | —
    Compondo · Texto arrastado que falha	ni | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Compondo · Texto arrastado que vence o prazo	ni | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Compondo · Perda de foco	— | — | ni | terminal, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Compondo · Ajuste de tamanho	tamanho | ni | — | terminal | —
    Compondo · Saída da Máquina	— | ni | — | terminal | “Senha:”
    Compondo · Ida e volta do fundo	— | — | ni | terminal, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Compondo · Abrir em outra janela	— | — | ni | terminal, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Compondo · Queda	— | — | ni | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | —
    Compondo · O shell sai com zero	— | — | ni | Desconectado | —
    Compondo · A janela fecha, e outra volta à Sessão	— | — | ni | Máquinas, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Compondo · Desconectar	— | — | ni | Desconectado | —
    Texto arrastado pendente · Tecla e Enter	— | solto0 a x Enter | — | terminal | —
    Texto arrastado pendente · Colagem e Enter	— | solto0 a colado Enter | — | terminal | —
    Texto arrastado pendente · Tecla extra de texto e Enter	— | solto0 a / Enter | — | terminal | —
    Texto arrastado pendente · Ditado e Enter	— | solto0 a ditado Enter | — | terminal | —
    Texto arrastado pendente · O texto esperado falha	— | — | solto0 a | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Texto arrastado pendente · O texto esperado falha, e a linha continua depois do aviso	x Enter | — | solto0 a | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Texto arrastado pendente · Texto arrastado que chega	— | solto0 a solto Enter | — | terminal | —
    Texto arrastado pendente · Texto arrastado que falha	— | solto0 a | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Texto arrastado pendente · Texto arrastado que vence o prazo	— | solto0 a | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Texto arrastado pendente · Perda de foco	— | — | solto0 a | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Texto arrastado pendente · Ajuste de tamanho	tamanho | solto0 a | — | terminal | —
    Texto arrastado pendente · Saída da Máquina	— | solto0 a | — | terminal | “Senha:”
    Texto arrastado pendente · Ida e volta do fundo	— | — | solto0 a | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Texto arrastado pendente · Abrir em outra janela	— | — | solto0 a | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Texto arrastado pendente · Queda	— | — | solto0 a | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | —
    Texto arrastado pendente · O shell sai com zero	— | — | solto0 a | Desconectado | —
    Texto arrastado pendente · A janela fecha, e outra volta à Sessão	— | — | solto0 a | Máquinas, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Texto arrastado pendente · Desconectar	— | — | solto0 a | Desconectado | —
    Colagem pendente · Tecla e Enter	— | linhas a x Enter | — | Confirmar colagem | —
    Colagem pendente · Colagem e Enter	— | linhas a colado Enter | — | Confirmar colagem | —
    Colagem pendente · Tecla extra de texto e Enter	— | linhas a / Enter | — | Confirmar colagem | —
    Colagem pendente · Ditado e Enter	— | linhas a ditado Enter | — | Confirmar colagem | —
    Colagem pendente · Recusar a colagem	— | — | linhas a | terminal, depois “Colagem cancelada. O que você digitou depois também foi descartado.” | “Colagem cancelada. O que você digitou depois também foi descartado.”
    Colagem pendente · Texto arrastado que chega	— | linhas a solto Enter | — | Confirmar colagem | —
    Colagem pendente · Texto arrastado que falha	— | linhas a | solto Enter | Confirmar colagem, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Colagem pendente · Texto arrastado que vence o prazo	— | linhas a | solto Enter | Confirmar colagem, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Colagem pendente · Ajuste de tamanho	tamanho | linhas a | — | Confirmar colagem | —
    Colagem pendente · Saída da Máquina	— | linhas a | — | Confirmar colagem | “Senha:”
    Colagem pendente · Ida e volta do fundo	— | — | linhas a | terminal, depois “A colagem foi cancelada. O que você digitou depois também foi descartado.” | “A colagem foi cancelada. O que você digitou depois também foi descartado.”
    Colagem pendente · Abrir em outra janela	— | — | linhas a | terminal, depois “A colagem foi cancelada. O que você digitou depois também foi descartado.” | “A colagem foi cancelada. O que você digitou depois também foi descartado.”
    Colagem pendente · Queda	— | — | linhas a | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | —
    Colagem pendente · O shell sai com zero	— | — | linhas a | Desconectado | —
    Colagem pendente · A janela fecha, e outra volta à Sessão	— | — | linhas a | Máquinas, depois “A colagem foi cancelada. O que você digitou depois também foi descartado.” | “A colagem foi cancelada. O que você digitou depois também foi descartado.”
    Colagem pendente · Desconectar	— | — | linhas a | Desconectado | —
    Escrita presa, sem espaço · Tecla e Enter	— | a b x Enter | — | terminal | —
    Escrita presa, sem espaço · Colagem e Enter	— | a b colado Enter | — | terminal | —
    Escrita presa, sem espaço · Tecla extra de texto e Enter	— | a b / Enter | — | terminal | —
    Escrita presa, sem espaço · Ditado e Enter	— | a b ditado Enter | — | terminal | —
    Escrita presa, sem espaço · Texto arrastado que chega	— | a b solto Enter | — | terminal | —
    Escrita presa, sem espaço · Texto arrastado que falha	— | a b | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Escrita presa, sem espaço · Texto arrastado que vence o prazo	— | a b | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Escrita presa, sem espaço · Perda de foco	— | a b | — | terminal | —
    Escrita presa, sem espaço · Ajuste de tamanho	— | a b tamanho | — | terminal | —
    Escrita presa, sem espaço · Saída da Máquina	— | a b | — | terminal | “Senha:”
    Escrita presa, sem espaço · Ida e volta do fundo	— | a | b | terminal, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Escrita presa, sem espaço · Abrir em outra janela	— | a | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Escrita presa, sem espaço · Queda	— | — | a b | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | —
    Escrita presa, sem espaço · O shell sai com zero	— | — | a b | Desconectado | —
    Escrita presa, sem espaço · A janela fecha, e outra volta à Sessão	— | a | b | Máquinas, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Escrita presa, sem espaço · Desconectar	— | — | a b | Desconectado | —
    Escrita presa, sem nada atrás · Tecla e Enter	— | a x Enter | — | terminal | —
    Escrita presa, sem nada atrás · Colagem e Enter	— | a colado Enter | — | terminal | —
    Escrita presa, sem nada atrás · Tecla extra de texto e Enter	— | a / Enter | — | terminal | —
    Escrita presa, sem nada atrás · Ditado e Enter	— | a ditado Enter | — | terminal | —
    Escrita presa, sem nada atrás · Texto arrastado que chega	— | a solto Enter | — | terminal | —
    Escrita presa, sem nada atrás · Texto arrastado que falha	— | a | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Escrita presa, sem nada atrás · Texto arrastado que vence o prazo	— | a | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Escrita presa, sem nada atrás · Perda de foco	— | a | — | terminal | —
    Escrita presa, sem nada atrás · Ajuste de tamanho	— | a tamanho | — | terminal | —
    Escrita presa, sem nada atrás · Saída da Máquina	— | a | — | terminal | “Senha:”
    Escrita presa, sem nada atrás · Ida e volta do fundo	— | a | — | terminal | —
    Escrita presa, sem nada atrás · Abrir em outra janela	— | a | — | aviso da espera, com Desconectar | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”
    Escrita presa, sem nada atrás · Queda	— | — | a | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | —
    Escrita presa, sem nada atrás · O shell sai com zero	— | — | a | Desconectado | —
    Escrita presa, sem nada atrás · A janela fecha, e outra volta à Sessão	— | a | — | Máquinas | —
    Escrita presa, sem nada atrás · Desconectar	— | — | a | Desconectado | —
    Fora do app · Ditado e Enter	— | — | ditado Enter | nada, o app está fora, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Fora do app · Ajuste de tamanho	tamanho | — | — | nada, o app está fora | —
    Fora do app · Saída da Máquina	— | — | — | nada, o app está fora | —
    Fora do app · Queda	— | — | — | nada, o app está fora, depois saída e painel “A conexão com {máquina} caiu” | —
    Fora do app · O shell sai com zero	— | — | — | Desconectado | —
    Fora do app · A janela fecha, e outra volta à Sessão	— | — | — | nada, o app está fora | —
    Verificação na volta do fundo · Tecla e Enter	— | — | x Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Verificação na volta do fundo · Colagem e Enter	— | — | colado Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Verificação na volta do fundo · Tecla extra de texto e Enter	— | — | / Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Verificação na volta do fundo · Ditado e Enter	— | — | ditado Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Verificação na volta do fundo · Texto arrastado que chega	— | — | solto Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Verificação na volta do fundo · Texto arrastado que falha	— | — | solto Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Verificação na volta do fundo · Texto arrastado que vence o prazo	— | — | solto Enter | “Verificando a conexão…”, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Verificando a conexão…”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Verificação na volta do fundo · Perda de foco	— | — | — | “Verificando a conexão…” | “Verificando a conexão…”
    Verificação na volta do fundo · Ajuste de tamanho	tamanho | — | — | “Verificando a conexão…” | “Verificando a conexão…”
    Verificação na volta do fundo · Saída da Máquina	— | — | — | “Verificando a conexão…” | “Verificando a conexão…”, “Senha:”
    Verificação na volta do fundo · Ida e volta do fundo	— | — | — | “Verificando a conexão…” | “Verificando a conexão…”, “Verificando a conexão…”
    Verificação na volta do fundo · Abrir em outra janela	— | — | — | “Verificando a conexão…” | “Verificando a conexão…”
    Verificação na volta do fundo · Queda	— | — | — | saída e painel “A conexão com {máquina} caiu” | “Verificando a conexão…”
    Verificação na volta do fundo · O shell sai com zero	— | — | — | Desconectado | “Verificando a conexão…”
    Verificação na volta do fundo · A janela fecha, e outra volta à Sessão	— | — | — | Máquinas | “Verificando a conexão…”
    Verificação na volta do fundo · Desconectar	— | — | — | Desconectado | “Verificando a conexão…”
    Posse passando para outra janela · Tecla e Enter	— | a | b x Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Colagem e Enter	— | a | b colado Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Tecla extra de texto e Enter	— | a | b / Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Ditado e Enter	— | a | b ditado Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Texto arrastado que chega	— | a | b solto Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Texto arrastado que falha	— | a | b solto Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Texto arrastado que vence o prazo	— | a | b solto Enter | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Perda de foco	— | a | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Ajuste de tamanho	— | a tamanho | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Saída da Máquina	— | a | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”, “Senha:”
    Posse passando para outra janela · Ida e volta do fundo	— | a | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Abrir em outra janela	— | a | b | aviso da espera, com Desconectar, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “Trazendo a sessão para esta janela…”, “{máquina} ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar.”, “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Queda	— | — | a b | saída e painel “A conexão com {máquina} caiu”, que avisa do que não chegou | —
    Posse passando para outra janela · O shell sai com zero	— | — | a b | Desconectado | —
    Posse passando para outra janela · A janela fecha, e outra volta à Sessão	— | a | b | terminal, depois “O que você digitou ou colou por último pode não ter chegado a {máquina}.” | “O que você digitou ou colou por último pode não ter chegado a {máquina}.”
    Posse passando para outra janela · Desconectar	— | — | a b | Desconectado | —
    Queda · Tecla e Enter	— | — | x Enter | saída e painel “A conexão com {máquina} caiu” | —
    Queda · Colagem e Enter	— | — | colado Enter | saída e painel “A conexão com {máquina} caiu” | —
    Queda · Tecla extra de texto e Enter	— | — | / Enter | saída e painel “A conexão com {máquina} caiu” | —
    Queda · Ditado e Enter	— | — | ditado Enter | saída e painel “A conexão com {máquina} caiu” | —
    Queda · Texto arrastado que chega	— | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | —
    Queda · Texto arrastado que falha	— | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | —
    Queda · Texto arrastado que vence o prazo	— | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | —
    Queda · Perda de foco	— | — | — | saída e painel “A conexão com {máquina} caiu” | —
    Queda · Ajuste de tamanho	— | — | — | saída e painel “A conexão com {máquina} caiu” | —
    Queda · Ida e volta do fundo	— | — | — | saída e painel “A conexão com {máquina} caiu” | —
    Queda · Abrir em outra janela	— | — | — | saída e painel “A conexão com {máquina} caiu” | —
    Queda · A janela fecha, e outra volta à Sessão	— | — | — | Máquinas, depois saída e painel “A conexão com {máquina} caiu” | —
    Queda · Reconectar	— | — | — | conexão nova, sem a saída anterior | —
    Queda · Fechar a aba	— | — | — | Máquinas | —
    Reconexão, antes da resposta da lista · Tecla e Enter	— | — | x Enter | saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · Colagem e Enter	— | — | colado Enter | saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · Tecla extra de texto e Enter	— | — | / Enter | saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · Ditado e Enter	— | — | ditado Enter | saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · Texto arrastado que chega	— | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · Texto arrastado que falha	— | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · Texto arrastado que vence o prazo	— | — | solto Enter | saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · Perda de foco	— | — | — | saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · Ajuste de tamanho	— | — | — | saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · Ida e volta do fundo	— | — | — | saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · Abrir em outra janela	— | — | — | saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · A janela fecha, e outra volta à Sessão	— | — | — | Máquinas, depois saída e painel “A conexão com {máquina} caiu” | —
    Reconexão, antes da resposta da lista · Reconectar	— | — | — | saída e painel “A conexão com {máquina} caiu”, depois conexão nova, sem a saída anterior | —
    Reconexão, antes da resposta da lista · Fechar a aba	— | — | — | Máquinas | —
    Encerrada · Tecla e Enter	— | — | x Enter | saída e painel “Sessão encerrada” | —
    Encerrada · Colagem e Enter	— | — | colado Enter | saída e painel “Sessão encerrada” | —
    Encerrada · Tecla extra de texto e Enter	— | — | / Enter | saída e painel “Sessão encerrada” | —
    Encerrada · Ditado e Enter	— | — | ditado Enter | saída e painel “Sessão encerrada” | —
    Encerrada · Texto arrastado que chega	— | — | solto Enter | saída e painel “Sessão encerrada” | —
    Encerrada · Texto arrastado que falha	— | — | solto Enter | saída e painel “Sessão encerrada” | —
    Encerrada · Texto arrastado que vence o prazo	— | — | solto Enter | saída e painel “Sessão encerrada” | —
    Encerrada · Perda de foco	— | — | — | saída e painel “Sessão encerrada” | —
    Encerrada · Ajuste de tamanho	— | — | — | saída e painel “Sessão encerrada” | —
    Encerrada · Ida e volta do fundo	— | — | — | saída e painel “Sessão encerrada” | —
    Encerrada · Abrir em outra janela	— | — | — | saída e painel “Sessão encerrada” | —
    Encerrada · A janela fecha, e outra volta à Sessão	— | — | — | Máquinas, depois saída e painel “Sessão encerrada” | —
    Encerrada · Reconectar	— | — | — | conexão nova, sem a saída anterior | —
    Encerrada · Fechar a aba	— | — | — | Máquinas | —
    Fora da lista · Tecla e Enter	x Enter | — | — | terminal | —
    Fora da lista · Colagem e Enter	colado Enter | — | — | terminal | —
    Fora da lista · Tecla extra de texto e Enter	/ Enter | — | — | terminal | —
    Fora da lista · Ditado e Enter	ditado Enter | — | — | terminal | —
    Fora da lista · Texto arrastado que chega	solto Enter | — | — | terminal | —
    Fora da lista · Texto arrastado que falha	— | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Fora da lista · Texto arrastado que vence o prazo	— | — | solto Enter | terminal, depois “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.” | “O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.”
    Fora da lista · Perda de foco	— | — | — | terminal | —
    Fora da lista · Ajuste de tamanho	tamanho | — | — | terminal | —
    Fora da lista · Saída da Máquina	— | — | — | terminal | “Senha:”
    Fora da lista · Ida e volta do fundo	— | — | — | terminal | —
    Fora da lista · Abrir em outra janela	— | — | — | terminal | —
    Fora da lista · Queda	— | — | — | saída e painel “A conexão com {máquina} caiu” | —
    Fora da lista · O shell sai com zero	— | — | — | Desconectado | —
    Fora da lista · A janela fecha, e outra volta à Sessão	— | — | — | Máquinas | —
    Fora da lista · Desconectar	— | — | — | Desconectado | —
    """
}
#endif
