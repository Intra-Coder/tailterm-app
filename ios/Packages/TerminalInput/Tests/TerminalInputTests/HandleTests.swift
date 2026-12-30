import Foundation
import Testing
import Shell
@testable import TerminalInput

@MainActor @Test func eachHandleMovesItsOwnEnd() async {
    let f = await Fixture()
    let input = f.input
    f.screen.lines = [Row("alpha beta gamma"), Row("um dois")]
    f.program("x")
    input.select(.word, at: Cell(7, 0))
    #expect(input.selectedText()?.text == "beta")
    input.grab(.end)
    input.extendSelection(to: Cell(12, 0))
    #expect(input.selectedText()?.text == "beta ga")
    input.extendSelection(to: Cell(1, 1))
    #expect(input.selectedText()?.text == "beta gamma\num")
    input.grab(.start)
    input.extendSelection(to: Cell(8, 0))
    #expect(input.selectedText()?.text == "ta gamma\num")
    // Past the other end, the two change places.
    input.extendSelection(to: Cell(4, 1))
    #expect(input.selectedText()?.text == "m do")
    #expect(input.selection?.range == Cell(1, 1)...Cell(4, 1))
    input.clearSelection()
    input.grab(.end)
    input.extendSelection(to: Cell(3, 0))
    #expect(input.selection == nil)
}

@MainActor @Test func theFixedEndFollowsItsRow() async {
    let f = await Fixture()
    f.input.select(.character, at: Cell(0, 1), through: Cell(1, 1))
    f.input.grab(.end)
    f.screen.lines.append(Row("five"))
    f.program("x")
    f.input.extendSelection(to: Cell(3, 0))
    #expect(f.input.selectedText()?.text == "four")
}

@Test func handlesCanBeTouched() {
    let bounds = CGRect(x: 0, y: 0, width: 320, height: 200)
    for knob in [CGPoint(x: 8, y: -5), CGPoint(x: 318, y: 205), CGPoint(x: 100, y: 100)] {
        let target = SelectionHandles.target(knob, in: bounds)
        #expect(target.width == 44 && target.height == 44)
        #expect(bounds.contains(target))
    }
    // One letter in the first row: the nearer knob wins, although the targets overlap.
    let start = CGPoint(x: 8, y: -5), end = CGPoint(x: 15, y: 21)
    #expect(SelectionHandles.hit(CGPoint(x: 8, y: 2), start: start, end: end, in: bounds) == .start)
    #expect(SelectionHandles.hit(CGPoint(x: 16, y: 18), start: start, end: end, in: bounds) == .end)
    #expect(SelectionHandles.hit(CGPoint(x: 16, y: 18), start: start, end: nil, in: bounds) == .start)
    #expect(SelectionHandles.hit(CGPoint(x: 100, y: 100), start: start, end: end, in: bounds) == nil)
}
