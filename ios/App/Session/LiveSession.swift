import Access
import Machines
import Observation
import Shell
import SwiftUI
import TerminalInput
import UIKit

/// One open terminal, with its reader and its emulator. It belongs to the app: turning the device,
/// resizing, leaving the page or closing a window neither ends it nor loses output. One window at a
/// time has the Lease, and only that one writes and sets the size.
@Observable @MainActor
final class LiveSession: Identifiable {
    enum State: Equatable { case open, checking, ended(SessionEnding) }

    /// What the page shows about the terminal. The canvas reads the rest by itself.
    struct Status: Equatable {
        var canWrite = false, selecting = false, reading = false, newOutput = false, composing = false
        var latched: KeyStroke.Modifiers = []
        var question: PasteRequest?
        var canGrow = true, canShrink = true
    }

    nonisolated let id = UUID()
    let machine: Machine
    let input: TerminalInput
    private(set) var state = State.open
    /// Over with nothing left to show: the owner disconnected, or the shell left with zero.
    private(set) var isClosed = false
    /// The window that has it.
    private(set) var holder: SceneID?
    private(set) var status = Status()
    private var copies: CopyRequests
    /// Text that the Machine sent while nobody could see it arrive. Only a tap copies it.
    var lateCopy: String? { copies.waiting }
    /// The check after the background took long, or someone typed during it.
    private(set) var showsCheck = false
    /// The Session does not come to this window yet, because the write of the one before has no room to leave.
    enum Coming: Equatable { case soon, stuck }
    private(set) var coming: Coming?
    var showsKeyboard = false
    /// What will not go out, and what a copy just did. One never hides the other.
    var notice: String? {
        let lines = [loss.map(text(of:)), done].compactMap(\.self)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
    /// The loss on the page. The panel of the end covers it, perhaps before anybody read it.
    private var loss: Loss?
    private var done: String?

    @ObservationIgnored weak var scene: UIWindowScene?
    /// The view that draws it now, if any.
    @ObservationIgnored weak var canvas: TerminalCanvas?
    @ObservationIgnored private let watch = CopyWatch { UIPasteboard.general.changeCount }

    /// The way to VoiceOver. A test puts its own ears here.
    @ObservationIgnored var hears: @MainActor () -> Bool = { UIAccessibility.isVoiceOverRunning }
    @ObservationIgnored var speak: @MainActor (String, _ later: Bool) -> Void = { text, later in
        var words = AttributedString(text)
        words.accessibilitySpeechAnnouncementPriority = later ? .low : .default
        AccessibilityNotification.Announcement(words).post()
    }
    @ObservationIgnored private lazy var output = SpokenOutput(input, allowed: { [weak self] in self?.isHeard == true },
                                                              say: { [weak self] in self?.speak($0, true) })
    @ObservationIgnored private var inSight = false
    @ObservationIgnored private var losing: Task<Void, Never>?
    @ObservationIgnored private var noticing: Task<Void, Never>?

    private var owner: SessionOwner
    private var terminal: any LoginTerminal
    private let relay: SessionAttempt?
    private let onEnd: ((EndReason) -> Void)?
    private let checkLimit: Duration, comingLimit: Duration
    @ObservationIgnored private var lease: Lease?
    /// Changes of window. Only the last one gives this Session its Lease: one before it is already revoked.
    @ObservationIgnored private var moves = 0
    @ObservationIgnored private var grid = Shell.Grid()
    @ObservationIgnored private var steps: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// Out of the app, until the connection answers after a return.
    @ObservationIgnored private var away = false
    /// The check of the latest return. Leaving again ends it, and its answer counts for nothing.
    @ObservationIgnored private var check: Task<Void, Never>?
    @ObservationIgnored private var gaveUp = false
    /// While a window waits for the Session.
    @ObservationIgnored private var bringing: Task<Void, Never>?
    /// What was lost and nobody could read yet, for whoever writes and looks next.
    @ObservationIgnored private var owed: Loss?
    /// How many times something was lost.
    @ObservationIgnored private var losses = 0
    private var location: ConnectionIdentity

    init(_ machine: Machine, _ terminal: any LoginTerminal, checkLimit: Duration = .seconds(10), comingLimit: Duration = .seconds(10),
         reading: (any Session)? = nil, onEnd: ((EndReason) -> Void)? = nil) {
        self.machine = machine
        location = ConnectionIdentity(machine)
        self.terminal = terminal
        self.checkLimit = checkLimit
        self.comingLimit = comingLimit
        copies = CopyRequests(watch)
        let owner = SessionOwner(terminal, copies: watch)
        self.owner = owner
        // A test reads something else, to put the emulator behind no filter.
        let relay = onEnd.map { _ in SessionAttempt(owner.session) }
        self.relay = relay
        self.onEnd = onEnd
        input = TerminalInput(session: reading ?? (relay as (any Session)?) ?? owner.session)
        relay?.ended = { [weak self] in self?.finish($0) }
        input.changed = { [weak self] in self?.refresh() }
        input.lost = { [weak self] in self?.lost($0) }
        input.received = { [weak self] in self?.output.output() }
        owner.start { [input] in input.bracketedPaste }
        read()
    }

    /// The old attempt has ended before this is called. Keep the emulator and give the
    /// new transport a fresh lease, even if the same scene is still looking at it.
    func reconnect(_ terminal: any LoginTerminal, machine: Machine) {
        guard let relay, hasEnded, !isClosed else { return }
        let window = holder
        if let window { release(window) }
        reading?.cancel()
        check?.cancel()
        check = nil
        steps = nil
        gaveUp = false
        away = false
        location = ConnectionIdentity(machine)
        self.terminal = terminal
        owner = SessionOwner(terminal, copies: watch)
        relay.replace(with: owner.session)
        forgetCopy()
        state = .open
        owner.start { [input] in input.bracketedPaste }
        read()
        if let window { take(window) }
    }

    var terminalGrid: Shell.Grid { grid }

    var hasEnded: Bool { if case .ended = state { true } else { isClosed } }

    func isOf(_ row: Machine) -> Bool { location.matches(row) }

    func follow(_ rows: [Machine]) { location.follow(rows) }

    /// What Reconectar looks for.
    var identity: Machine { location.machine }

    // MARK: Reading

    /// The one reader. Whoever takes over waits until the one before it applied what it already had.
    func read() {
        let previous = reading
        previous?.cancel()
        reading = Task { [weak self, input] in
            await previous?.value
            let reason = await input.read { self?.copied($0, from: $1) }
            if let reason { self?.finish(reason) }
        }
    }

    private func refresh() {
        canvas?.refresh()
        let end = input.button(space: .infinity)
        let value = Status(canWrite: input.canWrite, selecting: input.selection != nil, reading: end != .hidden,
                           newOutput: end == .newOutput, composing: input.markedText != nil, latched: input.latched,
                           question: input.pending, canGrow: input.font.canGrow, canShrink: input.font.canShrink)
        if value != status { status = value }
    }

    private func finish(_ reason: EndReason, cause: AccessError? = nil) {
        guard !hasEnded else { return }
        showsCheck = false
        stopBringing()
        // The panel says why it ended, and that something did not go out.
        let unsent = owed != nil || loss != nil
        (owed, loss, done) = (nil, nil, nil)
        switch reason {
        case .remoteExit(0): isClosed = true
        case .closedByOwner where !gaveUp: isClosed = true
        default:
            state = .ended(.of(gaveUp ? .dropped : reason, cause: cause ?? (gaveUp ? nil : terminal.cause), machine: machine.name, away: away,
                               unsent: unsent))
        }
        if isClosed || cause == .machineRemoved || terminal.cause == .machineRemoved { forgetCopy() }
        // Nothing to come back to. A window that shows it still has it.
        if relay != nil {
            input.setLease(nil)
            lease = nil
        }
        if isClosed, onEnd == nil { Sessions.shared.remove(self) }
        canvas?.settleFocus()
        onEnd?(reason)
    }

    func disconnect() {
        let session = owner.session
        Task { await session.close() }
    }

    func removed(_ id: MachineID) {
        guard machine.id == id, !hasEnded else { return }
        forgetCopy()
        finish(.dropped, cause: .machineRemoved)
        disconnect()
    }

    // MARK: Windows

    /// The window that had it loses it, with whatever it had not sent.
    func take(_ window: SceneID) {
        guard holder != window else { return }
        holder = window
        moves += 1
        let move = moves
        drop()
        bring()
        then { [weak self, owner] in
            let lease = await owner.move(to: window)
            guard let self, self.moves == move, !self.hasEnded else { return }
            self.lease = lease
            self.stopBringing()
            if self.state == .open, !self.away { self.grant() }
            self.canvas?.follow()
            try? await owner.session.resize(self.grid, lease: lease)
        }
    }

    func release(_ window: SceneID) {
        guard holder == window else { return }
        holder = nil
        moves += 1
        scene = nil
        canvas?.stopRepeating()
        canvas?.settleFocus()
        stopBringing()
        drop()
        then { [owner] in await owner.detach(window) }
    }

    /// On screen, in the active window. An interruption ends the period in which a copy may be written, and a
    /// loss that still shows is told again after it.
    func setVisible(_ visible: Bool) {
        inSight = visible
        watch.setInUse(visible)
        visible ? settle() : conceal()
    }

    /// Replacing a closed tab returns accessibility focus without asking
    /// UIKit to present the keyboard. A tap can still focus the terminal.
    var keepsKeyboardClosed = false
    private var covered = false
    var isCovered: Bool {
        get { covered || (keepsKeyboardClosed && !showsKeyboard) }
        set {
            guard newValue != covered else { return }
            covered = newValue
            covered ? conceal() : settle()
            canvas?.settleFocus()
        }
    }

    private func drop() {
        setVisible(false)
        isCovered = false
        lease = nil
        input.setLease(nil)
    }

    private func grant() {
        guard let lease else { return bring() }
        input.setLease(lease)
        settle()
    }

    /// Nobody can take back the write that the connection already has, and that may be a whole paste. The app
    /// never ends the Session by itself: the owner waits, or disconnects.
    private func bring() {
        stopBringing()
        guard !hasEnded, !away else { return }
        bringing = Task { [weak self, comingLimit] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.showComing() }
            try? await Task.sleep(for: comingLimit - .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            coming = .stuck
            speak("\(machine.name) \(Self.stuck)", false)
        }
    }

    static let coming = "Trazendo a sessão para esta janela…"
    static let stuck = "ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar."

    private func showComing() {
        guard bringing != nil, coming == nil else { return }
        coming = .soon
        speak(Self.coming, false)
    }

    private func stopBringing() {
        bringing?.cancel()
        bringing = nil
        coming = nil
    }

    /// Changes of window and of size, one after another.
    private func then(_ step: @escaping @MainActor () async -> Void) {
        let previous = steps
        steps = Task {
            await previous?.value
            await step()
        }
    }

    func resize(_ value: Shell.Grid) {
        guard value != grid else { return }
        grid = value
        input.resize(columns: value.columns, rows: value.rows)
        refresh() // After the end the Machine sends nothing more that would draw it again.
        then { [weak self, owner] in
            guard let self, let lease = self.lease else { return }
            try? await owner.session.resize(value, lease: lease)
        }
    }

    // MARK: Background

    func suspend() {
        guard !hasEnded else { return }
        away = true
        check?.cancel()
        check = nil
        showsCheck = false
        setVisible(false)
        stopBringing()
        input.setLease(nil)
        canvas?.stopRepeating()
    }

    /// The connection may have died meanwhile. No key typed after a return goes out before it answers. What
    /// the connection already had when the app left is not ours any more.
    func resume() {
        guard away, check == nil, !hasEnded else { return }
        state = .checking
        let notice = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.showCheck() }
        }
        let limit = Task { [weak self, checkLimit, terminal] in
            try? await Task.sleep(for: checkLimit)
            guard !Task.isCancelled else { return }
            self?.gaveUp = true
            await terminal.close()
        }
        // The first answer ends the wait: the one of the Machine, or that the owner left again.
        check = Task { [weak self, terminal] in
            let alive = await withTaskCancellationHandler { await terminal.probe() } onCancel: {
                limit.cancel()
                notice.cancel()
            }
            limit.cancel()
            notice.cancel()
            guard !Task.isCancelled, alive, let self, self.state == .checking, !self.gaveUp else { return }
            self.check = nil
            self.away = false
            self.showsCheck = false
            self.state = .open
            if self.holder != nil { self.grant() }
            self.canvas?.follow()
        }
    }

    private func showCheck() {
        guard state == .checking, !showsCheck else { return }
        showsCheck = true
        speak("Verificando a conexão…", false)
    }

    // MARK: VoiceOver and notices

    /// Only for who listens, in the window that has the Session and is in front.
    private var isHeard: Bool { inSight && holder != nil && hears() }

    /// VoiceOver finished something, so the next block of output may go.
    func spoke() { output.finished() }

    private func text(of loss: Loss) -> String {
        switch loss {
        case .typing: "O que você digitou ou colou por último pode não ter chegado a \(machine.name)."
        case .drop(false): "O texto arrastado não chegou. Nada foi colado."
        case .drop(true): "O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado."
        case .paste(false): "A colagem foi cancelada."
        case .paste(true): "A colagem foi cancelada. O que você digitou depois também foi descartado."
        case .refusedPaste: "Colagem cancelada. O que você digitou depois também foi descartado."
        }
    }

    private func lost(_ loss: Loss) {
        losses += 1
        owe(loss)
        settle()
    }

    /// One notice for all of it: the first thing that did not arrive, and that more was lost after it.
    private func owe(_ loss: Loss) { owed = owed?.andMore ?? loss }

    /// What was lost is told when this window can do something about it and somebody sees it.
    private func settle() {
        guard inSight, !covered, input.canWrite, let owed else { return }
        self.owed = nil
        let all = loss?.andMore ?? owed
        loss = all
        speak(text(of: all), false)
        losing?.cancel()
        losing = after(.seconds(5)) { $0.loss = nil }
    }

    /// Nobody can read it any more, so it is told again.
    private func conceal() {
        guard let loss else { return }
        self.loss = nil
        losing?.cancel()
        owed = owed == nil ? loss : loss.andMore
    }

    /// Two seconds for what went well. What failed or was discarded needs time to be read.
    private func tell(_ text: String, for time: Duration = .seconds(2)) {
        done = text
        speak(text, false)
        noticing?.cancel()
        noticing = after(time) { $0.done = nil }
    }

    private func after(_ time: Duration, _ end: @escaping @MainActor (LiveSession) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: time)
            if !Task.isCancelled, let self { end(self) }
        }
    }

    func resizeFont(_ change: (inout TerminalFont) -> Void) {
        change(&input.font)
        speak("Tamanho \(Int(input.font.size.rounded()))", false)
    }

    // MARK: Input

    /// The page of a window may still be there for a moment after another one took the Session, with a key
    /// held down or a button under a finger. Only a test leaves the window out.
    private func isFrom(_ window: SceneID?) -> Bool { window == nil || holder == window }

    func send(_ event: InputEvent, in window: SceneID? = nil) {
        guard isFrom(window) else { return late(event) }
        if event.isTyped, !input.canWrite, !isForSelection(event) { refuse() }
        input.send(event)
    }

    /// A dictation or a paste may begin in the window that had the Session and arrive after another one took it. It goes
    /// nowhere, and whoever has the Session hears so. The page already says why its keys do nothing.
    private func late(_ event: InputEvent) {
        guard !hasEnded else { return }
        switch event {
        case .dictation(let text) where !text.isEmpty: lost(.typing)
        case .paste(_, .some(let text)) where !text.isEmpty: lost(.typing)
        default: break
        }
    }

    /// A key that is text by itself comes after a composition, as the others do. The system does not know of it.
    func press(_ event: InputEvent, in window: SceneID? = nil) {
        if isForSelection(event) { return send(event, in: window) }
        send(.unmark, in: window)
        send(event, in: window)
    }

    private func isForSelection(_ event: InputEvent) -> Bool {
        if case .key(let key, _) = event { input.selectionTakes(key) } else { false }
    }

    /// What a key was pressed for. If it stays down and this changes, it does nothing more: it would go on from
    /// the selection to the Machine, or run a line that just lost its text.
    struct Purpose: Equatable { fileprivate let isForSelection: Bool, losses: Int }
    func purpose(of event: InputEvent) -> Purpose { Purpose(isForSelection: isForSelection(event), losses: losses) }

    /// It is not kept for later, and the owner hears so: why at once, and that it was lost with the first
    /// chance to type it again.
    private func refuse() {
        guard !hasEnded else { return }
        explain()
        losses += 1
        owe(.typing)
    }

    private func explain() { state == .checking ? showCheck() : showComing() }

    /// The wheel is input too, so only for the window that has the Session.
    func scroll(rows: Int, in window: SceneID) -> Bool {
        guard isFrom(window) else { return false }
        input.scroll(rows: rows)
        return true
    }

    func toggle(_ modifiers: KeyStroke.Modifiers, in window: SceneID? = nil) {
        guard isFrom(window) else { return }
        explain()
        input.toggle(modifiers)
    }

    /// It goes in its turn: after what was typed before it, and before any later key.
    func paste(_ text: String?, from origin: PasteOrigin, in window: SceneID? = nil) {
        send(.paste(origin, text), in: window)
    }

    /// Text dropped in this window. It takes its place now, and what is typed next waits until it loads. If it
    /// takes too long, fails or loses its window, nothing of it goes out, and nothing typed after it either.
    func drop(in window: SceneID, limit: Duration = .seconds(5)) -> ExpectedText? {
        guard isFrom(window) else { return nil }
        guard input.canWrite, let text = input.expectText() else { refuse(); return nil }
        Task {
            try? await Task.sleep(for: limit)
            text.arrive(nil)
        }
        return text
    }

    // MARK: Copy

    private func copied(_ text: String, from origin: CopyOrigin?) {
        let inUse = state == .open && input.canWrite
        let before = lateCopy
        if let text = copies.received(text, from: origin, lease: inUse ? lease : nil) {
            watch.write { Self.write(text) }
        } else if let lateCopy, lateCopy != before {
            speak("\(machine.name) enviou um texto para copiar", false)
        }
    }

    func answerLateCopy(_ accept: Bool) {
        let text = copies.takeWaiting()
        guard accept, let text else { return }
        Self.write(text)
        tell("Texto copiado")
    }

    /// The late copy lasts as long as its Session and its Machine, however long that is.
    func forgetCopy() { _ = copies.takeWaiting() }

    /// The selection, or else the screen.
    func copyVisible(selection: Bool = true) {
        let selecting = selection && input.selection != nil
        guard let text = (selecting ? input.selectedText() ?? input.copyScreen() : input.copyScreen()).text else {
            return tell("A \(selecting ? "seleção" : "tela") está vazia. Nada foi copiado.", for: .seconds(5))
        }
        Self.write(text)
        input.clearSelection()
        tell(selecting ? "Seleção copiada" : "Tela copiada")
    }

    /// The only way from a terminal to the clipboard.
    private static func write(_ text: String) { UIPasteboard.general.string = text }
}

