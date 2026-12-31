import Testing
import Shell
@testable import TerminalInput

@MainActor private func fixture(_ lines: [String]) async -> Fixture {
    let f = await Fixture()
    show(f, lines)
    f.input.skipSpoken()
    return f
}

/// The rows as a program left them, with the cursor after the last text.
@MainActor private func show(_ f: Fixture, _ lines: [String]) {
    f.screen.lines = lines.map { Row($0) }
    f.screen.place = Cell(lines.last?.count ?? 0, f.screen.first + lines.count - 1)
    f.program("x")
}

@MainActor @Test func speaksWhatCameSinceTheLastTime() async {
    let f = await fixture(["$ "])
    show(f, ["$ ola", "Olá", "$ "])
    #expect(f.input.takeSpoken() == "ola\nOlá\n$")
    #expect(f.input.takeSpoken() == nil)
    show(f, ["$ ola", "Olá", "$ ", "Senha: "])
    #expect(f.input.takeSpoken() == "Senha:")
}

@MainActor @Test func aLongBlockKeepsItsEnd() async {
    let f = await fixture(["$ "])
    show(f, ["$ "] + (1...8).map { "linha \($0)" })
    #expect(f.input.takeSpoken() == "linha 6\nlinha 7\nlinha 8\nmais 5 linhas")
    show(f, ["$ "] + (1...12).map { "linha \($0)" })
    #expect(f.input.takeSpoken() == "linha 10\nlinha 11\nlinha 12\nmais 1 linha")
}

/// The keys go to the Machine only. With no echo the cursor does not move, and nothing is said.
@MainActor @Test func typingWithoutEchoIsNeverSpoken() async {
    let f = await fixture(["$ "])
    show(f, ["$ entrar", "Senha: "])
    #expect(f.input.takeSpoken() == "entrar\nSenha:")
    f.input.send(.text("segredo"))
    f.program("")
    #expect(f.input.takeSpoken() == nil)
    show(f, ["$ entrar", "Senha: ", "Bem-vindo"])
    #expect(f.input.takeSpoken() == "Bem-vindo")
}

@MainActor @Test func theLineBeingTypedWaitsForItsEnd() async {
    let f = await fixture(["$ "])
    for typed in ["$ o", "$ ol", "$ o"] {
        show(f, [typed])
        #expect(f.input.takeSpoken() == nil)
    }
    // A counter that writes over itself is one line, told when it ends.
    show(f, ["$ x", "10%"])
    #expect(f.input.takeSpoken() == "x\n10%")
    for step in ["9%", "20%", "3%"] {
        show(f, ["$ x", step])
        #expect(f.input.takeSpoken() == nil)
    }
    show(f, ["$ x", "100% pronto", "$ "])
    #expect(f.input.takeSpoken() == "100% pronto\n$")
}

@MainActor @Test func readingBackHearsOfNewOutputOnce() async {
    let f = await fixture(["zero", "um", "dois", "três"])
    for _ in 0..<2 {
        f.input.scroll(rows: 2)
        for _ in 0..<2 {
            show(f, (f.screen.lines.map { $0.slice(from: 0, through: 19) }) + ["mais"])
        }
        #expect(f.input.takeSpoken() == "Nova saída")
        show(f, (f.screen.lines.map { $0.slice(from: 0, through: 19) }) + ["mais"])
        #expect(f.input.takeSpoken() == nil)
        f.input.toEnd()
        #expect(f.input.takeSpoken() == nil)
    }
}

/// vim and tmux draw the screen over and over. There VoiceOver reads the screen itself.
@MainActor @Test func aFullScreenProgramIsSilent() async {
    let f = await fixture(["$ "])
    f.screen.alternate = true
    for drawing in [["~", "1,1"], ["texto", "~", "2,1"]] {
        show(f, drawing)
        #expect(f.input.takeSpoken() == nil)
    }
    f.screen.alternate = false
    show(f, ["$ vim", "$ "])
    #expect(f.input.takeSpoken() == nil)
    show(f, ["$ vim", "$ ola", "Olá"])
    #expect(f.input.takeSpoken() == "ola\nOlá")
}

@MainActor @Test func clearingAndLosingRowsGoesOn() async {
    let f = await fixture(["um", "dois", "três"])
    show(f, ["$ "])
    #expect(f.input.takeSpoken() == "$")
    // In one block, with the cursor back on the row where it was.
    f.screen.lines = [Row("$ x"), Row("y")]
    f.input.skipSpoken()
    f.screen.place = Cell(1, f.screen.first)
    f.program(e + "[H" + e + "[2J$ x")
    #expect(f.input.takeSpoken() == "$ x")
    f.screen.first = 50
    show(f, ["a", "b"])
    #expect(f.input.takeSpoken() == "a\nb")
}

// MARK: How often

@MainActor private final class Listener {
    var output: SpokenOutput?
    var on = true
    var said: [(text: String, at: ContinuousClock.Instant)] = []

    /// As long as a busy machine needs.
    func waits(for text: String) async throws {
        for _ in 0..<1000 where said.last?.text.contains(text) != true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(said.last?.text.contains(text) == true)
    }
}

@MainActor @Test func speaksAtMostOncePerPace() async throws {
    let f = await fixture(["$ "])
    let voice = Listener()
    let pace = Duration.milliseconds(80)
    let spoken = SpokenOutput(f.input, pace: pace, allowed: { voice.on }) { text in
        voice.said.append((text, .now))
        voice.output?.finished()
    }
    voice.output = spoken
    for count in 1...40 {
        show(f, ["$ "] + (1...count).map { "linha \($0)" })
        spoken.output()
        try await Task.sleep(for: .milliseconds(5))
    }
    try await voice.waits(for: "linha 40")
    #expect(voice.said.count > 1)
    for (one, next) in zip(voice.said, voice.said.dropFirst()) { #expect(next.at - one.at >= pace) }
}

@MainActor @Test func theNextBlockWaitsForTheVoice() async throws {
    let f = await fixture(["$ "])
    let voice = Listener()
    let spoken = SpokenOutput(f.input, pace: .milliseconds(100), allowed: { true }) { voice.said.append(($0, .now)) }
    show(f, ["$ a", "b"])
    spoken.output()
    try await voice.waits(for: "b")
    show(f, ["$ a", "b", "c"])
    spoken.output()
    try await Task.sleep(for: .milliseconds(300))
    #expect(voice.said.map(\.text) == ["a\nb"])
    spoken.finished()
    try await voice.waits(for: "c")
    #expect(voice.said.map(\.text) == ["a\nb", "c"])
}

@MainActor @Test func silentWithoutVoiceOver() async throws {
    let f = await fixture(["$ "])
    let voice = Listener()
    voice.on = false
    let spoken = SpokenOutput(f.input, pace: .milliseconds(20), allowed: { voice.on }) { voice.said.append(($0, .now)) }
    show(f, ["$ a", "velha"])
    spoken.output()
    try await Task.sleep(for: .milliseconds(80))
    #expect(voice.said.isEmpty)
    // Turned on later, it starts from there.
    voice.on = true
    show(f, ["$ a", "velha", "nova"])
    spoken.output()
    try await voice.waits(for: "nova")
    #expect(voice.said.map(\.text) == ["nova"])
    // Turned off with a block still waiting. Nothing between the two lines lets it out.
    try await Task.sleep(for: .milliseconds(400))
    show(f, ["$ a", "velha", "nova", "tarde"])
    spoken.output()
    voice.on = false
    try await Task.sleep(for: .milliseconds(200))
    #expect(voice.said.map(\.text) == ["nova"])
}
