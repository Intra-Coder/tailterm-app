import FileListing
import ImageIO
import Preview
import SwiftUI

struct PreviewImageView: View {
    let session: PreviewSession
    let image: PreviewImage
    let documentID: ObjectIdentifier
    let origin: PreviewLinkOrigin
    let focusedLink: AccessibilityFocusState<PreviewLinkOrigin?>.Binding
    let review: () -> Void

    @Environment(\.previewViewport) private var viewport

    @ScaledMetric(relativeTo: .subheadline) private var statusHeight = 84.0
    @State private var bitmap: PreviewBitmap?
    @State private var fileOfBitmap: URL?
    @State private var onScreen = false
    @State private var seen = false
    @State private var showProgress = false

    private var state: ImageState { session.state?.image(image) ?? .idle }

    private var file: URL? {
        if case .ready(let file) = state { return file }
        return nil
    }

    private var active: Bool {
        switch state {
        case .starting, .loading: true
        default: false
        }
    }

    private var label: String {
        switch state {
        case .unavailable:
            image.alt.map { "Imagem indisponível: \($0)" } ?? "Imagem indisponível"
        case .ready where bitmap != nil && fileOfBitmap == file:
            image.alt ?? "Imagem"
        case .loading(let received, let total) where showProgress && received > 0:
            "Carregando imagem… " + (total.map { "\(size(received)) de \(size($0))" } ?? size(received))
        default: "Carregando imagem…"
        }
    }

    var body: some View {
        let nearViewport = viewport.insetBy(dx: 0, dy: -64)
        VStack(alignment: .leading, spacing: 2) {
            Group {
                if let bitmap, let file, fileOfBitmap == file {
                    Image(decorative: bitmap.image, scale: 1)
                        .resizable()
                        .scaledToFit()
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        if case .unavailable = state {
                            Image(systemName: "photo.badge.exclamationmark")
                        } else if case .loading(let received, let total?) = state, showProgress, received > 0 {
                            ProgressView(value: Double(received), total: Double(total))
                        } else {
                            ProgressView(value: 0)
                        }
                        Text(verbatim: label).font(.subheadline).lineLimit(2)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity)
            // Stable geometry across the download and decode.
            .frame(height: max(150, statusHeight))
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel(label)
            .accessibilityIdentifier("preview-image")
            if case .review = image.link {
                Button(action: review) {
                    Text("Revisar link")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("preview-image-review")
                .accessibilityFocused(focusedLink, equals: origin)
            }
        }
        .onGeometryChange(for: Bool.self) { geometry in
            let frame = geometry.frame(in: .named("preview-viewport"))
            return frame.intersects(nearViewport)
        } action: { visible in
            guard visible != onScreen else { return }
            onScreen = visible
            if visible {
                let returned = seen
                seen = true
                request(returning: returned)
            }
        }
        .onChange(of: documentID) { _, _ in
            if onScreen { request() }
        }
        .onChange(of: session.state?.connection) { _, _ in
            if onScreen { request() }
        }
        .task(id: active) {
            showProgress = false
            guard active else { return }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            showProgress = true
        }
        .task(id: onScreen ? file : nil) {
            bitmap = nil
            fileOfBitmap = nil
            guard onScreen, let file else { return }
            let decoded = await PreviewBitmap.load(file)
            guard !Task.isCancelled else { return }
            if let decoded {
                bitmap = decoded
                fileOfBitmap = file
            } else {
                await session.preview.undecodable(image, file: file)
            }
        }
    }

    private func request(returning: Bool = false) {
        Task { await session.preview.request(image, returningToViewport: returning) }
    }

    private func size(_ bytes: UInt64) -> String {
        switch ReadableSize(bytes: bytes) {
        case .bytes(let n): "\(n) B"
        case .kib(let n): "\(n) KiB"
        case .mib(let n): "\(n) MiB"
        }
    }
}

private struct PreviewBitmap: @unchecked Sendable {
    let image: CGImage

    private static let queue = DispatchQueue(label: "preview.images", qos: .utility)

    static func load(_ file: URL) async -> Self? {
        await withCheckedContinuation { result in
            queue.async { result.resume(returning: decode(file)) }
        }
    }

    private static func decode(_ file: URL) -> Self? {
        guard file.isFileURL,
              let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1280,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return Self(image: image)
    }
}

extension EnvironmentValues {
    @Entry var previewViewport = CGRect.zero
}
