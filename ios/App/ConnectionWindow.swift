import Access
import Foundation
import Machines
import Observation
import Shell

/// The Session shown in a row and what a tap on that row will do.
@MainActor
struct SessionRow {
    let live: LiveSession?

    init(_ machine: Machine) {
        live = machine.mark == nil ? nil : Sessions.shared[machine]
    }

    func action(connects: Bool, demo: Bool) -> String {
        if demo { return "Conectar a" }
        guard connects else { return "Opções de" }
        return live == nil ? "Conectar a" : "Voltar a"
    }
}

/// What the page of a Machine shows in one window. Leaving it ends an attempt. An open Session
/// belongs to the app and goes on.
@Observable @MainActor
final class ConnectionWindow {
    enum Phase: Equatable {
        /// This build has no Access: the real state of Release.
        case unavailable
        case connecting, open(LiveSession), filesOpen
        case ended(ConnectionEnding)
    }

    enum Sheet: Identifiable, Equatable {
        case question(Question), mismatch(Mismatch), approval(Page), details(FilesModel.Details)
        var id: UUID {
            switch self {
            case .question(let value): value.id
            case .mismatch(let value): value.id
            case .approval(let value): value.id
            case .details(let value): value.id
            }
        }
    }
    struct Question: Equatable { var id = UUID(); let machine: String; let key: HostKey }
    struct Mismatch: Equatable { let id = UUID(); let machine: Machine; let key: HostKey?; let wasOpen: Bool }
    struct Page: Equatable { let id = UUID(); let url: URL }

    /// A new one for each window, as Access asks.
    let scene = UUID()
    /// The same window, as Shell knows it.
    let id = SceneID()
    private(set) var machine: Machine?
    private(set) var phase = Phase.connecting
    /// Set while the login waits for the owner's approval.
    private(set) var approval: ApprovalURL?
    private(set) var pageFailed = false
    /// The window that asks about the identity this one waits for. It changes if that window leaves.
    private(set) var elsewhere: UUID?
    private(set) var showFailed = false
    private(set) var sheet: Sheet?
    private(set) var filesCause: AccessError?
    /// The list has something that may or may not be this Machine, and only the owner can say.
    var isInDoubt: Bool {
        if case .ended(let ending) = phase { return ending.second == .machines }
        return refusal?.second == .machines
    }
    /// Why Reconectar did not connect. The Session that ended is still on the page, with its last output.
    private(set) var refusal: ConnectionEnding?

    /// Output stays on screen until the new terminal is ready.
    private(set) var previousOutput: LiveSession?
    private(set) var connectingAddress = false
    var attemptID: UUID? { current }
    private var current: UUID?
    private var task: Task<Void, Never>?
    /// Takes the tap on the question in `sheet`. Nothing else ever answers.
    private var reply: AsyncStream<Bool>.Continuation?
    /// The question was shown and got no tap, even if Access took it back.
    private var unanswered = false
    private var cancelTabAttempt: (() -> Void)?

    #if TAILTERMTEST && targetEnvironment(simulator)
    /// A page in a given state, to look at. It connects to nothing.
    init(example machine: Machine, phase: Phase, elsewhere: Bool = false, pageFailed: ApprovalURL? = nil) {
        self.machine = machine
        self.phase = phase
        self.elsewhere = elsewhere ? UUID() : nil
        self.pageFailed = pageFailed != nil
        approval = pageFailed
    }
    init() {}
    #endif

    /// A window that goes away takes its attempt with it, and leaves the Session to the others. A
    /// question that waits holds no window, or this would never run.
    isolated deinit {
        task?.cancel()
        previousOutput?.release(id)
        session?.release(id)
    }

    /// Desconectar leaves the Machine available for Reconectar without selecting it.
    var selectedMachine: Machine? {
        if case .ended(let ending) = phase, !ending.selectsMachine { return nil }
        return machine
    }

    /// The Session on this page, ended or not.
    var session: LiveSession? { if case .open(let live) = phase { live } else { nil } }

    /// During login the terminal shares this page only while this window holds its output.
    /// If another window takes it, the login page keeps its own controls.
    var displayedSession: LiveSession? {
        if let session { return session }
        return previousOutput?.holder == id ? previousOutput : nil
    }

