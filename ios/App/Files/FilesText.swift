import FileListing
import SwiftUI
import UIKit

/// All the text when it fits. Otherwise it scrolls, and its last lines fade while there is more below.
struct OverflowText<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            FadingScroll(content: content)
        }
    }
}

private struct FadingScroll<Content: View>: View {
    let content: Content
    /// It only exists when the text does not fit, and it opens at the top.
    @State private var more = true

    var body: some View {
        ScrollView { content }
            .scrollIndicatorsFlash(onAppear: true)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY < geometry.contentSize.height - 1
            } action: { _, below in more = below }
            .accessibilityIdentifier(more ? "text-continues" : "text-end")
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(more ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 32)
                }
            }
    }
}

/// A name or a path, in lines that FileLabel breaks. Its font and its lines come from here alone, so
/// nothing adds a hyphen that is not in the name.
struct NameLabel: UIViewRepresentable {
    enum Face { case regular, bold, monospaced }
    let text: String
    let style: UIFont.TextStyle
    let face: Face
    let lines: Int
    let color: Color

    init(_ text: String, style: UIFont.TextStyle = .body, face: Face = .regular, lines: Int = 0, color: Color = .primary) {
        self.text = text
        self.style = style
        self.face = face
        self.lines = lines
        self.color = color
    }

    func makeUIView(context: Context) -> NameLines { NameLines() }

    func updateUIView(_ label: NameLines, context: Context) {
        label.show(text, font: font(context.environment), limit: lines, color: UIColor(color))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView label: NameLines, context: Context) -> CGSize? {
        label.sizeThatFits(CGSize(width: proposal.width ?? .infinity, height: .infinity))
    }

    private func font(_ environment: EnvironmentValues) -> UIFont {
        let traits = UITraitCollection { traits in
            traits.preferredContentSizeCategory = UIContentSizeCategory(environment.dynamicTypeSize)
            traits.legibilityWeight = UILegibilityWeight(environment.legibilityWeight)
        }
        let plain = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style, compatibleWith: traits)
        let chosen = switch face {
        case .regular: plain
        case .bold: plain.withSymbolicTraits(.traitBold) ?? plain
        case .monospaced: plain.withDesign(.monospaced) ?? plain
        }
        return UIFont(descriptor: chosen, size: 0)
    }
}

final class NameLines: UILabel {
    private var full = ""
    private var limit = 0

    func show(_ text: String, font: UIFont, limit: Int, color: UIColor) {
        full = text
        self.limit = limit
        self.font = font
        textColor = color
        numberOfLines = 0
        lineBreakMode = .byClipping
        isUserInteractionEnabled = false
        accessibilityLabel = text
        breakLines()
        setNeedsLayout()
    }

    private func broken(at width: CGFloat) -> String {
        let measured: UIFont = font
        return FileLabel.wrap(full, to: Int(min(width, 100_000)), lines: limit) {
            Int(($0 as NSString).size(withAttributes: [.font: measured]).width.rounded(.up))
        }.joined(separator: "\n")
    }

    private func breakLines() {
        let shown = bounds.width >= 1 ? broken(at: bounds.width) : full
        if text != shown { text = shown }
    }

    override func layoutSubviews() {
        breakLines()
        super.layoutSubviews()
    }

    /// Measures the broken lines with no width to fit, so the spacing is UILabel's own.
    private static let ruler = UILabel()

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        // SwiftUI asks for the least width with zero. Nobody lays out a name one letter per line.
        guard size.width >= 1 else { return CGSize(width: 0, height: font.lineHeight.rounded(.up)) }
        let ruler = Self.ruler
        ruler.numberOfLines = 0
        ruler.lineBreakMode = .byClipping
        ruler.font = font
        ruler.text = broken(at: size.width)
        let fit = ruler.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        return CGSize(width: min(fit.width.rounded(.up), size.width), height: fit.height.rounded(.up))
    }
}
