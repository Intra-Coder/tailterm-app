import Access
import Foundation
import Machines
import Observation

/// The one connection of a window, until Session brings tabs. Leaving its page ends it.
@Observable @MainActor
final class ConnectionWindow {
    enum Phase: Equatable {
        /// This build has no Access: the real state of Release.
        case unavailable
        case connecting, open
        case ended(ConnectionEnding)
    }

    enum Sheet: Identifiable, Equatable {
        case question(Question), mismatch(Mismatch), approval(Page)
        var id: UUID {
            switch self {
            case .question(let value): value.id
            case .mismatch(let value): value.id
            case .approval(let value): value.id
            }
        }
    }
    struct Question: Equatable { var id = UUID(); let machine: String; let key: HostKey }
    struct Mismatch: Equatable { let id = UUID(); let machine: Machine; let key: HostKey?; let wasOpen: Bool }
    struct Page: Equatable { let id = UUID(); let url: URL }

    /// A new one for each window, as Access asks.
    let scene = UUID()
    private(set) var machine: Machine?
    private(set) var phase = Phase.connecting
    /// Set while the login waits for the owner's approval.
    private(set) var approval: ApprovalURL?
    private(set) var pageFailed = false
    /// The window that asks about the identity this one waits for. It changes if that window leaves.
    private(set) var elsewhere: UUID?
    private(set) var showFailed = false
    private(set) var sheet: Sheet?

    private var current: UUID?
    private var task: Task<Void, Never>?
    private var link: AuthenticatedLink?
    /// Takes the tap on the question in `sheet`. Nothing else ever answers.
    private var reply: AsyncStream<Bool>.Continuation?
    /// The question was shown and got no tap, even if Access took it back.
    private var unanswered = false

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

    /// A window that goes away takes its connection with it. A question that waits holds no window,
    /// or this would never run.
    isolated deinit { task?.cancel() }

    /// `trust` only tells whether an identity is saved. Without it, nothing says that one is not.
    func connect(_ machine: Machine, user: String, access: (any Access)?, trust: TrustStore? = nil) {
        leave()
        self.machine = machine
        guard let access else {
            phase = .unavailable
            return
        }
        guard let id = machine.id else {
            return end(.failed(.outsideTailnet, machine: machine.name))
        }
        phase = .connecting
        let attempt = UUID()
        current = attempt
        let target = Target(machine: id, loginUser: user, reportedAddresses: machine.tailnetAddresses, mark: machine.mark)
        let (news, sink) = AsyncStream<News>.makeStream()
        let window = Window(scene: scene, news: sink)
        let watching = Task { [weak self] in
            for await item in news { self?.heed(item, attempt) }
        }
        task = Task { [weak self] in
            var link: AuthenticatedLink?
            var failure: AccessError?
            do throws(AccessError) { link = try await access.connect(target, purpose: .session, ui: window) }
            catch { failure = error }
            sink.finish()
            await watching.value
            if let link {
                self?.opened(link, attempt)
                switch await link.end() {
                case .failed(let error): failure = error
                case .closed: failure = nil
                case nil: await link.close()
                }
            }
            // A list or another window may have saved it while this one asked.
            let unsaved = failure == .dropped && link == nil ? await Self.hasNoIdentity(id, in: trust) : false
            self?.finished(failure, wasOpen: link != nil, unsaved: unsaved, attempt)
        }
    }

    private static func hasNoIdentity(_ id: MachineID, in trust: TrustStore?) async -> Bool {
        switch await trust?.state() {
        case .absent: true
        case .present(let snapshot): snapshot.pins[id] == nil
        case .unavailableNow, .corrupt, nil: false
        }
    }

    /// With the login user as the options have it now. A Machine that left the list is not connected to.
    func retry(in machines: [Machine], user: (Machine) -> String, access: (any Access)?, trust: TrustStore? = nil) {
        guard let machine else { return }
        if let listed = machines.first(where: { $0.name == machine.name }) {
            return connect(listed, user: user(listed), access: access, trust: trust)
        }
        leave()
        self.machine = machine
        end(.failed(.machineRemoved, machine: machine.name))
    }

    /// Leaves the page: whatever is under way ends, and nothing about it is shown. It answers no
    /// question: a refusal would count for every window that waits for the same key.
    func leave() {
        current = nil
        task?.cancel()
        task = nil
        link = nil
        reply = nil
        unanswered = false
        approval = nil
        pageFailed = false
        wait(for: nil)
        sheet = nil
        machine = nil
        phase = .connecting
    }

    func disconnect() {
        guard let link else { return }
        Task { await link.close() }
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

    private func opened(_ link: AuthenticatedLink, _ attempt: UUID) {
        guard attempt == current else { return }
        self.link = link
        approval = nil
        wait(for: nil)
        closePage()
        phase = .open
    }

    private func finished(_ failure: AccessError?, wasOpen: Bool, unsaved: Bool, _ attempt: UUID) {
        guard attempt == current, let machine else { return }
        let approving = approval != nil
        // The question was open here, or in the window that this one waits for.
        let asking: ConnectionEnding.Asking? = (unanswered || elsewhere != nil) && unsaved ? .session : nil
        // Access has already given up on a question that is still here.
        closeQuestion()
        wait(for: nil)
        link = nil
        approval = nil
        pageFailed = false
        closePage()
        guard let failure else { return end(.disconnected(machine.name)) }
        end(.failed(failure, machine: machine.name, wasOpen: wasOpen, approving: approving, asking: asking))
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
