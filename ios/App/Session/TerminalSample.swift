#if DEBUG && targetEnvironment(simulator)
import Access
import Machines
import Shell
import SwiftUI
import TerminalInput

/// A PTY program that asks the next question only after receiving the previous answer.
private actor InquiringTerminal: LoginTerminal {
    private static let inquiries = [
        ("\u{1b}[c", "\u{1b}[?1;2c"),
        ("\u{1b}[>c", "\u{1b}[>0;100;0c"),
        ("\u{1b}[5n", "\u{1b}[0n"),
        ("\u{1b}[?5n", "\u{1b}[?0n"),
        ("\u{1b}[2;3H\u{1b}[6n", "\u{1b}[2;3R"),
        ("\u{1b}[?6n", "\u{1b}[?2;3R"),
        ("\u{1b}[?2004h\u{1b}[?2004$p", "\u{1b}[?2004;1$y"),
        ("\u{1b}[?2004l\u{1b}[?2004$p", "\u{1b}[?2004;2$y"),
        ("\u{1b}[?009999$p", "\u{1b}[?9999;0$y"),
    ]
    private let events = AsyncStream<PTYEvent>.makeStream()
    private var index: Int?
    private var delayed = false
    private var waitingForReply = false
    private var over = false
    nonisolated var cause: AccessError? { nil }

    func prepare(history: Bool) {
        if history {
            for row in 1...150 { output("linha \(row)\r\n") }
        }
        output("café 東 chá\r\n")
    }

    func ask() {
        guard !over, index == nil else { return }
        index = 0
        question()
    }

    func delay() { delayed = true }
    func resume() {
        guard delayed else { return }
        delayed = false
        question()
    }

    private func question() {
        guard let index, !delayed, !waitingForReply else { return }
        waitingForReply = true
        output(Self.inquiries[index].0)
    }

    private func output(_ text: String) {
        events.continuation.yield(.stdout(Array(text.utf8)))
    }

    func read() async -> PTYEvent? {
        var reader = events.stream.makeAsyncIterator()
        return await reader.next()
    }

    func send(_ bytes: [UInt8]) throws {
        if over { throw CancellationError() }
        guard let index, waitingForReply else { return }
        waitingForReply = false
        guard bytes.elementsEqual(Self.inquiries[index].1.utf8) else {
            self.index = nil
            output("\r\nResposta inesperada\r\n")
            return
        }
        if index + 1 == Self.inquiries.count {
            self.index = nil
            output("\r\nRespostas recebidas\r\n")
        } else {
            self.index = index + 1
            question()
        }
    }

    func resize(_ grid: Shell.Grid) {}
    func probe() -> Bool { !over }
    func close() { end(.closedByOwner) }

    func end(_ reason: EndReason) {
        guard !over else { return }
        over = true
        events.continuation.yield(.ended(reason))
        events.continuation.finish()
    }
}

struct TerminalSample: View {
    @State private var origin = InquiringTerminal()
    @State private var live: LiveSession?
    @State private var place = SceneID()
    @ScaledMetric(relativeTo: .body) private var letter = 12.0

    private var theme: ColorScheme? {
        switch ProcessInfo.processInfo.environment["TAILTERM_THEME"] {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let live {
                header(live)
                TerminalSurface(live: live, window: place, letter: letter, covered: 0)
                    .overlay(alignment: .bottomTrailing) {
                        if live.input.button(space: 55) != .hidden {
                            Button { live.input.toEnd() } label: {
                                Label("Ir para o fim", systemImage: "arrow.down.to.line")
                                    .padding(12)
                                    .frame(minHeight: 44)
                                    .background(.regularMaterial, in: Capsule())
                            }
                            .accessibilityValue(live.status.newOutput ? "Saída nova" : "")
                            .padding(8)
                        }
                    }
            }
        }
        .frame(maxWidth: ProcessInfo.processInfo.arguments.contains("-terminal-narrow") ? 320 : .infinity)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .preferredColorScheme(theme)
        .task {
            guard live == nil else { return }
            let fixture = """
            {"rows":[{"dns":"cedar.example.ts.net","addresses":[],"system":"linux","online":true,"user":"alex"}],"nameless":0}
            """
            guard let machine = try? MachineArchive.decode(Data(fixture.utf8)).machines.first else { return }
            let session = LiveSession(machine, origin)
            live = session
            session.take(place)
            let history = ProcessInfo.processInfo.arguments.contains("-terminal-history")
            await origin.prepare(history: history)
        }
        .onDisappear { live?.disconnect() }
    }

    private func header(_ live: LiveSession) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { name(live); Spacer(minLength: 4); actions(live) }
            VStack(alignment: .leading, spacing: 0) { name(live); actions(live) }
        }
        .padding(.horizontal, 12)
    }

    private func name(_ live: LiveSession) -> some View {
        Text(live.machine.name)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(live.hasEnded ? "Sessão encerrada" : "Sessão aberta")
    }

    private func actions(_ live: LiveSession) -> some View {
        Menu {
            Button("Consultar terminal") { Task { await origin.ask() } }
                .disabled(!live.status.canWrite)
                .accessibilityIdentifier("terminal-query")
            Button("Adiar consultas") { Task { await origin.delay() } }
            Button("Continuar consultas") { Task { await origin.resume() } }
            Button("Derrubar sessão") { Task { await origin.end(.dropped) } }
            Button("Encerrar com erro") { Task { await origin.end(.remoteExit(1)) } }
        } label: {
            Label("Programa de teste", systemImage: "terminal")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityIdentifier("terminal-program")
    }
}
#endif
