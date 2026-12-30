import Preview
import Foundation

struct PreviewPage: Sendable {
    typealias Anchor = PreviewDocument.Anchor
    typealias Block = PreviewDocument.Block

    struct Row: Identifiable, Sendable {
        struct ID: Hashable, Sendable {
            let anchor: Anchor
            let part: Int
        }

        let id: ID
        let depth: Int
        let quoted: Bool
        let marker: Marker?
        let content: Content
    }

    enum Marker: Sendable { case bullet, number(Int), task(Bool, String) }

    struct Table: Sendable {
        let path: [Int]
        let headers: [String]
        let widths: [Int]
    }

    struct Code: Sendable {
        let path: [Int]
        let value: PreviewDocument.Code
        let columns: Int
        let longLines: [Int: [Substring]]
    }

    enum Content: Sendable {
        case text([PreviewDocument.Run], heading: Int?)
        case rule
        case alert(PreviewDocument.Alert)
        case table(Table, cells: [Block], header: Bool)
        case code(Code, line: Int)
    }

    let document: PreviewDocument
    let rows: [Row]
    private let anchors: [Anchor: Int]

    init(_ document: PreviewDocument) {
        self.document = document
        var builder = Builder()
        for (index, block) in document.blocks.enumerated() {
            if Task.isCancelled { break }
            builder.add(block, path: [index])
        }
        rows = builder.rows
        anchors = builder.anchors
    }

    func row(at position: Int) -> Row.ID? {
        guard let anchor = document.anchor(at: position) else { return nil }
        if let index = anchors[anchor] { return rows[index].id }
        var path = anchor.path
        while !path.isEmpty {
            if let index = anchors[Anchor(path: path)] { return rows[index].id }
            path.removeLast()
        }
        return rows.first?.id
    }

    func codeRow(for id: Row.ID?) -> Row? {
        guard let id, id.anchor.codeLine != nil, let index = anchors[id.anchor] else { return nil }
        return rows[index]
    }

    private struct Builder {
        var rows: [Row] = []
        var anchors: [Anchor: Int] = [:]

        mutating func add(_ block: Block, path: [Int], depth: Int = 0, quoted: Bool = false, marker: Marker? = nil) {
            guard !Task.isCancelled else { return }
            let start = rows.count
            func children(_ quoted: Bool) {
                for (index, child) in block.children.enumerated() {
                    add(child, path: path + [index], depth: depth, quoted: quoted)
                }
            }

            switch block.kind {
            case .heading(let level):
                text(block.runs, path: path, depth: depth, quoted: quoted, marker: marker, heading: level)
            case .paragraph:
                text(block.runs, path: path, depth: depth, quoted: quoted, marker: marker)
            case .rule:
                append(.rule, path: path, depth: depth, quoted: quoted)
            case .quote:
                children(true)
            case .alert(let alert):
                append(.alert(alert), path: path, depth: depth, quoted: true)
                children(true)
            case .unorderedList, .orderedList:
                for (index, item) in block.children.enumerated() {
                    let token: Marker
                    if case .item(let checked?) = item.kind {
                        token = .task(checked, item.plainText)
                    } else if case .orderedList(let number) = block.kind {
                        token = .number(number + index)
                    } else {
                        token = .bullet
                    }
                    add(item, path: path + [index], depth: depth, quoted: quoted, marker: token)
                }
            case .item:
                if block.children.isEmpty || !block.runs.isEmpty {
                    text(block.runs, path: path, depth: depth, quoted: quoted, marker: marker)
                }
                for (index, child) in block.children.enumerated() {
                    let nested = child.kind == .unorderedList || isOrdered(child.kind)
                    add(child, path: path + [index], depth: depth + (nested ? 1 : 0), quoted: quoted,
                        marker: index == 0 && block.runs.isEmpty && !nested ? marker : nil)
                }
            case .code:
                if let code = block.code {
                    var columns = 0
                    var longLines: [Int: [Substring]] = [:]
                    for (line, value) in code.lines.enumerated() {
                        if Task.isCancelled { return }
                        columns = max(columns, value.utf16.count)
                        if value.utf8.count > 256 {
                            var slices: [Substring] = []
                            var start = value.startIndex
                            while start < value.endIndex {
                                let end = value.index(start, offsetBy: 128, limitedBy: value.endIndex) ?? value.endIndex
                                slices.append(value[start..<end])
                                start = end
                            }
                            longLines[line] = slices
                        }
                    }
                    let group = Code(path: path, value: code, columns: min(columns, 256), longLines: longLines)
                    for line in code.lines.indices {
                        if Task.isCancelled { break }
                        append(.code(group, line: line), path: path, depth: depth, quoted: quoted, line: line)
                    }
                }
            case .table(let columns):
                table(block, columns: columns, path: path, depth: depth, quoted: quoted)
            case .header, .body, .row, .cell:
                children(quoted)
            }
            if rows.indices.contains(start), anchors[Anchor(path: path)] == nil {
                anchors[Anchor(path: path)] = start
            }
        }

