#if DEBUG
import FileBrowser
import FileListing
import ImageIO
import Preview
import SwiftUI
import UniformTypeIdentifiers

struct PreviewExample: View {
    private let fixture: Fixture
    private let downloads: ExampleDownloads
    @State private var session: PreviewSession
    @State private var position = 0
    @State private var editing = false
    @State private var editCount = 0
    @State private var opened = false
    @State private var step = 0

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let fixture = arguments.compactMap(Fixture.init(rawValue:)).first ?? .format
        let downloads = ExampleDownloads()
        self.fixture = fixture
        self.downloads = downloads
        _position = State(initialValue: fixture == .paragraph ? 2049 : 0)
        _session = State(initialValue: PreviewSession(
            path: RemotePath(bytes: Array("/guia.md".utf8)), machineName: "alfa", downloads: downloads
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            if editing {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Exemplo de edição").font(.title2)
                    Text(verbatim: String(position)).accessibilityIdentifier("preview-example-position")
                    Button("Inserir um título") {
                        position += "\n# Novo título\n\n".utf16.count
                        editCount += 1
                    }.frame(minHeight: 44)
                    Button("Prévia") { editing = false }.frame(minHeight: 44)
                    Spacer()
                }
                .padding(16)
            } else {
                MarkdownPreviewScreen(session: session, text: draft, position: position,
                                      onPosition: { position = $0 }, onEdit: { editing = true },
                                      openAddress: { _ in
                    if ProcessInfo.processInfo.arguments.contains("-sample-preview-open-fails") { return false }
                    opened = true
                    return true
                })
            }
            if fixture == .images, !editing {
                exampleActions
            }
        }
        .environment(\.previewLinkSheetWidth, fixture == .longLink ? 320 : 620)
        .environment(\.dynamicTypeSize, ProcessInfo.processInfo.arguments.contains("-large-sample") ? .accessibility5 : .large)
        .preferredColorScheme(ProcessInfo.processInfo.environment["TAILTERM_THEME"] == "dark" ? .dark : .light)
        .alert("Link aberto no exemplo", isPresented: $opened) { Button("OK", role: .cancel) {} }
    }

    private var draft: String {
        String(repeating: "\n# Novo título\n\n", count: editCount) + fixture.text
    }

    private var exampleActions: some View {
        HStack {
            Button(step == 0 ? "Avançar leitura" : "Concluir leitura") {
                step += 1
                Task { await downloads.advance() }
            }
            .disabled(step >= 2)
            Spacer()
            Button("Simular queda") { Task { await downloads.drop() } }
            Button("Reconectar") {
                step = 0
                Task {
                    await downloads.reconnect()
                    await session.reconnect()
                }
            }
        }
        .font(.subheadline)
        .frame(minHeight: 44)
        .padding(.horizontal, 12)
    }

    private enum Fixture: String {
        case format = "-preview-format"
        case links = "-preview-links"
        case longLink = "-preview-long-link"
        case paragraph = "-preview-long-paragraph"
        case images = "-preview-images"
        case space = "-preview-space"
        case anchor = "-preview-anchor"
        case code = "-preview-code"
        case table = "-preview-table"
        case empty = "-preview-empty"
        case limit = "-preview-limit"

        var text: String {
            switch self {
            case .format:
                """
                # Guia

                - [x] Conferir a lista
                - [ ] Abrir o arquivo
                - Um item

                3. Primeiro
                4. Segundo

                > [!NOTE]
                > Uma nota.

                > [!TIP]
                > Uma dica.

                > [!IMPORTANT]
                > Um lembrete.

                > [!WARNING]
                > Um aviso.

                > [!CAUTION]
                > Um cuidado.

                > Uma citação.
                """
            case .links:
                """
                # Endereços

                [Revisar site](https://banco.com@outro.com/guia)

                [Revisar esquema](app://banco.com/guia)

                [Revisar nome da Máquina](http://meu_servico:8080)

                [Pasta relativa](./pasta.md)
                """
            case .longLink: Self.longLinkText
            case .paragraph:
                String(repeating: "a", count: 2048) + "[Trecho central](https://example.com) "
                    + String(repeating: "b", count: 4200)
            case .images:
                """
                # Imagens

                [![Uma paisagem](lenta.png)](https://example.com)

                ![Imagem de teste](invalida.png)
                """
                + String(repeating: "\n\nUm trecho do guia.", count: 40)
                + "\n\n![Outra paisagem](ausente.png)\n\n![Imagem externa](https://example.com/externa.png)"
            case .space:
                "![Primeira imagem](espaco.png)\n\n![Segunda imagem](outro-espaco.png)"
            case .anchor:
                "# Guia\n\n" + (1...240).map { "## Trecho \($0)\n\nUm trecho do guia." }.joined(separator: "\n\n")
            case .code:
                "# Comandos\n\n```text\n"
                + (1...3000).map { "linha \($0)" }.joined(separator: "\n") + "\n```"
            case .table:
                """
                # Tabela

                | Nome | Estado |
                | --- | --- |
                | Guia | Pronto |
                | Arquivo | Aguardando a leitura |
                """
                + "\n\n"
                + "| Nome | Estado | Pasta | Data | Tamanho | Tipo | Leitura | Descrição | Lugar | Imagem | Código | Título | Assunto | Grupo | Visita | Ordem |\n"
                + "|" + String(repeating: " --- |", count: 16) + "\n"
                + "|" + String(repeating: " Um trecho do guia |", count: 16)
            case .empty: "[guia]: /guia.md"
            case .limit: String(repeating: "a", count: (1 << 20) + 1)
            }
        }
        private static var longLinkText: String {
            let labels = [String(repeating: "a", count: 48)]
                + Array(repeating: String(repeating: "b", count: 47), count: 3) + ["example"]
            let host = labels.joined(separator: ".")
            return "[Revisar site](https://\(host)/guia)"
        }

    }
}

