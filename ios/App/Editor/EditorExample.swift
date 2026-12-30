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
import UIKit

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
    @State private var inspectedDrafts: String?
    @State private var inspectedClipboard: String?
    @State private var inspectedComposition: Bool?

    private struct Route {
        let file: EditorSession.File
        let visit: EditorVisit
        let source: EditorExampleSource
        let drafts: DraftStore
        let scope: DraftScope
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
                        HStack {
                            Button("Inserir CRLF") { input.insertExampleWithoutProposal("x\r\ny\r\n", at: 1) }
                            Button("Inserir CR CR LF") { input.insertExampleWithoutProposal("x\r\r\n", at: 1) }
                            Button("Colar CR CR LF") { input.pasteExample("x\r\r\n", at: 1) }
                        }
                        .frame(minHeight: 44)
                    }
                    if mode.hasPrefix("marked-"), let input = session.input {
                        compositionControls(input)
                    }
                    if mode == "copy-menu" {
                        Button("Conferir área de transferência") { inspectedClipboard = UIPasteboard.general.string }
                            .frame(minHeight: 44)
                        if let inspectedClipboard {
                            Text(verbatim: inspectedClipboard).accessibilityIdentifier("editor.sample.clipboard")
                        }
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

    private func compositionControls(_ input: EditorInput) -> some View {
        VStack {
            HStack {
                Button("Compor") {
                    input.view.becomeFirstResponder()
                    if mode == "marked-refresh" {
                        input.view.selectedRange = NSRange(location: 0, length: 1)
                        input.view.setMarkedText("P", selectedRange: NSRange(location: 1, length: 0))
                    } else {
                        input.view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0))
                    }
                    input.deliverPendingInput()
                    inspectedComposition = input.view.markedTextRange != nil
                }
                Button("Conferir composição") { inspectedComposition = input.view.markedTextRange != nil }
                Button("Conferir disco") { Task { await inspectDrafts() } }
                if mode == "marked-refresh" { Button("Reler cópia") { session?.retryDraft() } }
            }
            .frame(minHeight: 44)
            if let inspectedComposition {
                Text(inspectedComposition ? "Composição aberta" : "Composição encerrada")
            }
            if let inspectedDrafts {
                Text(verbatim: inspectedDrafts).accessibilityIdentifier("editor.sample.drafts")
            }
        }
    }

    private func inspectDrafts() async {
        guard let session, let route else { return }
        await session.flushForExample()
        do {
            let copies = try await route.drafts.copies(route.scope, path: route.file.path)
            inspectedDrafts = copies.isEmpty ? "Nenhuma cópia guardada" : copies.map(\.edit.text).joined(separator: "\n---\n")
        } catch { inspectedDrafts = "Não foi possível ler as cópias" }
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
            if ["copies", "three", "four", "unreadable", "unchecked", "marked-copy", "copy-menu", "marked-discard"].contains(mode) {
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
            route = Route(file: file, visit: visit, source: source, drafts: drafts, scope: scope)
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
        case "copies", "marked-copy", "copy-menu": 2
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

    init(mode: String) {
        self.mode = mode
        if mode == "paste" { bytes = Data("ab\nFIM".utf8) }
        if mode == "marked-copy" { bytes = Data("Outra versão\n".utf8) }
    }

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
        if mode == "marked-refresh", reads > 1 { bytes = Data("Outra versão\n".utf8) }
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
            case "conflict", "reload", "overwrite", "marked-reload", "marked-overwrite":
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
        if mode == "marked-reload", sends == 2 { bytes = Data("Terceira versão\n".utf8) }
        if ["marked-copy", "marked-reload"].contains(mode),
           request.intent == .save, request.edit.base != Self.version(of: bytes) { throw .conflict }
        if mode == "overwrite", request.intent == .resolveConflict { await waitForRelease() }
        bytes = request.edit.fileBytes
        return Self.version(of: bytes)
    }

    nonisolated static func version(of bytes: Data) -> Version {
        Version(size: UInt64(bytes.count), seconds: 1, sha256: Data(SHA256.hash(data: bytes)))
    }
}
#endif
