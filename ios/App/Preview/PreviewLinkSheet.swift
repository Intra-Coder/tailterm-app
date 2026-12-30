import Preview
import SwiftUI
import UIKit

struct PreviewLinkSheet: View {
    let review: LinkReview
    let confirm: () async -> String?
    let openAddress: (String) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var titleFocused: Bool
    @State private var failure = false
    @State private var opening = false
    @State private var confirmed: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Abrir link em outro app?")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
                .accessibilityIdentifier("preview-review-title")
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: review.site ?? "Não é um site")
                    .font(.headline)
                    .accessibilityIdentifier("preview-review-site")
                if let ascii = review.asciiSite {
                    Text(verbatim: ascii).font(.subheadline.monospaced())
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.layoutDirection, .leftToRight)
            PreviewAddress(text: review.visible)
                .frame(minHeight: 44, idealHeight: 96, maxHeight: 220)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            if failure {
                Text("Não foi possível abrir o link em outro app.")
                    .foregroundStyle(.primary)
            }
            ViewThatFits(in: .horizontal) {
                HStack { cancel; Spacer(minLength: 12); open }
                VStack(alignment: .leading, spacing: 4) { open; cancel }
            }
        }
        .padding(20)
        .frame(maxWidth: 620, maxHeight: .infinity, alignment: .center)
        .interactiveDismissDisabled(opening)
        .task {
            await Task.yield()
            titleFocused = true
        }
    }

    private var cancel: some View {
        Button(role: .cancel) { dismiss() } label: {
            Text("Cancelar").frame(minWidth: 44, minHeight: 44)
        }
        .disabled(opening)
    }

    private var open: some View {
        Button {
            opening = true
            Task {
                defer { opening = false }
                if confirmed == nil { confirmed = await confirm() }
                guard let confirmed else { dismiss(); return }
                if await openAddress(confirmed) {
                    dismiss()
                } else {
                    failure = true
                }
            }
        } label: {
            Text("Abrir").frame(minWidth: 44, minHeight: 44)
        }
        .disabled(opening)
    }
}

/// A selectable address with a character break strategy and no data detectors.
private struct PreviewAddress: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.dataDetectorTypes = []
        view.textContainer.lineBreakMode = .byCharWrapping
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "preview-review-address"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.baseWritingDirection = .leftToRight
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byCharWrapping
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(context.environment.dynamicTypeSize))
        let base = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: base, compatibleWith: traits)
        if view.text != text || view.font != font {
            view.attributedText = NSAttributedString(string: text, attributes: [
                .paragraphStyle: paragraph, .font: font, .foregroundColor: UIColor.label
            ])
        }
    }
}
