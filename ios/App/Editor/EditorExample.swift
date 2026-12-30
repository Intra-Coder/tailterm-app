import SwiftUI

extension View {
    @ViewBuilder
    func editorExampleRoute() -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-sample-editor") {
            EditorExample()
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if DEBUG
import CryptoKit
import Drafts
import Editor
import Foundation
import Machines
import Synchronization

struct EditorExample: View {
    private let mode = ProcessInfo.processInfo.environment["TAILTERM_EDITOR"] ?? "normal"
    private let environment = ProcessInfo.processInfo.environment
    @State private var session: EditorSession?
    @State private var source: EditorExampleSource?
    @State private var route: Route?
    @State private var closed = false
    @State private var failed = false
    @State private var panel = false
    @State private var remainder: String?

    private struct Route {
        let file: EditorSession.File
        let visit: EditorVisit
        let source: EditorExampleSource
    }

    var body: some View {
        Group {
            if let session, !closed {
                VStack(spacing: 0) {
                    if let source, ["slow", "retry", "saving", "closing-notice", "overwrite", "reservation", "reload"].contains(mode) {
                        Button("Liberar resposta") { Task { await source.release() } }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("editor.sample.release")
                    }
                    if mode == "closing-notice", session.state?.closingAfterSave == true {
                        Text("Fechamento solicitado").accessibilityIdentifier("editor.sample.closing")
                    }
                    if mode == "paste", let input = session.input {
                        Button("Colar texto de exemplo") { input.pasteExampleWithoutProposal() }
                            .frame(minHeight: 44)
                    }
                    if mode == "restart", session.state?.durable == true {
                        Text("Cópia guardada").accessibilityIdentifier("editor.sample.durable")
                    }
                    if mode == "layout" {
                        Button(panel ? "Mostrar pilha" : "Mostrar painel") { panel.toggle() }
                            .frame(minHeight: 44)
                    }
                    if panel {
                        HStack(spacing: 0) {
                            Color.clear.frame(width: 32).accessibilityHidden(true)
                            EditorScreen(session: session)
                        }
                    } else {
                        EditorScreen(session: session)
                    }
                }
            } else if closed {
                VStack(spacing: 12) {
                    Text("Editor fechado").accessibilityIdentifier("editor.sample.closed")
                    if let remainder { Text(verbatim: remainder) }
                    Button("Abrir novamente") { open() }
                        .frame(minHeight: 44)
                }
            } else if failed {
                Text("Não foi possível preparar os rascunhos do exemplo.")
            } else {
                ProgressView()
            }
        }
        .task {
            guard session == nil, !failed else { return }
            await prepare()
        }
        .frame(maxWidth: dimension("TAILTERM_EDITOR_WIDTH"), maxHeight: dimension("TAILTERM_EDITOR_HEIGHT"))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.dynamicTypeSize, ProcessInfo.processInfo.arguments.contains("-large-sample") ? .accessibility5 : .large)
        .preferredColorScheme(environment["TAILTERM_THEME"] == "dark" ? .dark : .light)
    }

    private func dimension(_ key: String) -> CGFloat? {
        guard let value = environment[key].flatMap(Int.init), (100...1366).contains(value) else { return nil }
        return CGFloat(value)
    }

    private func prepare() async {
        let id = (environment["TAILTERM_EDITOR_RUN"].flatMap(UUID.init(uuidString:)) ?? UUID()).uuidString
        let root = URL.applicationSupportDirectory.appendingPathComponent("EditorExample").appendingPathComponent(id)
        let device = DeviceStorage(root: root, service: "tech.intrador.tailterm.example.editor." + id, unlocked: { true })
        guard let machine = MachineID("acorn.example.ts.net") else { return }
        let name = environment["TAILTERM_EDITOR_LONG_NAME"] == "1"
            ? String(repeating: "abcdefgh", count: 7) + ".txt" : "nota.txt"
        let path = Data("/exemplo/\(name)".utf8)
        let scene = UUID()
        do {
            try await device.apart { try device.prepare() }
            let attempt = try await device.owner().begin(for: machine, scene: scene)
            let scope = DraftScope(attempt)
            let drafts: DraftStore
            if ["copies", "three", "four", "unreadable", "unchecked"].contains(mode) {
                drafts = try await examples(device: device, scope: scope, path: path)
            } else {
                drafts = try await EditorDrafts.open(on: device)
            }
            let source = EditorExampleSource(mode: mode)
            self.source = source
            let visit = EditorVisit(scope: scope, drafts: drafts, reader: source, saver: source,
                                    clock: mode == "restart" ? EditorExampleClock() : nil)
            let file = EditorSession.File(name: name, machine: "acorn.example.ts.net", path: path,
                                          destination: path, size: mode == "large" ? 1_048_577 : nil, scene: scene)
            route = Route(file: file, visit: visit, source: source)
            open()
        } catch {
            failed = true
        }
    }

