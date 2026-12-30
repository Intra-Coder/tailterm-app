import Preview
import SwiftUI
import UIKit

struct PreviewLinkSheet: View {
    let review: LinkReview
    let confirm: () async -> String?
    let openAddress: (String) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.previewLinkSheetWidth) private var width
    @AccessibilityFocusState private var titleFocused: Bool
    @State private var failure = false
    @State private var opening = false
    @State private var confirmed: String?

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    details.padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("preview-review-scroll")
                .onChange(of: failure) { _, failed in
                    if failed { scroll.scrollTo("preview-review-failure", anchor: .bottom) }
                }
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack { cancel; Spacer(minLength: 12); open }
                VStack(alignment: .leading, spacing: 4) { open; cancel }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: width, maxHeight: .infinity)
        .interactiveDismissDisabled(opening)
        .task {
            await Task.yield()
            titleFocused = true
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Abrir link em outro app?")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
                .accessibilityIdentifier("preview-review-title")
            VStack(alignment: .leading, spacing: 4) {
                NameLabel(review.site ?? "Não é um site", style: .headline, face: .bold)
                    .accessibilityIdentifier("preview-review-site")
                if let ascii = review.asciiSite {
                    NameLabel(ascii, style: .subheadline, face: .monospaced)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, .leftToRight)
            PreviewAddress(text: review.visible)
                .frame(height: 128)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            if failure {
                Text("Não foi possível abrir o link em outro app.")
                    .id("preview-review-failure")
            }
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


extension EnvironmentValues {
    @Entry var previewLinkSheetWidth: CGFloat = 620
}