private actor ExampleDownloads: PreviewDownloads {
    private enum Event: Equatable, Sendable { case advance, dropped }

    private var slow: AsyncStream<Event>.Continuation?
    private var connected = true
    private var attempts: [RemotePath: Int] = [:]
    private let copies = ExampleCopies()

    func stat(_ path: RemotePath) async throws(FileError) -> Entry? {
        guard connected else { throw .ended(.dropped) }
        let name = Array(path.bytes.split(separator: 47).last ?? [])
        attempts[path, default: 0] += 1
        if String(decoding: name, as: UTF8.self) == "ausente.png", attempts[path] == 1 { throw .missing }
        return Entry(name: name, kind: .file, size: nil)
    }

    func preview(_ path: RemotePath, limit: UInt64,
                 accept: @escaping @Sendable (UInt64) async -> Bool) async throws(ImageFailure) -> URL {
        let name = String(decoding: path.bytes.split(separator: 47).last ?? [], as: UTF8.self)
        guard connected else { throw .dropped }
        if name.hasSuffix("espaco.png") { throw .noSpace }
        if name == "lenta.png" {
            let events = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .bufferingOldest(2))
            slow = events.continuation
            defer { slow = nil; events.continuation.finish() }
            var iterator = events.stream.makeAsyncIterator()
            guard await iterator.next() == .advance, await accept(1024),
                  await iterator.next() == .advance else { throw .dropped }
        }
        let data: Data
        if name == "invalida.png" {
            data = Data("Guia".utf8)
        } else {
            guard let png = await copies.makePNG() else { throw .failed }
            data = png
        }
        guard await accept(UInt64(data.count)), !Task.isCancelled else { throw .dropped }
        guard let file = await copies.save(data) else { throw .failed }
        return file
    }

    func advance() { slow?.yield(.advance) }
    func drop() { connected = false; slow?.yield(.dropped) }
    func reconnect() { connected = true }
    func clear() async -> Bool { await copies.clear() }


}

/// The fixture uses disposable local copies on a dedicated I/O queue.
private struct ExampleCopies: Sendable {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let queue = DispatchQueue(label: "preview.example.files")

    func makePNG() async -> Data? {
        await withCheckedContinuation { result in
            queue.async {
                let pixels = CGRect(x: 0, y: 0, width: 120, height: 80)
                guard let context = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                    result.resume(returning: nil)
                    return
                }
                context.setFillColor(red: 0.15, green: 0.45, blue: 0.36, alpha: 1)
                context.fill(pixels)
                context.setFillColor(red: 0.78, green: 0.88, blue: 0.65, alpha: 1)
                context.fillEllipse(in: CGRect(x: 44, y: 24, width: 32, height: 32))
                let bytes = NSMutableData()
                guard let image = context.makeImage(),
                      let writer = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
                    result.resume(returning: nil)
                    return
                }
                CGImageDestinationAddImage(writer, image, nil)
                result.resume(returning: CGImageDestinationFinalize(writer) ? bytes as Data : nil)
            }
        }
    }

    func save(_ data: Data) async -> URL? {
        await withCheckedContinuation { result in
            queue.async {
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let file = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
                    try data.write(to: file)
                    result.resume(returning: file)
                } catch {
                    result.resume(returning: nil)
                }
            }
        }
    }

    func clear() async -> Bool {
        await withCheckedContinuation { result in
            queue.async {
                guard FileManager.default.fileExists(atPath: folder.path) else {
                    result.resume(returning: false)
                    return
                }
                do {
                    try FileManager.default.removeItem(at: folder)
                    result.resume(returning: false)
                } catch {
                    result.resume(returning: true)
                }
            }
        }
    }
}
#endif