    private func open() {
        guard let route else { return }
        closed = false
        remainder = nil
        let closedBinding = $closed
        let remainderBinding = $remainder
        session = EditorSession(file: route.file, visit: route.visit, actions: .init(
            closed: { notice in
                remainderBinding.wrappedValue = notice
                closedBinding.wrappedValue = true
            },
            reservation: { route.source.reservation.withLock { $0 } }
        ))
    }

    private func examples(device: DeviceStorage, scope: DraftScope, path: Data) async throws -> DraftStore {
        let folder = device.root.appendingPathComponent("editor-samples")
        try await device.apart {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try DurableFile.protect(folder, directory: true)
        }
        let keys = EditorExampleKeys()
        let store = try DraftStore.open(directory: folder, installation: UUID()) {
            keys.values.withLock { $0 }
        }
        let count = switch mode {
        case "four": 4
        case "three": 3
        case "copies": 2
        default: 1
        }
        let pairs: [(index: Data, content: Data)] = (1...count).map { (index: Int) -> (index: Data, content: Data) in
            return (
                index: Data(repeating: UInt8(index * 2), count: 32),
                content: Data(repeating: UInt8(index * 2 + 1), count: 32)
            )
        }
        let original = EditorExampleSource.version(of: Data("Primeira linha\nSegunda linha\n".utf8))
        for index in pairs.indices {
            keys.values.withLock { $0 = Array(repeating: (nil, nil), count: index) + [pairs[index]] }
            let opening = try await store.load(scope, path: path)
            let edit = Edit(text: "Trecho \(index + 1)\nSegunda linha", crlf: false, finalNewline: true, base: original, revision: 1)
            try await store.store(edit, generation: opening.generation)
        }
        let unreadable = mode == "unreadable"
        keys.values.withLock { $0 = unreadable ? [(pairs[0].index, nil)] : pairs.map { ($0.index, $0.content) } }
        if mode == "unchecked" {
            let marker = folder.appendingPathComponent("blocked")
            try await device.apart { try Data().write(to: marker) }
        }
        return store
    }
}

private final class EditorExampleKeys: Sendable {
    let values = Mutex<[(index: Data?, content: Data?)]>([])
}

private struct EditorExampleClock: EditorClock {
    // The restart example can only reach the disk through scene inactivity.
    func schedule(after delay: Duration, _ action: @escaping @Sendable () async -> Void) {}
}

private actor EditorExampleSource: TextReader, EditorSaver {
    let mode: String
    private var bytes = Data("Primeira linha\nSegunda linha\n".utf8)
    private var reads = 0
    private var sends = 0
    private var released = false
    private var waiters: [UUID: AsyncStream<Void>.Continuation] = [:]
    nonisolated let reservation = Mutex<EditorSession.Reservation?>(nil)

    init(mode: String) { self.mode = mode }

    func release() {
        released = true
        for waiter in waiters.values { waiter.finish() }
        waiters.removeAll()
    }

    private func waitForRelease() async {
        guard !released else { return }
        let id = UUID()
        let gate = AsyncStream<Void>.makeStream()
        waiters[id] = gate.continuation
        defer { waiters[id] = nil }
        for await _ in gate.stream {}
    }

    func read(_ path: Data, into buffer: inout TextBuffer) async throws(ReadFailure) -> Version {
        reads += 1
        if mode == "retry", reads == 1 { throw .dropped }
        if mode == "utf8" { bytes = Data([255]) }
        if mode == "missing" { throw .missing }
        if mode == "permission" { throw .permission }
        if mode == "checking", reads > 1 { throw .dropped }
        if mode == "slow" || mode == "retry" || (mode == "reload" && reads > 1) {
            await waitForRelease()
            if Task.isCancelled { throw .dropped }
        }
        try buffer.begin(size: UInt64(bytes.count))
        try buffer.append(bytes)
        return Self.version(of: bytes)
    }

    func save(_ request: SaveRequest) async throws(SaveFailure) -> Version {
        sends += 1
        if sends == 1 {
            switch mode {
            case "conflict", "reload", "overwrite":
                bytes = Data("Outra versão\n".utf8)
                throw .conflict
            case "unknown", "checking": throw .unknown
            case "drop": throw .dropped
            case "identity": throw .identityMismatch
            case "failed": throw .failed
            case "reservation":
                reservation.withLock { $0 = .waiting }
                await waitForRelease()
                reservation.withLock { $0 = .held(folder: "/exemplo", lock: "/exemplo/.tailterm-lock") }
                throw .lockUnavailable
            case "saving", "closing-notice":
                await waitForRelease()
            default: break
            }
        }
        if mode == "overwrite", request.intent == .resolveConflict { await waitForRelease() }
        bytes = request.edit.fileBytes
        return Self.version(of: bytes)
    }

    nonisolated static func version(of bytes: Data) -> Version {
        Version(size: UInt64(bytes.count), seconds: 1, sha256: Data(SHA256.hash(data: bytes)))
    }
}
#endif