        private func isOrdered(_ kind: PreviewDocument.Kind) -> Bool {
            if case .orderedList = kind { return true }
            return false
        }

        mutating func table(_ block: Block, columns: Int, path: [Int], depth: Int, quoted: Bool) {
            let headers = block.children.first?.children.first?.children.map(\.plainText) ?? []
            var widths = Array(repeating: 4, count: columns)
            for section in block.children {
                for row in section.children {
                    if Task.isCancelled { return }
                    for (column, cell) in row.children.enumerated() where column < columns {
                        widths[column] = max(widths[column], min(28, cell.plainText.utf16.count))
                    }
                }
            }
            let table = Table(path: path, headers: headers, widths: widths)
            for (sectionIndex, section) in block.children.enumerated() {
                for (rowIndex, row) in section.children.enumerated() {
                    if Task.isCancelled { return }
                    append(.table(table, cells: row.children, header: section.kind == .header),
                           path: path + [sectionIndex, rowIndex], depth: depth, quoted: quoted)
                }
            }
        }

        /// Limit the work in any one text view, including a single large paragraph.
        mutating func text(_ runs: [PreviewDocument.Run], path: [Int], depth: Int, quoted: Bool,
                           marker: Marker?, heading: Int? = nil) {
            var pieces: [PreviewDocument.Run] = []
            var length = 0
            var part = 0
            func flush() {
                append(.text(pieces, heading: part == 0 ? heading : nil), path: path, depth: depth, quoted: quoted,
                       marker: part == 0 ? marker : nil, part: part)
                pieces.removeAll(keepingCapacity: true)
                length = 0
                part += 1
            }
            for run in runs {
                if Task.isCancelled { return }
                if run.image != nil {
                    if !pieces.isEmpty { flush() }
                    pieces.append(run)
                    flush()
                    continue
                }
                var remainder = run.text[...]
                while !remainder.isEmpty {
                    let limit = remainder.index(remainder.startIndex, offsetBy: 2048 - length,
                                                limitedBy: remainder.endIndex) ?? remainder.endIndex
                    let end = limit == remainder.endIndex ? limit : remainder[..<limit].lastIndex(where: \.isWhitespace)
                    let split = end.map { remainder.index(after: $0) } ?? limit
                    let cut = min(split, limit)
                    let piece = remainder[..<cut]
                    pieces.append(run.replacingText(with: String(piece)))
                    length += piece.count
                    remainder = remainder[cut...]
                    if !remainder.isEmpty || length >= 2048 || pieces.count >= 96 { flush() }
                }
            }
            if !pieces.isEmpty || part == 0 { flush() }
        }

        mutating func append(_ content: Content, path: [Int], depth: Int, quoted: Bool,
                             marker: Marker? = nil, part: Int = 0, line: Int? = nil) {
            let anchor = Anchor(path: path, codeLine: line)
            let id = Row.ID(anchor: anchor, part: part)
            if part == 0 { anchors[anchor] = rows.count }
            rows.append(Row(id: id, depth: depth, quoted: quoted, marker: marker, content: content))
        }
    }
}
