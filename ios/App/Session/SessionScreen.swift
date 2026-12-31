import GameController
import KeySettings
import Shell
import SwiftUI
import TerminalInput
import UIKit

/// The page of an open Session in one window: the terminal, its keys, and how it ended.
struct SessionScreen: View {
    let live: LiveSession
    let window: ConnectionWindow
    let keys: KeyPreferences?
    /// A preference sheet is up. The keys are read again when it goes.
    let covered: Bool
    let retry: () -> Void
    let closeTab: () -> Void
    let machines: () -> Void
    /// nil when its Machine is not in the list.
    let options: (() -> Void)?
    var disconnect: (() -> Void)? = nil
    var address: AddressNotice?
    private var refusal: ConnectionEnding? { address?.ending ?? window.refusal }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var row = KeyPreferences.Selection()
    @State private var keyboard = CGFloat(0)
    @State private var hardware = HardwareKeyboard.shared
    @State private var showFailed = false
    /// The question on the screen, and when it came or what was in its place left. Another may already wait behind it.
    /// An alert that is still closing would not open again, and one that is still opening would not close.
    @State private var question: PasteRequest?
    @State private var moved = ContinuousClock.now
    private struct Asking: Equatable { let question: PasteRequest?, covered: Bool }
    /// The banners over the terminal, which are not the Machine's business.
    @State private var banners = CGFloat(0)
    @ScaledMetric(relativeTo: .body) private var letter = 12.0
    @Environment(\.verticalSizeClass) private var height
    private var name: String { live.machine.name }

