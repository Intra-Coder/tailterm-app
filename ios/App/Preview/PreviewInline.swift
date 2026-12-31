import Preview
import SwiftUI

struct PreviewInline: View {
    let runs: [PreviewDocument.Run]
    let heading: Int?
    let session: PreviewSession
    let documentID: ObjectIdentifier
    let origin: PreviewLinkOrigin
    let focusedLink: AccessibilityFocusState<PreviewLinkOrigin?>.Binding
    let tap: (PreviewLink, PreviewLinkOrigin) -> Void

    private enum Part {
        case text([PreviewDocument.Run])
        case link(PreviewLink, [PreviewDocument.Run])
        case image(PreviewImage)
    }

    var body: some View {
        let pieces = parts
        PreviewInlineLayout {
            ForEach(pieces.indices, id: \.self) { index in
                let source = PreviewLinkOrigin(row: origin.row, cell: origin.cell, fragment: origin.fragment, part: index)
                switch pieces[index] {
                case .image(let image):
                    PreviewImageView(session: session, image: image, documentID: documentID,
                                     origin: source, focusedLink: focusedLink) { tap(image.link, source) }
                        .layoutValue(key: FullLine.self, value: true)
                case .link(let link, let runs):
                    Button { tap(link, source) } label: {
                        Text(formatted(runs))
                            .underline()
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityRemoveTraits(.isButton)
                    .accessibilityAddTraits(.isLink)
                    .accessibilityFocused(focusedLink, equals: source)
                case .text(let runs):
                    Text(formatted(runs)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .modifier(PreviewHeading(level: heading))
    }

    private var parts: [Part] {
        var result: [Part] = []
        var group: [PreviewDocument.Run] = []
        var link: PreviewLink?

        func flush() {
            if let link { result.append(.link(link, group)) }
            else if !group.isEmpty { result.append(.text(group)) }
            group.removeAll(keepingCapacity: true)
            link = nil
        }

        for run in runs {
            if let image = run.image {
                flush()
                result.append(.image(image))
            } else if case .review = run.link {
                if link?.hasSameTarget(as: run.link) != true { flush(); link = run.link }
                group.append(run)
            } else {
                if link != nil { flush() }
                group.append(run)
            }
        }
        flush()
        return result
    }

    private func formatted(_ runs: [PreviewDocument.Run]) -> AttributedString {
        var result = AttributedString()
        for run in runs {
            var segment = AttributedString(run.text)
            var style: InlinePresentationIntent = []
            if run.style.contains(.emphasis) { style.insert(.emphasized) }
            if run.style.contains(.strong) { style.insert(.stronglyEmphasized) }
            if run.style.contains(.strike) { style.insert(.strikethrough) }
            if run.style.contains(.code) { style.insert(.code) }
            segment.inlinePresentationIntent = style
            result += segment
        }
        return result
    }
}

private enum FullLine: LayoutValueKey {
    static let defaultValue = false
}

/// Keep compact inline links in the line when they fit. Each interactive span
/// has its own touch target, and an image reserves a line of its own.
private struct PreviewInlineLayout: Layout {
    struct Placement {
        let frame: CGRect
        let proposal: ProposedViewSize
    }

    struct Line {
        var width: CGFloat = 0
        var height: CGFloat = 0
        var placements: [Placement] = []
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = layout(subviews, width: proposal.width ?? .infinity)
        let width = lines.lazy.map(\.width).max() ?? 0
        return CGSize(width: width, height: lines.reduce(0) { $0 + $1.height })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = layout(subviews, width: proposal.width ?? .infinity)
        var y = bounds.minY
        var index = subviews.startIndex
        for line in lines {
            for item in line.placements {
                let frame = item.frame
                subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: y + (line.height - frame.height) / 2),
                                      anchor: .topLeading, proposal: item.proposal)
                index = subviews.index(after: index)
            }
            y += line.height
        }
    }

    private func layout(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var lines: [Line] = []
        var line = Line()
        func flush() {
            if !line.placements.isEmpty { lines.append(line); line = Line() }
        }

        for view in subviews {
            let full = view[FullLine.self]
            let idealWidth = full && width.isFinite ? width : view.sizeThatFits(.unspecified).width
            if full || line.width + idealWidth > width { flush() }
            let proposal = ProposedViewSize(width: min(idealWidth, width), height: nil)
            let size = view.sizeThatFits(proposal)
            let frame = CGRect(x: line.width, y: 0, width: size.width, height: size.height)
            line.placements.append(Placement(frame: frame, proposal: proposal))
            line.width += size.width
            line.height = max(line.height, size.height)
            if full { flush() }
        }
        flush()
        return lines
    }
}

private struct PreviewHeading: ViewModifier {
    let level: Int?

    func body(content: Content) -> some View {
        switch level {
        case 1: content.font(.largeTitle.bold()).accessibilityHeading(.h1)
        case 2: content.font(.title.bold()).accessibilityHeading(.h2)
        case 3: content.font(.title2.bold()).accessibilityHeading(.h3)
        case 4: content.font(.title3.bold()).accessibilityHeading(.h4)
        case 5: content.font(.headline).accessibilityHeading(.h5)
        case 6: content.font(.subheadline.bold()).accessibilityHeading(.h6)
        default: content
        }
    }
}