    /// Shows the Session that the app already has with this Machine, or opens one. `again` replaces
    /// one that ended, and what was on its screen, only on success.
    ///
    /// `trust` only tells whether an identity is saved. Without it, nothing says that one is not.
    func connect(_ machine: Machine, user: String, access: (any Access)?, trust: TrustStore? = nil, again: Bool = false,
                 replacing: LiveSession? = nil, fromNotice: Bool = false) {
        let returning = SessionRow(machine).live
        if fromNotice {
            task?.cancel()
            previousOutput = session
            connectingAddress = true
            refusal = nil
        } else {
            leave()
        }
        self.machine = machine
        if let live = returning, !(again && live.hasEnded) {
            if let replacing, replacing !== live { Sessions.shared.remove(replacing) }
            return show(live)
        }
        guard let access else {
            phase = .unavailable
            return
        }
        guard let id = machine.id, let target = Target(machine, user: user) else {
            return end(.failed(.outsideTailnet, machine: machine.name))
        }
        phase = .connecting
        let attempt = UUID()
        current = attempt
        let (news, sink) = AsyncStream<News>.makeStream()
        let window = Window(scene: scene, news: sink)
        let watching = Task { [weak self] in
            for await item in news { self?.heed(item, attempt) }
        }
        task = Task { [weak self] in
            var terminal: AccessPTY?
            var failure: AccessError?
            do throws(AccessError) { terminal = try await Self.open(target, access, window) }
            catch { failure = error }
            sink.finish()
            await watching.value
            guard let self, attempt == self.current else {
                await terminal?.close()
                return
            }
            guard let terminal else {
                // A list or another window may have saved it while this one asked.
                let unsaved = failure == .dropped ? await Self.hasNoIdentity(id, in: trust) : false
                guard attempt == self.current else { return }
                return self.finished(failure ?? .dropped, unsaved: unsaved, attempt)
            }
            self.approval = nil
            self.pageFailed = false
            self.wait(for: nil)
            self.closePage()
            // Another window may have opened this Machine meanwhile.
            if let other = Sessions.shared[machine], !other.hasEnded {
                if let replacing { Sessions.shared.remove(replacing) }
                self.show(other)
                await terminal.close()
                return
            }
            let live = LiveSession(machine, terminal)
            if let replacing { Sessions.shared.remove(replacing) }
            Sessions.shared.add(live)
            self.show(live)
        }
    }

    private static func hasNoIdentity(_ id: MachineID, in trust: TrustStore?) async -> Bool {
        switch await trust?.state() {
        case .absent: true
        case .present(let snapshot): snapshot.pins[id] == nil
        case .unavailableNow, .corrupt, nil: false
        }
    }

    private static func open(_ target: Target, _ access: any Access, _ ui: Window, grid: Shell.Grid = .init(),
                             command: [UInt8] = []) async throws(AccessError) -> AccessPTY {
        let link = try await access.connect(target, purpose: .session, ui: ui)
        do throws(AccessError) {
            guard !Task.isCancelled else { throw .cancelled }
            return AccessPTY(try await link.openPTY(command: command, columns: grid.columns, rows: grid.rows), link: link)
        }
        catch {
            await link.close()
            throw error
        }
    }

    /// The registry owns the lifetime of a tab's attempt and of its output.
    /// This page owns only the Access questions and the reason a login ended.
    func openTab(_ request: SessionTabSource.Request, user: String, access: (any Access)?,
                 trust: TrustStore? = nil) async throws -> any LoginTerminal {
        let row = request.machine
        machine = row
        guard let access else {
            phase = .unavailable
            throw AccessError.cancelled
        }
        guard let id = row.id, let target = Target(row, user: user) else {
            tabRefused(.failed(.outsideTailnet, machine: row.name), live: request.live)
            throw AccessError.outsideTailnet
        }
        let attempt = UUID()
        current = attempt
        let (news, sink) = AsyncStream<News>.makeStream()
        let ui = Window(scene: scene, news: sink)
        let watching = Task { [weak self] in
            for await item in news {
                self?.heed(item, attempt)
            }
        }
        let result: Result<AccessPTY, AccessError>
        do throws(AccessError) {
            result = .success(try await Self.open(target, access, ui, grid: request.grid, command: request.command))
        } catch { result = .failure(error) }
        sink.finish()
        await watching.value
        guard current == attempt, !Task.isCancelled else {
            if case .success(let terminal) = result { await terminal.close() }
            throw AccessError.cancelled
        }
        switch result {
        case .success(let terminal):
            clearTabQuestion()
            return terminal
        case .failure(let failure):
            let unsaved = failure == .dropped ? await Self.hasNoIdentity(id, in: trust) : false
            guard current == attempt, !Task.isCancelled else { throw AccessError.cancelled }
            connectingAddress = false
            finished(failure, wasOpen: request.live != nil, unsaved: unsaved, attempt)
            if let live = request.live, case .ended(let ending) = phase { tabRefused(ending, live: live) }
            throw failure
        }
    }