    var body: some View {
        Group {
            if live.holder == window.id { terminal } else { elsewhere.tint(Color(SessionScheme.accent)) }
        }
        .background(Color(SessionScheme.background).ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color(SessionScheme.bar), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarVisibility(isTight ? .hidden : .visible, for: .navigationBar)
        .toolbar { if live.holder == window.id { ToolbarItem(placement: .topBarTrailing) { actions.tint(Color(SessionScheme.accent)) } } }
        .task(id: covered) { if !covered, let keys, let saved = try? await keys.load() { row = saved } }
        .onChange(of: covered, initial: true) {
            moved = .now
            cover()
        }
        .onChange(of: question) { cover() }
        .onChange(of: live.isClosed, initial: true) { _, closed in if closed { window.closed() } }
        .onChange(of: live.holder) { _, holder in
            // The window that had it is gone. If it was this one, on its way out, it stays free.
            if holder == nil, window.session === live { live.take(window.id) }
            cover()
        }
        .onChange(of: live.state, initial: true) { _, state in
            guard window.refusal == nil, case .ended(let ending) = state else { return }
            if ending.identity != nil, live.holder == window.id { window.showIdentity() }
            else { say(ending) }
        }
        .onChange(of: refusal, initial: true) { _, refusal in
            if let refusal, !live.hasEnded { say(.refused(refusal), output: address?.connect != nil) }
        }
    }

    /// The sheet may have been here before the Session, and the alert opens some time after its question.
    private func cover() { if live.holder == window.id { live.isCovered = covered || question != nil } }

    private func say(_ ending: SessionEnding, output: Bool = false) {
        var words = AttributedString(ending.title + ". " + ending.text + (output ? " " + AddressNotice.output : ""))
        words.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(words).post()
    }

    // MARK: Terminal

    private var showsKeys: Bool { row.physical || !hardware.isConnected }
    /// An iPhone on its side with the keyboard up. The bar gives its place to the terminal, and the key
    /// that hides the keyboard brings it back.
    private var isTight: Bool {
        height == .compact && live.showsKeyboard && !hardware.isConnected && !live.hasEnded && live.holder == window.id
    }

    private var terminal: some View {
        GeometryReader { space in
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    if live.showsCheck { check } else if let coming = live.coming { self.coming(coming) }
                    if live.lateCopy != nil { lateCopy }
                }
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { banners = $0 }
                TerminalSurface(live: live, window: window.id, letter: letter, covered: banners)
                    .overlay(alignment: .bottomTrailing) { end }
                    .overlay(alignment: .top) { notice }
                if window.connectingAddress {
                    ConnectionView(window: window, retry: {}, back: machines, options: {}, machines: machines,
                                   show: { ConnectionScenes.shared.showAsker(of: window) })
                        .frame(maxHeight: space.size.height * 0.6)
                } else if case .ended(let ending) = live.state {
                    EndingPanel(ending: ending, limit: space.size.height * 0.6, retry: retry, close: closeTab,
                                address: address, details: { window.showIdentity() }, window: window, refusal: refusal,
                                machines: machines, options: options)
                } else if let refusal {
                    EndingPanel(ending: .refused(refusal), limit: space.size.height * 0.6, list: machines, address: address)
                } else if showsKeys {
                    ExtraKeysRow(live: live, window: window.id, layout: row.editor.draft, hide: isTight ? { hideKeyboard() } : nil)
                }
            }
            .padding(.bottom, keyboard)
        }
        .background { KeyboardProbe { height in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { keyboard = height } } }
        .tint(Color(SessionScheme.accent))
        .alert("Confirmar colagem", isPresented: Binding(get: { question != nil }, set: { _ in }), presenting: question) { question in
            Button("Cancelar", role: .cancel) { answer(question, false) }
            Button("Colar") { answer(question, true) }
        } message: { Text("Colar \($0.lineCount) linhas no terminal?") }
        // Under a sheet no alert opens. The question waits for the page to be in sight.
        .task(id: Asking(question: live.status.question, covered: covered)) {
            if question != nil {
                await alertSettles()
                if Task.isCancelled { return }
                (question, moved) = (nil, .now)
            }
            guard !covered, let next = live.status.question else { return }
            await alertSettles()
            if !Task.isCancelled { (question, moved) = (next, .now) }
        }
        // Its alert goes with the page. On the way back the question comes again, if it still waits.
        .onDisappear { (question, moved) = (nil, .now) }
        // The question is light or dark with the system, not with the terminal.
        .tint(Color(uiColor: .label))
    }

    /// The button closes the alert by itself.
    private func answer(_ asked: PasteRequest, _ allow: Bool) {
        (question, moved) = (nil, .now)
        live.send(.answer(asked, allow), in: window.id)
    }

    private func alertSettles() async {
        try? await Task.sleep(until: moved + .milliseconds(600))
    }

    private var check: some View {
        banner { HStack { ProgressView(); Text("Verificando a conexão…") } }
            .accessibilityIdentifier("session-check")
    }

    @ViewBuilder private func coming(_ coming: LiveSession.Coming) -> some View {
        banner {
            if coming == .soon {
                HStack { ProgressView(); Text(LiveSession.coming) }
            } else {
                VStack(alignment: .leading) {
                    Text("\(name) \(LiveSession.stuck)").fixedSize(horizontal: false, vertical: true)
                    Button("Desconectar", role: .destructive) { disconnectSession() }
                        .frame(minHeight: 44).accessibilityIdentifier("session-coming-disconnect")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("session-coming")
    }

    private var lateCopy: some View {
        banner {
            ViewThatFits(in: .horizontal) {
                HStack { lateCopyText; Spacer(); lateCopyButtons }
                VStack(alignment: .leading) { lateCopyText; HStack { lateCopyButtons } }
            }
        }
    }

    private var lateCopyText: some View {
        Text("\(name) enviou um texto para copiar").accessibilityIdentifier("late-copy")
    }

    @ViewBuilder private var lateCopyButtons: some View {
        Button("Copiar") { live.answerLateCopy(true) }.frame(minHeight: 44).accessibilityIdentifier("late-copy-accept")
        Button("Descartar") { live.answerLateCopy(false) }.frame(minHeight: 44).accessibilityIdentifier("late-copy-discard")
    }

    private func banner(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .foregroundStyle(Color(SessionScheme.barText))
            .background(Color(SessionScheme.bar))
    }

    @ViewBuilder private var notice: some View {
        if let text = live.notice {
            Text(text).font(.subheadline).multilineTextAlignment(.center)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .foregroundStyle(Color(SessionScheme.barText))
                .background(Color(SessionScheme.key), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(SessionScheme.outline)))
                .padding(12)
                .allowsHitTesting(false)
                .accessibilityIdentifier("session-notice")
        }
    }

    private func hideKeyboard() {
        // Not an action for whoever has the focus: the terminal takes only those of its own menu, and it would go on
        // to something else of the page.
        live.canvas?.hideKeyboard()
    }

    @ViewBuilder private var end: some View {
        if live.status.reading {
            Button { live.input.toEnd() } label: {
                Label(live.status.newOutput ? "Nova saída" : "Ir para o fim", systemImage: "arrow.down.to.line")
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .foregroundStyle(Color(live.status.newOutput ? SessionScheme.onAccent : SessionScheme.barText))
                    .background(Color(live.status.newOutput ? SessionScheme.accent : SessionScheme.key), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(12)
            .accessibilityIdentifier("scroll-end")
        }
    }

    private var actions: some View {
        Menu {
            Button(live.status.selecting ? "Copiar seleção" : "Copiar tela", systemImage: "doc.on.doc") { live.copyVisible() }
            Button("Selecionar tudo", systemImage: "selection.pin.in.out") { live.input.select(.all) }
            Section {
                Button("Aumentar fonte", systemImage: "textformat.size.larger") { live.resizeFont { $0.larger() } }
                    .disabled(!live.status.canGrow)
                Button("Diminuir fonte", systemImage: "textformat.size.smaller") { live.resizeFont { $0.smaller() } }
                    .disabled(!live.status.canShrink)
            }
            .menuActionDismissBehavior(.disabled)
            Section {
                if live.showsKeyboard {
                    Button("Ocultar teclado", systemImage: "keyboard.chevron.compact.down", action: hideKeyboard)
                }
                if let options { Button("Opções da máquina", systemImage: "slider.horizontal.3", action: options) }
            }
            if live.hasEnded { Button("Fechar aba", systemImage: "xmark", action: closeTab) }
            else { Button("Desconectar", systemImage: "xmark.circle", role: .destructive) { disconnectSession() } }
        } label: {
            Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Ações da sessão")
        .accessibilityIdentifier("session-actions")
    }

    private func disconnectSession() {
        if let disconnect { disconnect() } else { live.disconnect() }
    }

    // MARK: Another window has it

    private var elsewhere: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: "macwindow.on.rectangle").font(.largeTitle).accessibilityHidden(true)
                Text("Sessão aberta em outra janela").font(.title2.bold()).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("session-elsewhere")
                if showFailed {
                    Text(ConnectionView.showFailed).multilineTextAlignment(.center).foregroundStyle(Color(SessionScheme.muted))
                }
                VStack(spacing: 8) {
                    if let scene = live.scene {
                        WideButton(title: "Mostrar") {
                            showFailed = false
                            ConnectionScenes.show(scene) {
                                showFailed = true
                                AccessibilityNotification.Announcement(ConnectionView.showFailed).post()
                            }
                        }
                        .mainAction()
                        .accessibilityIdentifier("session-show")
                    }
                    WideButton(title: "Trazer para cá") { live.take(window.id) }
                        .buttonStyle(.bordered).accessibilityIdentifier("session-take")
                }
                .padding(.top, 8)
            }
            .frame(maxWidth: 540).padding(24).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .foregroundStyle(Color(SessionScheme.barText))
    }
}

/// Under the last output, which stays readable. No colour of error: the icon and the words tell.
private struct EndingPanel: View {
    let ending: SessionEnding
    let limit: CGFloat
    var retry: () -> Void = {}
    var close: () -> Void = {}
    /// Reconectar found no Machine for sure, and the list is where to go on.
    var list: (() -> Void)?
    var address: AddressNotice?
    @Environment(\.dynamicTypeSize) private var size
    var details: () -> Void = {}
    var window: ConnectionWindow?
    var refusal: ConnectionEnding?
    var machines: (() -> Void)?
    var options: (() -> Void)?
    @State private var height = CGFloat(0)
    @State private var bottom = CGFloat(0)
    private enum Focus: Hashable { case retry, progress, refusal, cancel, reason }
    @AccessibilityFocusState private var focus: Focus?
    @State private var moveFocus = false
    private var reconnecting: Bool { window?.reconnecting == true }

    var body: some View {
        VStack(spacing: 0) {
            words
            // Always in sight, however large the text.
            Group {
                if size.isAccessibilitySize {
                    VStack { buttons }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack { buttons }
                        VStack { buttons }
                    }
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 16).padding(.vertical, 12)
            // Squeezed, their words are drawn over one another. The text above is what gives way, and scrolls.
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { bottom = $0 }
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(Color(SessionScheme.barText))
        .background(Color(SessionScheme.bar).ignoresSafeArea())
        .onChange(of: reconnecting) { _, active in
            if active {
                if moveFocus { focus = .progress }
            } else if refusal == nil, moveFocus || focus == .progress || focus == .cancel {
                focus = .retry
                moveFocus = false
            }
        }
        .onChange(of: refusal, initial: true) { _, value in
            guard !reconnecting, let value else { return }
            if moveFocus || focus == .progress || focus == .cancel || focus == .retry {
                focus = .refusal
            } else {
                let words = [value.title, value.text, address?.connect != nil ? AddressNotice.output : nil]
                    .compactMap { $0 }.joined(separator: ". ")
                AccessibilityNotification.Announcement(words).post()
            }
            moveFocus = false
        }
    }

    private var words: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let window, reconnecting { progress(window) }
                if let refusal {
                    description(.refused(refusal), address: address, isRefusal: true)
                    description(ending, identified: false)
                } else {
                    description(ending, address: address)
                }
                if address?.connect != nil {
                    Text(AddressNotice.output).font(.subheadline).foregroundStyle(Color(SessionScheme.muted))
                } else if ending.reconnects, !reconnecting, refusal == nil {
                    Text("Reconectar abre um terminal novo e apaga a saída desta tela.")
                        .font(.subheadline).foregroundStyle(Color(SessionScheme.muted))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 640, alignment: .leading)
            .padding([.top, .horizontal], 16)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(height, max(80, limit - bottom)))
    }

    private func description(_ reason: SessionEnding, address: AddressNotice? = nil, identified: Bool = true,
                             isRefusal: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(reason.title, systemImage: reason.symbol).font(.headline)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier(identified ? "ending-title" : "previous-ending-title")
                .accessibilityFocused($focus, equals: isRefusal ? .refusal : .reason)
            Text(verbatim: address?.display(reason.text) ?? reason.text)
                .font(.subheadline).accessibilityLabel(reason.text)
                .accessibilityIdentifier(identified ? "ending-text" : "previous-ending-text")
        }
    }

    @ViewBuilder private func progress(_ window: ConnectionWindow) -> some View {
        if !size.isAccessibilitySize { progressTitle }
        if window.elsewhere != nil {
            Text("Responda na outra janela")
            Button("Mostrar") { ConnectionScenes.shared.showAsker(of: window) }
                .accessibilityIdentifier("connection-show")
            if window.showFailed { Text(ConnectionView.showFailed) }
        } else if let approval = window.approval {
            Text("Entre no Tailscale e aprove o acesso. A conexão continua sozinha. Pode levar até 30 minutos.")
            if window.pageFailed {
                Text(approval.text).font(.body.monospaced()).textSelection(.enabled).accessibilityIdentifier("approval-address")
            }
            Button(window.pageFailed ? "Tentar abrir" : "Abrir página") { window.openPage() }
                .accessibilityIdentifier("approval-open")
        }
    }

    private var progressTitle: some View {
        Text("Reconectando a \(window?.machine?.name ?? "")…")
            .font(.headline).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("session-reconnecting")
            .accessibilityFocused($focus, equals: .progress)
    }

    @ViewBuilder private var buttons: some View {
        if let list = list ?? ((refusal?.second == .list || refusal?.second == .machines) ? machines : nil) {
            if let address, let connect = address.connect {
                WideButton(title: address.display(address.title), perform: connect).mainAction()
                    .accessibilityLabel(address.title).accessibilityIdentifier("session-address")
                WideButton(title: "Ver máquinas", perform: list).buttonStyle(.bordered).accessibilityIdentifier("session-list")
            } else {
                WideButton(title: "Ver máquinas", perform: list).mainAction().accessibilityIdentifier("session-list")
            }
        } else {
            if let refused = refusal, let title = refused.retry {
                reconnectButton(title)
            } else if ending.reconnects, refusal == nil {
                reconnectButton("Reconectar")
            }
            if refusal?.second == .options, let options {
                WideButton(title: "Opções da máquina", perform: options).buttonStyle(.bordered)
                    .opacity(reconnecting ? 0 : 1).allowsHitTesting(!reconnecting).accessibilityHidden(reconnecting)
            }
            if ending.identity != nil {
                WideButton(title: "Ver detalhes", perform: details).buttonStyle(.bordered).accessibilityIdentifier("session-details")
                    .opacity(reconnecting ? 0 : 1).allowsHitTesting(!reconnecting).accessibilityHidden(reconnecting)
            }
            closeButton
        }
    }

    @ViewBuilder private func reconnectButton(_ title: String) -> some View {
        if reconnecting {
            if size.isAccessibilitySize {
                HStack(alignment: .top, spacing: 12) {
                    ProgressView().accessibilityHidden(true)
                    progressTitle.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ZStack {
                    WideButton(title: title, perform: {}).mainAction()
                        .disabled(true).hidden().accessibilityHidden(true)
                    ProgressView().accessibilityHidden(true).allowsHitTesting(false)
                }
            }
        } else {
            WideButton(title: title) {
                moveFocus = focus == .retry
                retry()
            }
            .mainAction().accessibilityIdentifier("session-reconnect")
            .accessibilityFocused($focus, equals: .retry)
        }
    }

    private var closeButton: some View {
        ZStack {
            // Both labels reserve their space so that Cancel stays at the
            // former Close target even when it takes two lines.
            if reconnecting {
                WideButton(title: "Fechar aba", perform: {}).buttonStyle(.bordered)
                    .disabled(true).hidden().accessibilityHidden(true)
                WideButton(title: "Cancelar reconexão") {
                    moveFocus = focus == .cancel || focus == .progress
                    window?.cancelReconnect()
                }
                .buttonStyle(.bordered).accessibilityIdentifier("session-reconnect-cancel")
                .accessibilityFocused($focus, equals: .cancel)
            } else {
                WideButton(title: "Cancelar reconexão", perform: {}).buttonStyle(.bordered)
                    .disabled(true).hidden().accessibilityHidden(true)
                WideButton(title: "Fechar aba", perform: close).buttonStyle(.bordered).accessibilityIdentifier("session-close")
            }
        }
    }
}

