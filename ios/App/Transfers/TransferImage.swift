import SwiftUI
import Transfers

struct TransferImage: View {
    let url: URL
    let unavailable: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var reader: TransferImageReader?
    @State private var frame: CGImage?
    @State private var displayedIndex = 0
    @State private var completedLoops = 0

    var body: some View {
        GeometryReader { area in
            let viewport = CGSize(width: (area.size.width * displayScale).rounded(.up),
                                  height: (area.size.height * displayScale).rounded(.up))
            let request = Request(viewport: viewport, animated: !reduceMotion)
            ZStack {
                Color.black
                if let frame {
                    TransferImageCanvas(image: frame)
                        .accessibilityIdentifier("transfer-image")
                }
            }
            .task(id: request) { await display(request) }
        }
    }

    private struct Request: Equatable {
        let viewport: CGSize
        let animated: Bool
    }

    private func display(_ request: Request) async {
        guard request.viewport.width > 0, request.viewport.height > 0 else { return }
        let reader = self.reader ?? TransferImageReader(url)
        self.reader = reader
        do {
            let playback = try await reader.playback()
            var index = request.animated ? displayedIndex : 0
            while !Task.isCancelled {
                let next = try await reader.thumbnail(at: index, viewport: request.viewport)
                try Task.checkCancellation()
                frame = next
                displayedIndex = index
                guard request.animated, playback.delays.count > 1 else { return }
                let last = index == playback.delays.count - 1
                if last, let repeats = playback.repeats, completedLoops >= repeats { return }
                try await Task.sleep(for: .seconds(playback.delays[index]))
                if last, playback.repeats != nil { completedLoops += 1 }
                index = last ? 0 : index + 1
            }
        } catch {
            if !Task.isCancelled { unavailable() }
        }
    }
}

private struct TransferImageCanvas: UIViewRepresentable {
    let image: CGImage

    func makeUIView(context: Context) -> ImageScrollView { ImageScrollView(UIImage(cgImage: image)) }

    func updateUIView(_ view: ImageScrollView, context: Context) { view.show(image) }
}

private final class ImageScrollView: UIScrollView, UIScrollViewDelegate {
    private let picture = UIImageView()
    private let originalSize: CGSize
    private var viewport = CGSize.zero

    init(_ image: UIImage) {
        originalSize = image.size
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

    func show(_ image: CGImage) {
        if picture.image?.cgImage !== image { picture.image = UIImage(cgImage: image) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, viewport != bounds.size else { return }
        let center = viewport == .zero ? CGPoint(x: originalSize.width / 2, y: originalSize.height / 2)
            : picture.convert(CGPoint(x: bounds.minX + viewport.width / 2, y: bounds.minY + viewport.height / 2), from: self)
        let relative = viewport == .zero ? 1 : zoomScale / minimumZoomScale
        viewport = bounds.size
        let fit = min(viewport.width / originalSize.width, viewport.height / originalSize.height)
        let ceiling = fit * CGFloat(TransferImageLimits.maximumZoom)
        maximumZoomScale = max(maximumZoomScale, ceiling)
        minimumZoomScale = fit
        maximumZoomScale = ceiling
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
}
