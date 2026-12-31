#if DEBUG
import FileBrowser
import FileListing
import ImageIO
import Observation
import SwiftUI
import Transfers
import UniformTypeIdentifiers

struct TransferSample: View {
    @State private var model: TransferPresentation?
    @State private var network = SampleTransferNetwork()
    @State private var privacy = ""
    @State private var checkedFile: URL?
    @AccessibilityFocusState private var focused: SampleTransferFile?
    @State private var lastFile: SampleTransferFile?
    private let storage = TransferStorage.shared
    private let shareProbe = TransferSampleShareProbe.enabled
    private let environment = ProcessInfo.processInfo.environment

    var body: some View {
        VStack(spacing: 0) {
            TransferCleanupBanner(storage: storage)
            if let model {
                GeometryReader { area in
                    let layoutWidth = width(in: area.size.width)
                    HStack(spacing: 0) {
                        if UIDevice.current.userInterfaceIdiom == .pad {
                            VStack(alignment: .leading) {
                                Text("Sessão").font(.headline)
                                Text("cedar").font(.body.monospaced())
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .frame(width: min(220, layoutWidth * 0.30), alignment: .leading)
                            .frame(maxHeight: .infinity)
                            .foregroundStyle(.white)
                            .background(.black)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("transfer-sample-terminal")
                            Divider()
                        }
                        TransferPanel(model: model, machine: "cedar",
                                      actions: TransferActions(openApproval: resume, openVPN: resume),
                                      returnedToFolder: { focused = lastFile }) {
                            folder(model)
                        }
                    }
                    .frame(width: layoutWidth)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack(spacing: 8) {
                    transferButton("Continuar", id: "transfer-sample-resume", perform: resume)
                        .accessibilityValue(privacy)
                    transferButton("Simular queda", id: "transfer-sample-drop") {
                        Task {
                            await network.signal(.drop)
                            await model.visit.send(.ended(.dropped))
                        }
                    }
                    .accessibilityValue(shareProbe?.result ?? "")
                }
                .task(id: model.state.opened?.url) { await checkPrivacy(model.state.opened?.url) }
            } else {
                ProgressView()
            }
        }
        .background(Color("Surface"))
        .preferredColorScheme(environment["TAILTERM_THEME"] == "dark" ? .dark : .light)
        .dynamicTypeSize(ProcessInfo.processInfo.arguments.contains("-large-sample") ? .accessibility5 : .large)
        .task {
            guard model == nil else { return }
            let cache = await storage.cache
            let files = SampleTransferPayloads()
            let network = network
            let wait: VisitWait = environment["TAILTERM_TRANSFER_WAIT"] == "vpn" ? .vpn : .approval
            let visit = Transfers(cache: cache, reconnect: { update in
                let signal = await network.register()
                await update(wait)
                var events = signal.events.makeAsyncIterator()
                let result = await events.next()
                await network.remove(signal.id)
                return result == .resume ? .success(()) : .failure(.dropped)
            }, source: { path in
                SampleTransferSource(file: SampleTransferFile(path), payloads: files, network: network)
            })
            model = TransferPresentation(visit: visit)
        }
    }

    private func width(in available: CGFloat) -> CGFloat {
        guard let value = environment["TAILTERM_WIDTH"], let width = Double(value) else { return available }
        return max(320, min(available, width))
    }

    private func folder(_ model: TransferPresentation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Arquivos").font(.headline).padding(.horizontal, 12)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(SampleTransferFile.allCases, id: \.self) { file in
                        Button {
                            lastFile = file
                            Task {
                                let browser = FileBrowser(machine: "cedar") { _, _ in .success(SampleTransferFolder()) }
                                await browser.send(.start)
                                let entry = SampleTransferFolder.entry(file)
                                let root = RemotePath(bytes: [47])
                                if let intent = await browser.send(.open(entry, in: root)) { model.open(intent) }
                                await browser.send(.close)
                            }
                        } label: {
                            transferFileName(file.rawValue)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal, 12)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(file.rawValue)
                        .accessibilityIdentifier(file.id)
                        .accessibilityFocused($focused, equals: file)
                        Divider()
                    }
                }
            }
        }
        .padding(.top, 12)
    }

    private func resume() { Task { await network.signal(.resume) } }

    private func checkPrivacy(_ url: URL?) async {
        guard environment["TAILTERM_TRANSFER_PRIVACY"] == "1" else { return }
        guard let file = url ?? checkedFile else { return }
        if url != nil { checkedFile = url }
        let retained = url != nil
        let result = await withCheckedContinuation { reply in
            DispatchQueue(label: "tailterm.transfer.sample.attributes").async {
                let manager = FileManager.default
                if retained {
                    let verified = [file, file.deletingLastPathComponent()].allSatisfy { item in
                        guard let attributes = try? manager.attributesOfItem(atPath: item.path),
                              let backup = try? item.resourceValues(forKeys: [.isExcludedFromBackupKey]),
                              backup.isExcludedFromBackup == true else { return false }
                        #if targetEnvironment(simulator)
                        return DeviceTransferPrivacy.requestedProtection(for: attributes)
                        #else
                        return attributes[.protectionKey] as? FileProtectionType == .complete
                        #endif
                    }
                    #if targetEnvironment(simulator)
                    reply.resume(returning: verified ? "Proteção solicitada" : "Proteção ausente")
                    #else
                    reply.resume(returning: verified ? "Protegido" : "Proteção ausente")
                    #endif
                } else {
                    reply.resume(returning: manager.fileExists(atPath: file.path) ? "Cópia presente" : "Cópia apagada")
                }
            }
        }
        if !Task.isCancelled { privacy = result }
    }
}

