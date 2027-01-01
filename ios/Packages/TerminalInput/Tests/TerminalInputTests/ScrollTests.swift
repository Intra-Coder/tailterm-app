import Testing
import Shell
@testable import TerminalInput

@MainActor @Test func alternateAndReset() async {
    let f = await Fixture()
    let input = f.input
    f.program("$ ")
    input.scroll(rows: 9)
    #expect(input.back == 3)
    input.toEnd()
    f.screen.alternate = true
    f.program(e + "[?1049h")
    input.scroll(rows: 2)
    input.scroll(rows: -1)
    f.program(e + "[?1h" + e + "[?1047h")
    input.scroll(rows: 1)
    input.scroll(rows: -1)
    // What the program did not get before it changes is not for the next one.
    #expect(await f.sent() == e + "[A" + e + "[A" + e + "[B" + e + "OA" + e + "OB")
    f.program(e + "[?1007l")
    input.scroll(rows: 3)
    f.screen.alternate = false
    f.program(e + "c$ ")
    input.scroll(rows: 3)
    f.screen.alternate = true
    f.program(e + "[?1049h")
    input.scroll(rows: 1)
    #expect(await f.sent() == e + "[A")
    f.screen.alternate = false
    f.program(e + "[?1049l")
    input.scroll(rows: 2)
    #expect(await f.sent() == "")
}

@MainActor @Test func mousePriorityAndDirection() async {
    let f = await Fixture()
    f.program(e + "[?1002h")
    f.input.scroll(rows: 3, at: Cell(0, 1))
    #expect(await f.sent() == e + "[M`!\"")
    f.screen.alternate = true
    f.program(e + "[?1049h" + e + "[?10")
    f.program("00;1006h")
    f.input.scroll(rows: 2)
    f.input.scroll(rows: 4, at: Cell(4, 9))
    f.input.scroll(rows: 2)
    f.input.scroll(rows: -3)
    #expect(await f.sent() == e + "[<64;5;10M" + e + "[<64;5;10M" + e + "[<65;1;1M")
    f.program(e + "[?1000l")
    f.input.scroll(rows: 1)
    #expect(await f.sent() == e + "[A")
    f.program(e + "[?1003;1015h")
    f.input.scroll(rows: 3)
    #expect(await f.sent() == e + "[96;1;1M")
    f.program(e + "[?1005h")
    f.input.scroll(rows: 3, at: Cell(199, 0))
    #expect(await f.sent() == e + "[M`è!")
}

@MainActor @Test func fragmentedModes() async {
    let f = await Fixture()
    for reset in [e + "[!p", e + "[0!p", e + "c", e + "]0;title" + e + "c", e + "]52;c;aGk=" + e + "c"] {
        f.program(e + "[?1;1000;1006h")
        f.input.scroll(rows: 2)
        f.program(reset)
        f.input.scroll(rows: 3)
        f.program(e + "[?1000h")
        f.input.scroll(rows: 1)
        f.program(e + "c")
    }
    for ignored in ["?1000;1$h", "??1;1000h", "?" + String(repeating: "0;", count: 15) + "1000h"] {
        f.program(e + "[" + ignored)
        f.input.scroll(rows: 3)
    }
    f.program(e + "]0;?1049h [?1049h\u{7}")
    f.input.scroll(rows: 3)
    f.program(e + "[?1049h" + e + "[?" + String(repeating: "0", count: 100) + "1049l")
    f.input.scroll(rows: 3)
    #expect(await f.sent() == "")
    for character in e + "[?1000:1006h" { f.program(String(character)) }
    f.input.scroll(rows: 3)
    #expect(await f.sent() == e + "[<64;1;1M")
}

@MainActor @Test func dragAndGestureExclusion() async {
    let f = await Fixture()
    let grid = Grid(columns: 80, rows: 24, widthPixels: 800, heightPixels: 480)
    f.screen.alternate = true
    f.program(e + "[?1049h")
    let input = f.input
    input.drag(.begin, grid: grid)
    for dy: Double in [15, 30, -30] { input.drag(.move(x: 0, y: 0, dx: 0, dy: dy), grid: grid) }
    #expect(await f.sent() == e + "[A" + e + "[A" + e + "[B")
    f.program(e + "[?1000;1006h")
    input.drag(.begin, grid: grid)
    input.drag(.move(x: 45, y: 185, dx: 0, dy: 60), grid: grid)
    input.drag(.move(x: 900, y: -5, dx: 0, dy: 60), grid: grid)
    #expect(await f.sent() == e + "[<64;5;10M" + e + "[<64;80;1M")
    for event: Drag in [.longPress, .pinch, .select, .move(x: 0, y: 0, dx: 80, dy: 60)] {
        input.drag(.begin, grid: grid)
        input.drag(event, grid: grid)
        input.drag(.move(x: 0, y: 0, dx: 0, dy: 80), grid: grid)
    }
    input.select(.visible)
    input.scroll(rows: 3)
    input.drag(.begin, grid: grid)
    input.drag(.move(x: 0, y: 0, dx: 0, dy: 80), grid: grid)
    #expect(await f.sent() == "")
}

@MainActor @Test func aDragMayBeginWithoutTravel() async {
    let f = await Fixture()
    f.screen.alternate = true
    f.program(e + "[?1049h")
    let grid = Grid(columns: 80, rows: 24, widthPixels: 800, heightPixels: 480)
    f.input.drag(.begin, grid: grid)
    f.input.drag(.move(x: 0, y: 0, dx: 0, dy: 0), grid: grid)
    f.input.drag(.move(x: 0, y: 0, dx: 0, dy: 20), grid: grid)
    #expect(await f.sent() == e + "[A")
}

@MainActor @Test func outputDuringAlternateDrag() async {
    let f = await Fixture()
    f.screen.alternate = true
    f.program(e + "[?1049h")
    let grid = Grid(columns: 80, rows: 24, widthPixels: 800, heightPixels: 480)
    f.input.drag(.begin, grid: grid)
    f.input.drag(.move(x: 0, y: 0, dx: 0, dy: 20), grid: grid)
    f.program("output")
    f.input.drag(.move(x: 0, y: 0, dx: 0, dy: 20), grid: grid)
    #expect(await f.sent() == e + "[A" + e + "[A")
}
