#if canImport(SwiftTerm)
import Testing
@testable import Shell
@testable import TerminalInput

@MainActor @Test func wordExpandsBothEndsOfAnExistingSelection() {
    let input = TerminalInput(session: TerminalSession(), columns: 12, rows: 4)
    input.receive(.output(Array("café 東 chá".utf8)))
    input.select(.character, at: Cell(2, 0), through: Cell(8, 0))
    #expect(input.selectedText()?.text == "fé 東 c")
    input.select(.word, around: Cell(10, 3))
    #expect(input.selectedText()?.text == "café 東 chá")
    input.select(.line, around: Cell(0, 3))
    #expect(input.selection?.range == Cell(0, 0)...Cell(11, 0))
}

@MainActor @Test func selectionTextJoinsWrapsAndKeepsWideCellsWhole() {
    let input = TerminalInput(session: TerminalSession(), columns: 6, rows: 3)
    input.receive(.output(Array("ab東cd ef".utf8)))
    input.select(.character, at: Cell(3, 0), through: Cell(2, 1))
    #expect(input.selectedText()?.text == "東cd ef")
    input.select(.word, around: Cell(4, 2))
    #expect(input.selectedText()?.text == "ab東cd ef")
    input.select(.character, at: Cell(5, 2))
    #expect(input.selectedText()?.text == nil)
}

@MainActor @Test func edgeSelectionScrollsHistoryEvenWhenTheProgramWantsTheMouse() async {
    let session = TerminalSession()
    let input = TerminalInput(session: session, columns: 8, rows: 3)
    input.setLease(await session.move(to: SceneID()))
    input.receive(.output(Array("one\r\ntwo\r\nthree\r\nfour\r\nfive\u{1b}[?1000h".utf8)))
    input.select(.line, at: Cell(0, 1))
    input.extendSelection(to: Cell(0, 0), scrolling: 1)
    #expect(input.back == 1)
    #expect(input.selectedText()?.text == "two\nthree\nfour")
    input.extendSelection(to: Cell(0, 0), scrolling: 1)
    #expect(input.selectedText()?.text == "one\ntwo\nthree\nfour")
    input.extendSelection(to: Cell(0, 2), scrolling: -1)
    #expect(input.selectedText()?.text == "four")
    input.select(.visible)
    #expect(input.selectedText()?.text == "two\nthree\nfour")
    input.select(.all)
    #expect(input.selectedText()?.text == "one\ntwo\nthree\nfour\nfive")
    await input.drain()
    await session.transmitNext(whenReady: { true }, bracketed: { false }) { _ in
        Issue.record("Local selection sent input")
    }
}
#endif