private extension View {
    /// The one that most people want, filled with the green of the terminal.
    func mainAction() -> some View {
        buttonStyle(.borderedProminent).foregroundStyle(Color(SessionScheme.onAccent))
    }
}

/// The keys that a touch keyboard lacks, in the order the owner chose.
struct ExtraKeysRow: View {
    let live: LiveSession
    let window: SceneID
    let layout: KeyLayout
    /// Hides the keyboard, when nothing else on the page can.
    let hide: (() -> Void)?
    /// There are more keys on that side.
    private struct More: Equatable { var before = false, after = false }
    @State private var more = More()
    /// What the arrow under the finger was pressed for. VoiceOver presses without a finger.
    @State private var held: LiveSession.Purpose?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 0) {
            caps
            if let hide {
                Button(action: hide) {
                    Image(systemName: "keyboard.chevron.compact.down").font(.body)
                        .frame(minWidth: 48, minHeight: 44).contentShape(Rectangle())
                        .foregroundStyle(Color(SessionScheme.barText))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ocultar teclado")
                .accessibilityIdentifier("hide-keyboard")
            }
        }
        .frame(height: 48)
        .background(Color(SessionScheme.bar).ignoresSafeArea(edges: .bottom))
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var caps: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(Array(layout.rowGroups.enumerated()), id: \.offset) { _, group in
                    HStack(spacing: 4) {
                        ForEach(Array(group.enumerated()), id: \.offset) { _, cap in key(cap) }
                    }
                }
            }
            .padding(.horizontal, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
        .onScrollGeometryChange(for: More.self) { place in
            More(before: place.visibleRect.minX > 1, after: place.visibleRect.maxX < place.contentSize.width - 1)
        } action: { more = $1 }
        // Over the keys and not a mask on them: the system refuses a tap on Colar while it is faded.
        .overlay(alignment: .leading) { if more.before { fade(.leading, .trailing) } }
        .overlay(alignment: .trailing) { if more.after { fade(.trailing, .leading) } }
        .disabled(live.state == .checking || !live.status.canWrite)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Teclas extras")
        .accessibilityIdentifier("extra-keys")
    }

    private func fade(_ from: UnitPoint, _ to: UnitPoint) -> some View {
        let bar = Color(SessionScheme.bar)
        return LinearGradient(colors: [bar, bar.opacity(0)], startPoint: from, endPoint: to)
            .frame(width: 28).allowsHitTesting(false)
    }

    @ViewBuilder private func key(_ cap: KeyCap) -> some View {
        switch cap {
        case .paste:
            // The system's own button: it gives the text with no permission alert.
            PasteButton(payloadType: String.self) { texts in live.paste(texts.first, from: .extraKey, in: window) }
                .labelStyle(.titleOnly).buttonBorderShape(.roundedRectangle(radius: 8))
                .tint(Color(SessionScheme.key))
                .frame(minHeight: 44)
                .accessibilityIdentifier("extra-paste")
        case .ctrl: toggle(cap, .control)
        case .alt: toggle(cap, .alt)
        case .left, .up, .down, .right:
            button(cap).buttonRepeatBehavior(.enabled)
                .buttonStyle(KeyStyle { down in held = down ? cap.event.map { live.purpose(of: $0) } : nil })
        default: button(cap).buttonStyle(KeyStyle())
        }
    }

    private func button(_ cap: KeyCap) -> some View {
        Button {
            guard let event = cap.event, held == nil || held == live.purpose(of: event) else { return }
            live.press(event, in: window)
        } label: { face(cap, on: false) }
            .accessibilityLabel(cap.spoken)
            .accessibilityIdentifier("extra-\(cap)")
    }

    private func toggle(_ cap: KeyCap, _ modifier: KeyStroke.Modifiers) -> some View {
        let on = live.status.latched.contains(modifier)
        return Button { live.toggle(modifier, in: window) } label: { face(cap, on: on) }
            .buttonStyle(KeyStyle())
            .accessibilityLabel(cap.spoken)
            .accessibilityValue(on ? "Travada para a próxima tecla" : "Solta")
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier("extra-\(cap)")
    }

    private var strong: Bool { contrast == .increased }

    private func face(_ cap: KeyCap, on: Bool) -> some View {
        Text(cap.symbol).font(.body.monospaced().weight(on ? .bold : .regular)).underline(on)
            .padding(.horizontal, 6)
            .frame(minWidth: 40, minHeight: 40)
            .foregroundStyle(Color(on ? SessionScheme.onAccent : SessionScheme.barText))
            .background(Color(on ? SessionScheme.accent : SessionScheme.key), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(strong ? SessionScheme.muted : SessionScheme.outline), lineWidth: strong ? 2 : 1))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// It says when a finger goes down on the key and when it leaves, which a key that repeats needs.
