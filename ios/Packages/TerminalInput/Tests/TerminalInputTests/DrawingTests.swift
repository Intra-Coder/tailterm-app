import Testing
@testable import Shell
@testable import TerminalInput

@MainActor @Test func cursorAndRoutingFollowTheProgram() async {
    let f = await Fixture()
    #expect(f.input.cursor != nil && f.input.scrollsLocally)
    f.program(e + "[?25l")
    #expect(f.input.cursor == nil)
    for reset in [e + "[?25h", e + "[!p", e + "c"] {
        f.program(e + "[?25l" + reset)
        #expect(f.input.cursor != nil)
    }
    f.program(e + "[?1000h")
    #expect(!f.input.scrollsLocally)
    f.input.setLease(nil)
    #expect(f.input.scrollsLocally && !f.input.canWrite)
}

/// A write that finds the Lease gone tells the view, which otherwise keeps showing live keys.
@MainActor @Test func aLostLeaseIsSeenByTheView() async throws {
    let f = await Fixture()
    var states: [Bool] = []
    f.input.changed = { [input = f.input] in states.append(input.canWrite) }
    _ = await f.session.move(to: SceneID())
    f.input.send(.text("a"))
    await f.input.drain()
    #expect(states.last == false)
}

@MainActor @Test func compositionIsVisibleUntilItLeaves() async {
    let f = await Fixture()
    var changes = 0
    f.input.changed = { changes += 1 }
    f.input.send(.marked("nin"))
    #expect(f.input.markedText == "nin" && changes > 0)
    f.input.send(.unmark)
    #expect(f.input.markedText == nil)
}

#if canImport(SwiftTerm)
@MainActor @Test func realRunsAndCursor() async {
    let input = TerminalInput(session: TerminalSession(), columns: 12, rows: 3)
    let text = "ab" + e + "[1;31mcd" + e + "[0;7mé" + e + "[0m漢x\r\n" + e + "[38;2;1;2;3;48;5;200mz" + e + "[0m"
    input.receive(.output(Array(text.utf8)))
    let rows = input.visibleRuns()
    #expect(rows.count == 3)
    let first = rows[0]
    #expect(first.map(\.text).prefix(5) == ["ab", "cd", "é", "漢", "x    "])
    #expect(first.map(\.column).prefix(5) == [0, 2, 4, 5, 7])
    #expect(first[1].foreground == .palette(1) && first[1].style == .bold)
    #expect(first[2].style == .inverse && first[3].width == 2)
    #expect(rows[1][0].foreground == .rgb(1, 2, 3) && rows[1][0].background == .palette(200))
    #expect(input.cursor == Cell(1, 1))
    input.receive(.ended(.dropped))
    #expect(input.cursor == nil)
}
#endif
