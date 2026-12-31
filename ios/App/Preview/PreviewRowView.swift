import Preview
import SwiftUI

struct PreviewRowView: View {
    let row: PreviewPage.Row
    let session: PreviewSession
    let width: CGFloat
    let documentID: ObjectIdentifier
    @Binding var offsets: [[Int]: CGFloat]
    let focusedLink: AccessibilityFocusState<PreviewLinkOrigin?>.Binding
    let tap: (PreviewLink, PreviewLinkOrigin) -> Void

    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .body) private var cellMinimum = 72.0
    @ScaledMetric(relativeTo: .body) private var cellCharacter = 7.0
    @ScaledMetric(relativeTo: .body) private var codeCharacter = 9.0

    private var indentation: CGFloat { CGFloat(min(row.depth, 3)) * 14 + (row.quoted ? 12 : 0) }
    private var rowWidth: CGFloat { max(1, width - indentation) }

    var body: some View {
        rowContent
            .frame(width: rowWidth, alignment: .leading)
            .padding(.leading, indentation)
            .background(alignment: .leading) {
                if row.quoted {
                    Rectangle().fill(.secondary).frame(width: 2)
                        .padding(.leading, indentation - 12)
                        .accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder private var rowContent: some View {
        switch row.content {
        case .text(let runs, let heading):
            markedText(runs, heading: heading).padding(.vertical, row.id.part == 0 ? 6 : 1)
        case .rule:
            Divider().padding(.vertical, 12).accessibilityHidden(true)
        case .alert(let alert):
            let (title, icon) = alert.presentation
            Label(title, systemImage: icon)
                .font(.headline)
                .accessibilityLabel("Alerta: \(title)")
                .padding(.vertical, 8)
        case .table(let table, let cells, let header):
            tableRow(table, cells: cells, header: header)
        case .code(let group, let line):
            codeLine(group, line: line)
        }
    }

    @ViewBuilder private func markedText(_ runs: [PreviewDocument.Run], heading: Int?) -> some View {
        switch row.marker {
        case .task(let checked, let description):
            let state = checked ? "Marcado" : "Não marcado"
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: checked ? "checkmark.square" : "square").accessibilityHidden(true)
                inline(runs, heading: heading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(state), \(description)")
            .accessibilityActions {
                ForEach(Array(runs.indices), id: \.self) { index in
                    if case .review = runs[index].link, runs[index].image == nil {
                        Button(runs[index].text) { tap(runs[index].link, origin(part: 0)) }
                    } else if let image = runs[index].image, case .review = image.link {
                        Button("Revisar link") { tap(image.link, origin(part: 0)) }
                    }
                }
            }
            .accessibilityFocused(focusedLink, equals: origin(part: 0))
        case .bullet:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").accessibilityHidden(true)
                inline(runs, heading: heading)
            }
        case .number(let number):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "\(number).")
                inline(runs, heading: heading)
            }
        case nil:
            inline(runs, heading: heading)
        }
    }

    private func origin(cell: Int? = nil, fragment: Int = 0, part: Int) -> PreviewLinkOrigin {
        PreviewLinkOrigin(row: row.id, cell: cell, fragment: fragment, part: part)
    }

    private func inline(_ runs: [PreviewDocument.Run], heading: Int? = nil, cell: Int? = nil,
                        fragment: Int = 0) -> some View {
        PreviewInline(runs: runs, heading: heading, session: session, documentID: documentID,
                      origin: origin(cell: cell, fragment: fragment, part: 0), focusedLink: focusedLink, tap: tap)
    }

    @ViewBuilder private func cellText(_ cell: PreviewPage.Table.Cell, index: Int) -> some View {
        if let part = cell.parts.first, cell.parts.count == 1 {
            inline(part.runs, cell: index)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(cell.parts.indices, id: \.self) { part in
                    inline(cell.parts[part].runs, cell: index, fragment: part)
                }
            }
        }
    }

    @ViewBuilder private func tableRow(_ table: PreviewPage.Table, cells: [PreviewPage.Table.Cell], header: Bool) -> some View {
        if size.isAccessibilitySize {
            if !header {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(cells.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "\(table.headers[safe: index] ?? ""):").bold()
                            cellText(cells[index], index: index)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemBackground))
                .padding(.bottom, 6)
            }
        } else {
            let ideal = table.widths.map { max(cellMinimum, CGFloat($0) * cellCharacter + 16) }
            let total = ideal.reduce(0, +)
            let minimum = cellMinimum * CGFloat(ideal.count)
            let target = max(minimum, min(rowWidth, total))
            let flexible = total - minimum
            let weights = ideal.map { value in
                flexible > 0 ? cellMinimum + (target - minimum) * (value - cellMinimum) / flexible : cellMinimum
            }
            let row = HStack(alignment: .top, spacing: 0) {
                ForEach(cells.indices, id: \.self) { index in
                    let cell = cells[index].block
                    let label = table.headers[safe: index] ?? ""
                    let hasActions = cell.runs.contains {
                        if case .review = $0.link { return true }
                        return $0.image != nil
                    }
                    cellText(cells[index], index: index)
                        .font(header ? .body.bold() : .body)
                        .padding(8)
                        .frame(width: weights[safe: index] ?? cellMinimum, alignment: cell.kind.cellAlignment)
                        .accessibilityElement(children: hasActions ? .contain : .ignore)
                        .accessibilityLabel(header || hasActions ? label : "\(label), \(cell.plainText)")
                }
            }
            .background(header ? Color(uiColor: .tertiarySystemFill) : Color(uiColor: .secondarySystemBackground))
            .overlay(alignment: .bottom) { Divider().accessibilityHidden(true) }
            if target > rowWidth + 0.5 {
                PreviewHorizontalScroll(offset: offset(table.path)) { row }
            } else {
                row
            }
        }
    }

    private func offset(_ group: [Int]) -> Binding<CGFloat> {
        Binding(get: { offsets[group, default: 0] }, set: { offsets[group] = $0 })
    }

    private func codeLine(_ code: PreviewPage.Code, line: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if line == 0 {
                ViewThatFits(in: .horizontal) {
                    HStack { codeLabel(code.value); Spacer(minLength: 8); PreviewCopyButton(code: code.value) }
                    VStack(alignment: .leading, spacing: 2) {
                        codeLabel(code.value)
                        PreviewCopyButton(code: code.value)
                    }
                }
                .padding(.horizontal, 8)
            }
            PreviewHorizontalScroll(offset: offset(code.path)) {
                let value = code.value.lines[line]
                if let chunks = code.longLines[line] {
                    LazyHStack(spacing: 0) {
                        ForEach(chunks.indices, id: \.self) { index in
                            Text(verbatim: String(chunks[index])).fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.horizontal, 8)
                } else {
                    Text(verbatim: value.isEmpty ? " " : String(value))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .frame(minWidth: CGFloat(code.columns) * codeCharacter + 16, alignment: .leading)
                }
            }
            .font(.system(.body, design: .monospaced))
        }
        .background(Color(uiColor: .secondarySystemBackground))
    }

    private func codeLabel(_ code: PreviewDocument.Code) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("CÓDIGO").font(.caption.bold()).accessibilityLabel("Bloco de código")
            if let language = code.language {
                Text(verbatim: language)
                    .font(.caption.monospaced())
                    .accessibilityLabel("Linguagem: \(language)")
            }
        }
    }
}

private struct PreviewHorizontalScroll<Content: View>: View {
    @Binding var offset: CGFloat
    @ViewBuilder let content: Content
    @State private var scroll = ScrollPosition()
    @State private var touching = false

    var body: some View {
        ScrollView(.horizontal) { content }
            .scrollPosition($scroll)
            .onScrollPhaseChange { _, phase in
                touching = phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, geometry.contentOffset.x + geometry.contentInsets.leading)
            } action: { _, value in
                if touching, abs(offset - value) > 0.5 { offset = value }
            }
            .onChange(of: offset, initial: true) { _, value in
                if !touching { scroll.scrollTo(x: value) }
            }
    }
}

private extension PreviewDocument.Alert {
    var presentation: (String, String) {
        switch self {
        case .note: ("Nota", "info.circle")
        case .tip: ("Dica", "lightbulb")
        case .important: ("Importante", "exclamationmark.circle")
        case .warning: ("Aviso", "exclamationmark.triangle")
        case .caution: ("Cuidado", "octagon")
        }
    }
}

private extension PreviewDocument.Kind {
    var cellAlignment: Alignment {
        switch self {
        case .cell(.right): .trailing
        case .cell(.center): .center
        default: .leading
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