private enum SampleTransferFile: String, CaseIterable, Sendable {
    case image = "foto-panorama-da-montanha-e-do-lago-ao-amanhecer.png"
    case pdf = "relatorio.pdf"
    case gif = "animacao.gif"
    case broken = "danificado.pdf"
    case refused = "restrito.png"
    case overrun = "tamanho-antigo.png"
    case other = "arquivo.zip"
    case oversized = "dimensoes.png"

    init(_ path: RemotePath) {
        let name = String(decoding: path.bytes.split(separator: 47).last ?? [], as: UTF8.self)
        self = Self(rawValue: name) ?? .other
    }

    var id: String {
        switch self {
        case .image: "transfer-sample-image"
        case .pdf: "transfer-sample-pdf"
        case .gif: "transfer-sample-gif"
        case .broken: "transfer-sample-broken"
        case .refused: "transfer-sample-refused"
        case .overrun: "transfer-sample-overrun"
        case .other: "transfer-sample-other"
        case .oversized: "transfer-sample-oversized"
        }
    }

    var size: UInt64? {
        switch self {
        case .image: 128
        case .overrun: 1
        case .other: 2048
        default: nil
        }
    }
}

private struct SampleTransferPayloads: Sendable {
    let image: Data
    let gif: Data
    let pdf: Data

    @MainActor init() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 240))
        let landscape: (UIColor) -> UIImage = { sky in
            renderer.image { context in
                sky.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 156, width: 320, height: 84))
                UIColor.systemYellow.setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 222, y: 34, width: 45, height: 45))
                UIColor.systemIndigo.setFill()
                let mountain = UIBezierPath()
                mountain.move(to: CGPoint(x: 12, y: 156))
                mountain.addLine(to: CGPoint(x: 122, y: 38))
                mountain.addLine(to: CGPoint(x: 210, y: 156))
                mountain.close()
                mountain.fill()
            }
        }
        let day = landscape(.systemCyan)
        image = day.pngData() ?? Data()
        let frames = [day, landscape(.systemOrange)].compactMap(\.cgImage)
        let animation = NSMutableData()
        if let writer = CGImageDestinationCreateWithData(animation as CFMutableData, UTType.gif.identifier as CFString, frames.count, nil) {
            CGImageDestinationSetProperties(writer, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            for frame in frames {
                CGImageDestinationAddImage(writer, frame,
                                           [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.45]] as CFDictionary)
            }
            _ = CGImageDestinationFinalize(writer)
        }
        gif = animation as Data
        pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 580)).pdfData { context in
            context.beginPage()
            let title = NSAttributedString(string: "Relatório", attributes: [.font: UIFont.systemFont(ofSize: 28)])
            title.draw(at: CGPoint(x: 36, y: 36))
        }
    }

    subscript(_ file: SampleTransferFile) -> Data {
        switch file {
        case .image, .overrun: image
        case .pdf: pdf
        case .gif: gif
        case .oversized:
            // Complete IHDR for a 20,000 by 20,000 RGBA PNG.
            Data([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
                  0, 0, 78, 32, 0, 0, 78, 32, 8, 6, 0, 0, 0, 227, 112, 70, 57])
        default: Data([1, 2, 3])
        }
    }
}

