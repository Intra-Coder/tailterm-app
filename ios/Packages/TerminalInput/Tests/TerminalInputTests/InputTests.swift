import Synchronization
import Testing
@testable import Shell
@testable import TerminalInput

let e = "\u{1b}"

@MainActor
final class Fixture {
    let session = TerminalSession()
    let input: TerminalInput
    let screen = MemoryScreen()

    init() async {
        input = TerminalInput(session: session, screen: screen)
        input.setLease(await session.move(to: SceneID()))
    }

    func program(_ text: String) {
        input.receive(.output(Array(text.utf8)))
    }

    func sent(bracketed: Bool = false) async -> String {
        await input.drain()
        return await transmitted(session, bracketed: bracketed)
    }
}

func transmitted(_ session: TerminalSession, bracketed: Bool = false) async -> String {
    let bytes = Mutex<[UInt8]>([])
    while true {
        let previous = bytes.withLock { $0.count }
        await session.transmitNext(whenReady: { true }, bracketed: { bracketed }) { write in
            if case .bytes(let data) = write { bytes.withLock { $0 += data } }
            InputPeriod.current?.left()
        }
        if bytes.withLock({ $0.count }) == previous { break }
    }
    return bytes.withLock { String(decoding: $0, as: UTF8.self) }
}

@MainActor @Test func physicalAndOneShotModifiers() async {
    let f = await Fixture()
    let input = f.input
    input.toggle(.control)
    input.toggle(.alt)
    input.send(.text("ca"))
    input.toggle(.alt)
    input.send(.text("Z", .control))
    input.toggle(.control)
    input.send(.text("d", .alt))
    input.send(.text(" ", .control))
    input.send(.key(.tab, .shift))
    input.send(.key(.escape))
    f.program(e + "[?1h" + e + "=")
    input.send(.key(.left))
    input.send(.key(.pad(.one)))
    input.send(.text("x", .alt))
    #expect(await f.sent() == e + "\u{3}a" + e + "\u{1a}" + e + "\u{4}\0" + e + "[Z" + e + e + "OD" + e + "Oq" + e + "x")
    #expect(input.latched.isEmpty)
}

@MainActor @Test func composedTextOnce() async {
    let f = await Fixture()
    let input = f.input
    input.send(.text("ls "))
    input.send(.marked("n"))
    input.send(.marked("ni"))
    input.send(.text("你"))
    input.send(.unmark)
    input.send(.marked("não enviar"))
    input.send(.cancel)
    input.send(.unmark)
    input.send(.marked("ç"))
    input.send(.unmark)
    input.send(.unmark)
    input.send(.dead(.tilde))
    input.send(.text("a"))
    input.send(.dead(.acute))
    input.send(.text("q"))
    input.send(.dead(.grave))
    input.send(.dead(.grave))
    input.send(.dead(.tilde))
    input.send(.cancel)
    input.send(.text("\"'--🍏"))
    input.send(.dictation(" fim"))
    input.send(.key(.enter))
    #expect(await f.sent().utf8.elementsEqual("ls 你çã´q`\"'--🍏 fim\r".utf8))
}

@MainActor @Test func pastePaths() async throws {
    let five = "ç\r\n\r3\n4\r5\n"
    for origin in PasteOrigin.allCases {
        let f = await Fixture()
        let input = f.input
        input.toggle(.control)
        input.toggle(.alt)
        input.send(.paste(origin, nil))
        #expect(input.latched.isEmpty)
        input.send(.paste(origin, ""))
        input.send(.paste(origin, five))
        #expect(await f.sent() == "ç\r\r3\r4\r5\r")
        let six = five + "\u{1b}\0\u{4}\u{5}\u{8}\u{7f}\n"
        input.send(.paste(origin, six))
        input.send(.paste(origin, "other"))
        #expect(await f.sent() == "")
        let request = try #require(input.pending)
        #expect(request.lineCount == 6)
        input.send(.answer(request, false))
        input.send(.answer(request, true))
        #expect(await f.sent() == "")
        input.send(.paste(origin, six))
        await input.drain()
        let next = try #require(input.pending)
        input.send(.answer(request, true))
        input.send(.answer(next, true))
        input.send(.answer(next, true))
        #expect(await f.sent(bracketed: true) == e + "[200~ç\r\r3\r4\r5\r      \r" + e + "[201~")
        #expect(input.pending == nil)
    }
}

@MainActor @Test func multilineAndLossOfFocus() async throws {
    let f = await Fixture()
    let input = f.input
    let six = "1\n2\n3\n4\n5\n6"
    for event: InputEvent in [.text(six), .dictation(six), .paste(.drop, six)] {
        input.send(event)
        #expect(await f.sent() == "")
        let request = try #require(input.pending)
        #expect(request.lineCount == 6)
        input.send(.lostFocus)
        input.send(.answer(request, true))
        #expect(await f.sent() == "")
        #expect(input.pending == nil)
    }
    input.send(.text("a\r\nb"))
    #expect(await f.sent() == "a\rb")
}

@MainActor @Test func readOnlyAfterRevocation() async {
    for action in 0...3 {
        let f = await Fixture()
        let input = f.input
        f.program(e + "[?1000h")
        input.send(.paste(.menu, "1\n2\n3\n4\n5\n6"))
        await input.drain()
        let request = input.pending!
        switch action {
        case 0: input.setLease(nil)
        case 1: _ = await f.session.move(to: SceneID())
        case 2: await f.session.close()
        default: input.receive(.ended(.dropped))
        }
        input.send(.answer(request, true))
        input.send(.key(.enter))
        input.send(.text("x"))
        input.send(.paste(.menu, "x"))
        input.scroll(rows: 3)
        #expect(await f.sent() == "")
        input.scroll(rows: 1)
        #expect(input.back > 0)
        input.select(.visible)
        #expect(input.selectedText()?.text?.isEmpty == false)
        input.clearSelection()
        #expect(input.copyScreen().text != nil)
    }
}

@MainActor @Test func redaction() async {
    let f = await Fixture()
    let secret = "sentinel"
    f.screen.lines = [Row(secret)]
    f.program("x")
    f.input.send(.marked(secret))
    f.input.select(.visible)
    for value: Any in [InputEvent.text(secret), InputEvent.marked(secret), InputEvent.paste(.menu, secret),
                       f.input, f.input.selectedText()!, Row(secret), InputError.closed] {
        #expect(!String(describing: value).contains(secret))
        #expect(!String(reflecting: value).contains(secret))
    }
}

@MainActor @Test func noReplayOnTransfer() async {
    let f = await Fixture()
    let input = f.input
    f.program(e + "[?1000;1006h")
    input.send(.text("old"))
    input.send(.paste(.drop, "old"))
    input.scroll(rows: 3)
    input.send(.marked("old"))
    input.toggle(.control)
    input.setLease(await f.session.move(to: SceneID()))
    input.send(.unmark)
    input.send(.text("new"))
    #expect(await f.sent() == "new")
    input.send(.paste(.view, "1\n2\n3\n4\n5\n6"))
    input.send(.cancel)
    await input.drain()
    #expect(input.pending == nil)
    input.send(.paste(.view, "ok"))
    #expect(await f.sent() == "ok")
}

@MainActor @Test func cancelOnlyTheMarkedText() async {
    let f = await Fixture()
    f.input.send(.dictation("confirmed"))
    f.input.send(.marked("discard"))
    f.input.send(.cancel)
    f.input.send(.unmark)
    f.input.send(.text("!"))
    #expect(await f.sent() == "confirmed!")
}