private struct KeyStyle: ButtonStyle {
    var pressed: @MainActor (Bool) -> Void = { _ in }
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed || !isEnabled ? 0.5 : 1)
            .onChange(of: configuration.isPressed) { _, down in pressed(down) }
    }
}

private extension KeyCap {
    /// Shell knows the bytes. The two sticky ones and Colar are not keys.
    var event: InputEvent? {
        switch self {
        case .escape: .key(.escape)
        case .tab: .key(.tab)
        case .left: .key(.left)
        case .up: .key(.up)
        case .down: .key(.down)
        case .right: .key(.right)
        case .home: .key(.home)
        case .end: .key(.end)
        case .pageUp: .key(.pageUp)
        case .pageDown: .key(.pageDown)
        case .pipe, .slash, .dash, .tilde: .text(symbol)
        case .paste, .ctrl, .alt: nil
        }
    }
}

/// A physical keyboard has the keys of the row already.
@Observable @MainActor
final class HardwareKeyboard {
    static let shared = HardwareKeyboard()
    private(set) var isConnected = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    private init() {
        #if TAILTERMTEST && targetEnvironment(simulator)
        // The Mac's own keyboard counts as one in the simulator.
        if ProcessInfo.processInfo.arguments.contains("-sample-connections") { return }
        #endif
        isConnected = GCKeyboard.coalesced != nil
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isConnected = GCKeyboard.coalesced != nil }
            })
        }
    }
}