private extension InputEvent {
    /// Something that the owner expects to see on the Machine.
    var isTyped: Bool {
        switch self {
        case .lostFocus, .cancel, .unmark, .answer, .paste(_, nil), .marked("", _): false
        default: true
        }
    }
}

extension LiveSession: Equatable {
    nonisolated static func == (lhs: LiveSession, rhs: LiveSession) -> Bool { lhs === rhs }
}

/// Every open terminal of the app, one for each Machine until tabs exist. Which Machine is which is only
/// for `ConnectionIdentity` to say, and a Session keeps the one that it opened with.
@Observable @MainActor
final class Sessions {
    static let shared = Sessions()
    private var all: [LiveSession] = []
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// A login may end while the app is out, and its Session needs the check of the return too.
    @ObservationIgnored private var away = false
    @ObservationIgnored private var removalObserver: TrustObservation?

    private init() {
        for (name, back) in [(UIApplication.didEnterBackgroundNotification, false),
                             (UIApplication.willEnterForegroundNotification, true)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.away = !back
                    for live in self?.all ?? [] { back ? live.resume() : live.suspend() }
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: UIAccessibility.announcementDidFinishNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { for live in self?.all ?? [] { live.spoke() } }
        })
    }

    func follow(_ rows: [Machine]) {
        for live in all { live.follow(rows) }
    }

    /// nil when there is none, or it closed with nothing to show.
    subscript(_ machine: Machine) -> LiveSession? {
        all.first { $0.isOf(machine) && !$0.isClosed }
    }

    /// The Sessions, open or ended, that no row goes back to: the Machine left the list, it was opened by a short
    /// name that the tailnet has since given to others, or its row already goes to another Session.
    func outside(_ rows: [Machine]) -> [LiveSession] {
        // A row without a mark cannot lead back to a Session. Its own entry remains available.
        let shown = rows.filter { $0.mark != nil }.compactMap { self[$0] }
        return all.filter { live in !live.isClosed && !shown.contains { $0 === live } }
    }

    /// Before the list has anything, no row is missing from it.
    func outside(_ list: MachineListState) -> [LiveSession] {
        list.phase == .loading && list.machines.isEmpty ? [] : outside(list.machines)
    }

    /// While a protection notice takes the place of the list, only what the owner added keeps its row.
    func outside(_ list: MachineListState?, noticed: Bool) -> [LiveSession] {
        noticed ? outside(list?.added ?? []) : list.map { outside($0) } ?? []
    }

    /// With an open Session, also those that already left the list.
    var machines: [MachineID] {
        SessionTabs.product.machines + all.filter { !$0.hasEnded }.compactMap(\.machine.id)
    }

    func observeRemoval(in trust: TrustStore) {
        SessionTabs.product.observeRemoval(in: trust)
        removalObserver?.cancel()
        removalObserver = trust.observe { [weak self] event in
            guard case .removed(let id) = event else { return }
            Task { @MainActor in
                for live in self?.all ?? [] { live.removed(id) }
            }
        }
    }

    /// Open on this Machine now, in sight or not. Removing the Machine ends them.
    func open(on id: MachineID) -> Int {
        SessionTabs.product.machines.count { $0 == id } + all.count { $0.machine.id == id && !$0.hasEnded }
    }

    /// Whether there is still something to go back to.
    func has(_ live: LiveSession) -> Bool { !live.isClosed && all.contains { $0 === live } }

    /// It takes the place of one that ended. An open one never goes without the owner.
    func add(_ live: LiveSession) {
        all.removeAll { $0.hasEnded && $0.isOf(live.machine) }
        all.append(live)
        if away { live.suspend() }
    }

    func remove(_ live: LiveSession) {
        live.forgetCopy()
        all.removeAll { $0 === live }
    }
}
