import Testing
import WorkspaceLayout

@Test func oneFinalGridPerResize() {
    let initial = Grid(columns: 80, rows: 24)
    let final = Grid(columns: 98, rows: 36)
    var resize = TerminalResize(current: initial)
    for columns in 81...97 {
        #expect(resize.update(Grid(columns: columns, rows: 30), settled: false) == nil)
    }
    #expect(resize.update(final, settled: true) == final)
    #expect(resize.update(final, settled: true) == nil)
    #expect(resize.update(initial, settled: false) == nil)
    #expect(resize.update(final, settled: true) == nil)
    let taller = Grid(columns: 98, rows: 37)
    #expect(resize.update(taller, settled: true) == taller)
    #expect(resize.update(Grid(columns: 0, rows: 30), settled: true) == nil)
    #expect(resize.update(Grid(columns: 98, rows: -1), settled: true) == nil)
    #expect(resize.update(taller, settled: true) == nil)
}