    private func clearTabQuestion() {
        closeQuestion()
        wait(for: nil)
        approval = nil
        pageFailed = false
        closePage()
        connectingAddress = false
        cancelTabAttempt = nil
    }

    func prepareTab(_ machine: Machine, live: LiveSession?, choosingAddress: Bool = false, cancel: @escaping () -> Void) {
        clearTabQuestion()
        self.machine = machine
        current = UUID()
        refusal = nil
        sheet = nil
        unanswered = false
        phase = .connecting
        connectingAddress = live != nil || choosingAddress
        cancelTabAttempt = cancel
    }

    func tabRefused(_ ending: ConnectionEnding, live: LiveSession?) {
        connectingAddress = false
        if let live {
            phase = .open(live)
            refusal = ending
        } else {
            phase = .ended(ending)
        }
    }

    /// Each restored notice gets its own action; taps from the earlier notice cannot dial again.
    func restoreTabChoice(_ machine: Machine, live: LiveSession?) {
        current = UUID()
        self.machine = machine
        tabRefused(.choose(machine), live: live)
    }

    func tabOpened(_ live: LiveSession) {
        clearTabQuestion()
        refusal = nil
        phase = .open(live)
    }

    func cancelTab(live: LiveSession?) {
        current = nil
        clearTabQuestion()
        sheet = nil
        if let live { phase = .open(live) }
    }

    /// Another window keeps the Session until someone asks for it here.
    private func show(_ live: LiveSession) {
        if previousOutput !== live { previousOutput?.release(id) }
        previousOutput = nil
        connectingAddress = false
        phase = .open(live)
        if live.holder == nil { live.take(id) }
    }

    /// From a row that stands only for the Session: it shows that one, or nothing if it has just closed.
    func goBack(to live: LiveSession) -> Bool {
        guard Sessions.shared.has(live) else { return false }
        if session !== live {
            leave()
            machine = live.machine
            show(live)
        }
        return true
    }

    /// As the list and the options are now. A Machine that left the list is not connected to, and a Session
    /// that ended goes only when another one takes its place.
    func retry(user: @escaping @MainActor (Machine) -> String, access: (any Access)?, trust: TrustStore? = nil,
               reopening: @escaping @MainActor (Machine) async -> Reopening) {
        guard let last = session?.identity ?? machine else { return }
        let ended = session.flatMap { $0.hasEnded ? $0 : nil }
        if ended == nil {
            leave()
            machine = last
        }
        refusal = nil
        task?.cancel()
        let attempt = UUID()
        current = attempt
        task = Task { [weak self] in
            let answer = await reopening(last)
            guard let self, attempt == current else { return }
            switch answer {
            case .open(let now):
                connect(now, user: user(now), access: access, trust: trust, again: true, replacing: ended)
            case .choose: stay(.choose(last))
            case .removed: stay(.missing(last))
            }
        }
    }

    func cancelAddressLogin() {
        if let cancelTabAttempt { return cancelTabAttempt() }
        guard connectingAddress, let machine else { return }
        let output = previousOutput
        previousOutput = nil
        leave()
        current = UUID()
        self.machine = machine
        if let output, Sessions.shared.has(output) { show(output) } else { output?.release(id) }
        stay(.choose(machine))
    }

    /// The list changed before the button was pressed.
    func updateNotice(_ ending: ConnectionEnding) {
        guard isInDoubt else { return }
        stay(ending)
    }

