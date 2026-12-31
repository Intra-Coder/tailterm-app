import PDFKit
import SwiftUI
import Transfers

struct TransferViewer: View {
    let model: TransferPresentation
    let opening: Opening
    @AccessibilityFocusState private var titleFocused: Bool
    @State private var document: PDFDocument?
    @State private var shareAnchor = PDFShareAnchor()

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.state.sharing == .failed {
                shareFailure
            }
            if opening.viewer == .image {
                TransferImage(url: opening.url) { model.send(.unavailable(opening)) }
            } else if let document {
                TransferPDF(document: document)
                    .accessibilityIdentifier("transfer-pdf")
            } else {
                Spacer()
            }
        }
        .background(opening.viewer == .image ? .black : Color("Surface"))
        .foregroundStyle(opening.viewer == .image ? .white : .primary)
        .task {
            titleFocused = true
            guard opening.viewer == .pdf else { return }
            guard let data = await Self.read(opening.url), !Task.isCancelled,
                  let pdf = PDFDocument(data: data), pdf.pageCount > 0 else {
                if !Task.isCancelled { model.send(.unavailable(opening)) }
                return
            }
            document = pdf
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            transferFileName(model.state.name, heading: true, color: opening.viewer == .image ? .white : .primary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            HStack(spacing: 12) {
                viewerButton("Voltar", symbol: "chevron.left", id: "transfer-viewer-back") { _ = model.back() }
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                if opening.viewer == .pdf {
                    viewerButton("Compartilhar", symbol: "square.and.arrow.up", id: "transfer-share", perform: share)
                        .accessibilityHint("O aplicativo de destino pode manter uma cópia.")
                        .disabled(document == nil || model.state.sharing != .idle)
                        .background(shareAnchor.view)
                }
            }
            if opening.viewer == .pdf {
                Text("O aplicativo de destino pode manter uma cópia.").font(.caption)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var shareFailure: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("Não foi possível preparar o PDF para compartilhar.")
                    .accessibilityIdentifier("transfer-share-error")
                transferButton("Tentar de novo", id: "transfer-share-retry", prominent: true, perform: share)
                transferButton("Fechar", id: "transfer-share-close") { _ = model.back() }
            }
            .padding(12)
        }
        .frame(maxHeight: 220)
        .background(.regularMaterial)
        .onAppear {
            AccessibilityNotification.Announcement("Não foi possível preparar o PDF para compartilhar.").post()
        }
    }

    private func viewerButton(_ title: String, symbol: String, id: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: symbol).fixedSize()
                Image(systemName: symbol)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    private func share() {
        let visit = model.visit
        Task {
            guard let delivery = try? await visit.sharePDF(opening) else { return }
            shareAnchor.present(delivery, from: visit)
        }
    }

    private static func read(_ url: URL) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue(label: "tailterm.transfer.viewer").async {
                continuation.resume(returning: try? Data(contentsOf: url, options: .mappedIfSafe))
            }
        }
    }
}

private struct TransferPDF: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.accessibilityLabel = "Visualizador de PDF"
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {}
}
