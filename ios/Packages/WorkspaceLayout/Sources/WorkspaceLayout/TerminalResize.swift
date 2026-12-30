public struct Grid: Equatable, Sendable {
    public let columns: Int
    public let rows: Int

    public init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }
}

/// Keep one per Session. Only a settled measurement can change its last reported grid.
public struct TerminalResize: Sendable {
    private var current: Grid

    public init(current: Grid) {
        self.current = current
    }

    public mutating func update(_ grid: Grid, settled: Bool) -> Grid? {
        guard settled, grid.columns > 0, grid.rows > 0, grid != current else { return nil }
        current = grid
        return grid
    }
}