    private func stay(_ ending: ConnectionEnding) {
        if session == nil { end(ending) } else { refusal = ending }
    }

    /// Leaves the page: an attempt under way ends, and nothing about it is shown. It answers no
    /// question: a refusal would count for every window that waits for the same key.
    func leave() {
        previousOutput?.release(id)
        previousOutput = nil
        connectingAddress = false
        current = nil
        filesCause = nil
        task?.cancel()
        task = nil
        session?.release(id)
        reply = nil
        unanswered = false
        approval = nil
        pageFailed = false
        wait(for: nil)
        sheet = nil
        refusal = nil
        machine = nil
        phase = .connecting
    }

    /// The Session on this page closed, from here or from another window.
    func closed() {
        guard let session, session.isClosed, let machine else { return }
        Sessions.shared.remove(session)
        current = nil
        refusal = nil
        end(.disconnected(machine.name))
    }

    /// The received identity, over the output that came before it.
    func showIdentity() {
        guard let session, let machine, case .ended(let ending) = session.state, let identity = ending.identity else { return }
        sheet = .mismatch(Mismatch(machine: machine, key: identity.key, wasOpen: true))
    }

    @discardableResult
    func dismissMismatch(_ mismatch: Mismatch) -> Bool {
        guard case .mismatch(mismatch) = sheet else { return false }
        sheet = nil
        return true
    }

    // MARK: What Access tells

    private enum News {
        case question(Question, reply: AsyncStream<Bool>.Continuation), withdrawn(UUID)
        case approval(ApprovalURL)
        case stage(AccessStage)
    }

    private func heed(_ news: News, _ attempt: UUID) {
        guard attempt == current else { return }
        switch news {
        case .question(let question, let reply):
            wait(for: nil)
            self.reply = reply
            unanswered = true
            sheet = .question(question)
        // The sheet closes, and a tap on its way out finds no question.
        case .withdrawn(let id): if case .question(let question) = sheet, question.id == id { closeQuestion() }
        case .approval(let url): wait(for: url)
        // Late news of the window that asked before this one.
        case .stage(.decidingElsewhere) where reply != nil: break
        case .stage(.decidingElsewhere(let scene)): wait(for: scene)
        case .stage: wait(for: nil)
        }
    }

    // MARK: Questions

    func trust(_ question: Question) { answer(question, true) }
    func refuse(_ question: Question) { answer(question, false) }

    private func answer(_ question: Question, _ trusted: Bool) {
        guard case .question(question) = sheet else { return }
        reply?.yield(trusted)
        unanswered = false
        closeQuestion()
    }

    private func closeQuestion() {
        reply = nil
        if case .question = sheet { sheet = nil }
    }

    private func wait(for scene: UUID?) {
        guard elsewhere != scene else { return }
        elsewhere = scene
        showFailed = false
    }

    /// The system did not bring that window to the front.
    func failedToShow(_ scene: UUID) {
        if elsewhere == scene { showFailed = true }
    }

    // MARK: Approval

    /// A later address replaces the one shown. Each opens by itself once.
    private func wait(for url: ApprovalURL) {
        guard approval != url else { return }
        approval = url
        openPage()
    }

    func openPage() {
        guard let approval else { return }
        guard let url = approval.url else {
            pageFailed = true
            return
        }
        pageFailed = false
        sheet = .approval(Page(url: url))
    }

    /// The login keeps waiting. Only that page closes: its news may come after the next one opened.
    func close(_ page: Page, failed: Bool = false) {
        guard case .approval(page) = sheet else { return }
        sheet = nil
        if failed { pageFailed = true }
    }

    // MARK: End

    private func finished(_ failure: AccessError, wasOpen: Bool = false, unsaved: Bool, _ attempt: UUID) {
        guard attempt == current, let machine else { return }
        let approving = approval != nil
        // The question was open here, or in the window that this one waits for.
        let asking: ConnectionEnding.Asking? = (unanswered || elsewhere != nil) && unsaved ? .session : nil
        // Access has already given up on a question that is still here.
        closeQuestion()
        wait(for: nil)
        approval = nil
        pageFailed = false
        closePage()
        fail(failure, machine, wasOpen: wasOpen, approving: approving, asking: asking)
        switch failure {
        case .hostKeyMismatch(let key):
            sheet = .mismatch(Mismatch(machine: machine, key: key, wasOpen: wasOpen))
        case .trust(.mismatch(let key)):
            sheet = .mismatch(Mismatch(machine: machine, key: key, wasOpen: wasOpen))
        default: break
        }
    }

