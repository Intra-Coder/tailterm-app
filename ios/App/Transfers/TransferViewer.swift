import ImageIO
import PDFKit
import SwiftUI
import Transfers

struct TransferViewer: View {
    let model: TransferPresentation
    let opening: Opening
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var titleFocused: Bool
    @State private var media: Media?
    @State private var shareAnchor = PDFShareAnchor()

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.state.sharing == .failed {
                shareFailure
            }
            if let media {
                switch media {
                case let .image(image, animation):
                    TransferImage(image: image, animation: reduceMotion ? nil : animation)
                        .accessibilityIdentifier("transfer-image")
                case .pdf(let document):
                    TransferPDF(document: document)
                        .accessibilityIdentifier("transfer-pdf")
                }
            } else {
                Spacer()
            }
        }
        .background(opening.viewer == .image ? .black : Color("Surface"))
        .foregroundStyle(opening.viewer == .image ? .white : .primary)
        .task {
            titleFocused = true
            guard let data = await Self.read(opening.url), !Task.isCancelled else {
                if !Task.isCancelled { model.send(.unavailable(opening)) }
                return
            }
            switch opening.viewer {
            case .image:
                if let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 {
                    let gif = data.starts(with: "GIF8".utf8)
                    media = .image(image, gif ? data : nil)
                }
            case .pdf:
                if let document = PDFDocument(data: data), document.pageCount > 0 {
                    media = .pdf(document)
                }
            }
            if media == nil { model.send(.unavailable(opening)) }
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
                        .disabled(media == nil || model.state.sharing != .idle)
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

    private enum Media {
        case image(UIImage, Data?)
        case pdf(PDFDocument)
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

private struct TransferImage: UIViewRepresentable {
    let image: UIImage
    let animation: Data?

    func makeUIView(context: Context) -> ImageScrollView { ImageScrollView(image) }

    func updateUIView(_ view: ImageScrollView, context: Context) {
        view.animate(animation)
    }

    static func dismantleUIView(_ uiView: ImageScrollView, coordinator: ()) {
        uiView.animate(nil)
    }
}

private final class ImageScrollView: UIScrollView, UIScrollViewDelegate {
    private let picture = UIImageView()
    private let original: UIImage
    private var viewport = CGSize.zero
    private var animation: Data?
    private var animationID = UUID()

    init(_ image: UIImage) {
        original = image
        super.init(frame: .zero)
        backgroundColor = .black
        contentInsetAdjustmentBehavior = .never
        delegate = self
        picture.image = image
        picture.frame = CGRect(origin: .zero, size: image.size)
        picture.contentMode = .scaleToFill
        addSubview(picture)
        contentSize = image.size
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        tap.numberOfTapsRequired = 2
        addGestureRecognizer(tap)
        isAccessibilityElement = true
        accessibilityLabel = "Imagem"
        accessibilityTraits = [.image, .adjustable]
        accessibilityValue = "100%"
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, viewport != bounds.size else { return }
        let center = viewport == .zero ? CGPoint(x: original.size.width / 2, y: original.size.height / 2)
            : picture.convert(CGPoint(x: bounds.minX + viewport.width / 2, y: bounds.minY + viewport.height / 2), from: self)
        let relative = viewport == .zero ? 1 : zoomScale / minimumZoomScale
        viewport = bounds.size
        let fit = min(viewport.width / original.size.width, viewport.height / original.size.height)
        maximumZoomScale = max(maximumZoomScale, fit * 5)
        minimumZoomScale = fit
        maximumZoomScale = fit * 5
        zoomScale = fit * relative
        centerPicture()
        let x = center.x * zoomScale - viewport.width / 2
        let y = center.y * zoomScale - viewport.height / 2
        contentOffset = CGPoint(x: min(max(x, -contentInset.left), contentSize.width - viewport.width + contentInset.right),
                                y: min(max(y, -contentInset.top), contentSize.height - viewport.height + contentInset.bottom))
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerPicture()
        accessibilityValue = "\(Int((100 * zoomScale / minimumZoomScale).rounded()))%"
    }

    private func centerPicture() {
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    @objc private func doubleTap(_ tap: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale * 1.01 {
            setZoomScale(minimumZoomScale, animated: true)
        } else {
            let center = tap.location(in: picture)
            let scale = minimumZoomScale * 2.5
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            zoom(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                            width: size.width, height: size.height), animated: true)
        }
    }

    override func accessibilityIncrement() { setZoomScale(min(zoomScale * 1.5, maximumZoomScale), animated: false) }
    override func accessibilityDecrement() { setZoomScale(max(zoomScale / 1.5, minimumZoomScale), animated: false) }

    func animate(_ data: Data?) {
        guard animation != data else { return }
        animation = data
        let id = UUID()
        animationID = id
        picture.image = original
        guard let data else { return }
        // Image I/O delivers timed frames to the main queue.
        CGAnimateImageDataWithBlock(data as CFData, nil) { [weak self] _, frame, stop in
            MainActor.assumeIsolated {
                guard let self, self.animationID == id else {
                    stop.pointee = true
                    return
                }
                self.picture.image = UIImage(cgImage: frame)
            }
        }
    }
}