/// Reports how much of the page the keyboard covers. The window ignores the keyboard, so that the
/// list beside the terminal does not move.
private struct KeyboardProbe: UIViewRepresentable {
    let report: (CGFloat) -> Void
    func makeUIView(context: Context) -> Probe { Probe(report) }
    func updateUIView(_ probe: Probe, context: Context) { probe.report = report }

    final class Probe: UIView {
        var report: (CGFloat) -> Void
        private var last = CGFloat(0)

        init(_ report: @escaping (CGFloat) -> Void) {
            self.report = report
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            keyboardLayoutGuide.usesBottomSafeArea = false
            // Something has to follow the guide, or this view hears of no change.
            let follower = UIView()
            follower.translatesAutoresizingMaskIntoConstraints = false
            addSubview(follower)
            NSLayoutConstraint.activate([
                follower.topAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
                follower.leadingAnchor.constraint(equalTo: leadingAnchor),
                follower.widthAnchor.constraint(equalToConstant: 1), follower.heightAnchor.constraint(equalToConstant: 1),
            ])
        }

        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            let covered = max(0, bounds.maxY - keyboardLayoutGuide.layoutFrame.minY).rounded()
            guard window != nil, covered != last else { return }
            last = covered
            // Not during this layout pass.
            Task { report(covered) }
        }
    }
}