    private func closePage() { if case .approval = sheet { sheet = nil } }

    private func end(_ ending: ConnectionEnding) { phase = .ended(ending) }

    /// The short name does not tell two Machines of the list apart.
    private func fail(_ cause: AccessError, _ machine: Machine, wasOpen: Bool = false, approving: Bool = false,
                      asking: ConnectionEnding.Asking? = nil) {
        if connectingAddress {
            connectingAddress = false
            if let output = previousOutput, Sessions.shared.has(output) { show(output) }
            else { previousOutput?.release(id) }
            previousOutput = nil
            return stay(.choose(machine))
        }
        if cause == .chooseMachine { return stay(.choose(machine)) }
        // Access also refuses a row that arrived without a mark. No change of trust is implied.
        let reason: AccessError = cause == .trustWithdrawn && machine.mark == nil ? .trust(.refreshRequired) : cause
        end(.failed(reason, machine: machine.name, wasOpen: wasOpen, approving: approving, asking: asking, terminal: filesCause == nil))
    }

    /// Access asks from its own tasks. Everything reaches the window on the main actor, in order.
    private struct Window: AccessUI {
        let scene: UUID
        let news: AsyncStream<News>.Continuation

        /// Waits for the tap or for Access to cancel, and for nothing else. A window that left, or no
        /// longer exists, has cancelled its login: Access then asks the next window.
        func confirm(_ key: HostKey, for machine: MachineID, attempt: AttemptID) async -> Bool {
            let question = Question(machine: machine.name, key: key)
            let (taps, reply) = AsyncStream<Bool>.makeStream()
            news.yield(.question(question, reply: reply))
            for await trusted in taps { return trusted }
            news.yield(.withdrawn(question.id))
            return false
        }
        /// This window opens a Session. The question about a Seed belongs to the list.
        func confirmSeed(_ prompt: SeedPrompt, attempt: AttemptID) async -> Bool { false }
        func approval(_ url: ApprovalURL, attempt: AttemptID) { news.yield(.approval(url)) }
        func progress(_ stage: AccessStage, attempt: AttemptID) { news.yield(.stage(stage)) }
    }
}

// A file visit owns its own instance, using the same questions and Approval
// pages. FileBrowser owns the login task, the authenticated link and its end.
extension ConnectionWindow {
    /// One presentation slot. A new identity warning replaces metadata in this
    /// same sheet, even before the browser has observed the end of the link.
    func presentedSheet(files: FilesModel?) -> Sheet? {
        sheet ?? files?.details.map(Sheet.details)
    }

    func fileLogin(_ machine: Machine, attempt: UUID, approval: @escaping @Sendable () async -> Void)
        -> (ui: any AccessUI, finish: @MainActor () async -> Void) {
        leave()
        self.machine = machine
        current = attempt
        let (news, sink) = AsyncStream<News>.makeStream()
        let watching = Task { [weak self] in
            for await item in news {
                guard let self, current == attempt else { return }
                heed(item, attempt)
                if case .approval = item { await approval() }
            }
        }
        return (Window(scene: scene, news: sink), {
            sink.finish()
            await watching.value
        })
    }

    func isCurrent(_ attempt: UUID) -> Bool { current == attempt }

    func restoreFilesNotice() {
        guard let machine else { return }
        filesCause = .chooseMachine
        end(.choose(machine))
    }

    func filesOpened(_ attempt: UUID) {
        guard current == attempt else { return }
        wait(for: nil)
        approval = nil
        closePage()
        phase = .filesOpen
    }

    func filesEnded(_ cause: AccessError, attempt: UUID, wasOpen: Bool) {
        guard current == attempt else { return }
        filesCause = cause
        finished(cause, wasOpen: wasOpen, unsaved: false, attempt)
    }
}