private final class SampleTransferFolder: RemoteFiles {
    private let endSignal = AsyncStream<Void>.makeStream()

    func realpath(_ path: RemotePath) async throws(FileError) -> RemotePath { RemotePath(bytes: [47]) }
    func list(_ path: RemotePath) async throws(FileError) -> [Entry] { SampleTransferFile.allCases.map(Self.entry) }
    func readLink(_ path: RemotePath) async throws(FileError) -> RemotePath { throw .failed }
    func stat(_ path: RemotePath, follow: Bool) async throws(FileError) -> Entry { Self.entry(SampleTransferFile(path)) }
    func end() async -> VisitEnd {
        var iterator = endSignal.stream.makeAsyncIterator()
        _ = await iterator.next()
        return .cancelled
    }
    func close() async { endSignal.continuation.finish() }

    static func entry(_ file: SampleTransferFile) -> Entry {
        Entry(name: Array(file.rawValue.utf8), kind: .file, size: file.size)
    }
}

private actor SampleTransferNetwork {
    enum Event: Sendable { case resume, drop }
    private var waiting: [UUID: AsyncStream<Event>.Continuation] = [:]

    func register() -> (id: UUID, events: AsyncStream<Event>) {
        let id = UUID()
        let (events, signal) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(1))
        waiting[id] = signal
        return (id, events)
    }

    func signal(_ event: Event) {
        for signal in waiting.values { signal.yield(event); signal.finish() }
        waiting.removeAll()
    }

    func remove(_ id: UUID) { waiting.removeValue(forKey: id)?.finish() }
}

private actor SampleTransferSource: TransferSource {
    let file: SampleTransferFile
    let payload: Data
    let network: SampleTransferNetwork
    private var signal: (id: UUID, events: AsyncStream<SampleTransferNetwork.Event>)?
    private var stage = 0
    private var closed = false

    init(file: SampleTransferFile, payloads: SampleTransferPayloads, network: SampleTransferNetwork) {
        self.file = file
        payload = payloads[file]
        self.network = network
    }

    func read() async throws(FileError) -> TransferBlock {
        guard !closed else { throw .ended(.cancelled) }
        guard file != .refused else { throw .permission }
        let split = min(128, payload.count)
        switch stage {
        case 0:
            let signal = await network.register()
            if closed {
                await network.remove(signal.id)
                throw .ended(.cancelled)
            }
            self.signal = signal
            stage = 1
            return .bytes(payload.prefix(split))
        case 1:
            guard var events = signal?.events.makeAsyncIterator() else { throw .failed }
            switch await events.next() {
            case .resume: break
            case .drop: throw .ended(.dropped)
            case nil: throw .ended(.cancelled)
            }
            stage = 2
            if payload.count > split { return .bytes(payload.dropFirst(split)) }
            return .end
        default:
            return .end
        }
    }

    func close() async {
        closed = true
        if let signal { await network.remove(signal.id) }
    }
}
/// Reports the lifetime of the exact delivery, independently of the PDF viewer.
@MainActor @Observable
final class TransferSampleShareProbe {
    static let enabled: TransferSampleShareProbe? =
        ProcessInfo.processInfo.environment["TAILTERM_TRANSFER_PRIVACY"] == "1" ? TransferSampleShareProbe() : nil

    private(set) var result = ""

    func begin() { result = "" }

    func finish(_ url: URL, remove: () async -> Void) async {
        let existed = await exists(url)
        await remove()
        let remains = await exists(url)
        result = existed && !remains ? "Entrega apagada" : "Limpeza da entrega falhou"
    }

    private func exists(_ url: URL) async -> Bool {
        await withCheckedContinuation { reply in
            DispatchQueue(label: "tailterm.transfer.sample.delivery").async {
                reply.resume(returning: FileManager.default.fileExists(atPath: url.path))
            }
        }
    }
}
#endif
