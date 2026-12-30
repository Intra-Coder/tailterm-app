import Access
import Machines
import Observation
import PrivateRoute
import RemoteControl
import RemoteScreen
import SwiftUI
import Synchronization

struct RemoteScreenSource: Sendable {
    let connect: @Sendable (
        RouteAttempt, any AccessUI, @escaping @Sendable () -> Void
    ) async throws(RouteError) -> VerifiedLink

    #if DEBUG
    init(failure: RouteError) {
        connect = { _, _, _ throws(RouteError) in throw failure }
    }
    #endif

    init(route: PrivateRoute) {
        connect = { attempt, window, changed throws(RouteError) in
            try await route.connect(attempt, ui: window, changed: changed) { _, _ in changed() }
        }
    }
}

struct RemoteScreenActions {
    let back: @MainActor () -> Void
    let openSession: @MainActor () -> Void
    let openTailscale: @MainActor () -> Void
    let vpn: @MainActor () -> VPNRoute
    let identity: @MainActor () async -> RemoteIdentity?
}

struct RemoteIdentity {
    enum Result { case confirmed, changed, failed }
    let keys: [HostKey]
    // Bound by the caller to this exact set and this window. A tap spends the authorization.
    let confirm: @MainActor () async -> Result
}

private final class RemotePasswordSubmission: Sendable {
    private let secret: Mutex<SecretBuffer?>

    init(_ units: inout [UInt16]) { secret = Mutex(SecretBuffer(&units)) }

    func send(to screen: RemoteScreen) async {
        if let password = secret.withLock({ $0.take() }) { await screen.submit(password) }
    }

    func discard() { secret.withLock { $0 = nil } }
}

private struct RemoteAccessWindow: AccessUI {
    let scene = UUID()
    let show: @Sendable (ApprovalURL) -> Void

    func confirm(_ key: HostKey, for machine: MachineID, attempt: AttemptID) async -> Bool { false }
    func confirmSeed(_ prompt: SeedPrompt, attempt: AttemptID) async -> Bool { false }
    func approval(_ url: ApprovalURL, attempt: AttemptID) { show(url) }
    func progress(_ stage: AccessStage, attempt: AttemptID) {}
}

@Observable @MainActor
final class RemoteScreenScene: CustomReflectable, CustomStringConvertible, CustomDebugStringConvertible {
    enum Stage: Equatable { case port, opening, approval, verifying, password, firstFrame, live, ended, leaving }
    enum Exit { case cancel, disconnect, back, background }

    private final class Attempt {
        let route: RouteAttempt
        var hasLink = false
        var screen: RemoteScreen?
        var control: ControlAttempt?
        var approval: ApprovalURL?
        var askedPassword = false
        var hasFrame = false
        var awayDuringApproval = false
        var awaitingReply = false
        var awaitingPasswordAfterAbsence = false
        var exit: Exit?

        init(_ route: RouteAttempt) { self.route = route }
    }

    struct Page: Identifiable {
        let id = UUID()
        let url: URL
    }

    let machine: Machine
    let actions: RemoteScreenActions
    private let source: RemoteScreenSource
    private var port = PortPreference()
    private var current: Attempt?
    private var task: Task<Void, Never>?
    private var probe: Task<Void, Never>?
    private var passwordSubmission: RemotePasswordSubmission?
    private var identityTask: Task<Void, Never>?
    private var queued = false
    private var phase = ScenePhase.active

    private(set) var stage = Stage.port
    private(set) var ending: RemoteScreenEnding?
    private(set) var frame: ScreenFrame?
    private(set) var control: ControlAttempt?
    private(set) var unreliableInput = false
    private(set) var unsentText = ""
    var password = ""
    var keyboard = false
    var editingPort = false
    var page: Page?
    var pageFailed = false
    var identity: RemoteIdentity?
    var identityResult: RemoteIdentity.Result?
    var waitingForIdentity = false
    var presentation = UUID()

    var portNumber: Int { port.value }
    var connectingAgain: Bool { queued }
    var covered: Bool { phase != .active }
    var live: Bool { stage == .live && !covered }
    var approvalAddress: String? { current?.approval?.text }
    var name: String { machine.name }
    nonisolated var description: String { "<private>" }
    nonisolated var debugDescription: String { description }
    nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }

    init(machine: Machine, source: RemoteScreenSource, actions: RemoteScreenActions) {
        self.machine = machine
        self.source = source
        self.actions = actions
    }

    isolated deinit { closeWindow() }

    func applyPort(_ value: String) -> Bool {
        let change = port.apply(value)
        guard change != .invalid else { return false }
        if stage == .port { start() }
        else if change == .changed { reconnect() }
        return true
    }

    func reconnect() {
        guard stage == .ended, let ending, ending.retry || ending.changePort, phase == .active else { return }
        unsentText = ""
        if task != nil { queued = true }
        else { start() }
    }

    private func start() {
        guard task == nil, phase == .active, let port = RemotePort(String(port.value)) else { return }
        let attempt = Attempt(RouteAttempt(machine, port: port))
        current = attempt
        stage = .opening
        ending = nil
        frame = nil
        control = nil
        pageFailed = false
        unreliableInput = false
        unsentText = ""
        queued = false
        presentation = UUID()
        let route = attempt.route
        let connect = source.connect
        let window = RemoteAccessWindow { [weak self] url in
            Task { @MainActor in
                guard let self, let attempt = self.current, attempt.route === route, attempt.exit == nil,
                      self.stage != .ended, route.approval == .pending else { return }
                attempt.approval = url
                self.pageFailed = false
                self.refresh(attempt)
                if self.phase == .active { self.openApproval() }
            }
        }

        task = Task { [weak self] in
            let link: VerifiedLink
            do throws(RouteError) {
                link = try await connect(route, window) { [weak self] in
                    Task { @MainActor in
                        guard let self, let attempt = self.current, attempt.route === route else { return }
                        if self.stage == .ended, let mismatch = self.severeEnding(attempt), mismatch.closeOnly {
                            self.finish(attempt, mismatch, keepControl: false)
                        } else if route.failure == nil {
                            self.refresh(attempt)
                        }
                    }
                }
            } catch {
                self?.routeEnded(route, error)
                self?.released(route)
                return
            }
            guard self?.takeLink(route) == true else {
                await link.close()
                self?.routeEnded(route, route.failure ?? .access(.cancelled))
                self?.released(route)
                return
            }
            guard let screen = await RemoteScreen.open(link) else {
                self?.routeEnded(route, .alreadyUsed)
                self?.released(route)
                return
            }
            if self?.attach(screen, route) != true {
                if self?.current?.exit == .background { await screen.background() }
                else { await screen.close() }
            }
            while let event = await screen.next() {
                self?.receive(event, route)
                if case .closed = event { break }
            }
            await screen.close()
            await link.waitForRelease()
            // A key check already in progress may have finished during SSH release.
            self?.released(route)
        }
    }

    private func takeLink(_ route: RouteAttempt) -> Bool {
        guard let current, current.route === route, current.exit == nil, stage != .ended else { return false }
        current.hasLink = true
        return true
    }

    private func attach(_ screen: RemoteScreen, _ route: RouteAttempt) -> Bool {
        guard let current, current.route === route, current.exit == nil, stage != .ended else { return false }
        current.screen = screen
        refresh(current)
        return true
    }

    private func receive(_ event: ScreenEvent, _ route: RouteAttempt) {
        guard let attempt = current, attempt.route === route else { return }
        if case .closed(let reason) = event {
            let end = screenEnding(reason, attempt: attempt)
            finish(attempt, end, keepControl: false)
            return
        }
        guard attempt.exit == nil, stage != .ended, stage != .leaving else { return }
        switch event {
        case .passwordRequired:
            password = ""
            attempt.askedPassword = true
            attempt.awaitingPasswordAfterAbsence = false
            refresh(attempt)
        case .connected:
            stage = .firstFrame
        case .frame(let snapshot):
            guard let screen = attempt.screen else { return }
            if let control {
                control.handle(.frame(width: snapshot.width, height: snapshot.height))
            } else if let viewport = Viewport(frameWidth: snapshot.width, frameHeight: snapshot.height, width: 1, height: 1) {
                let input = ControlAttempt(screen: screen, viewport: viewport)
                attempt.control = input
                control = input
                if phase != .active { input.handle(.inactive) }
            }
            attempt.hasFrame = true
            frame = snapshot
            stage = .live
        case .closed: break
        }
    }

    private func released(_ route: RouteAttempt) {
        guard let attempt = current, attempt.route === route else { return }
        if let severe = severeEnding(attempt), severe.closeOnly {
            finish(attempt, severe, keepControl: false)
        }
        task = nil
        current = nil
        if queued && phase == .active && stage == .ended && (ending?.retry == true || ending?.changePort == true) { start() }
        else { queued = false }
    }

    func submit() {
        guard stage == .password, phase == .active, !password.isEmpty, let screen = current?.screen else { return }
        var units = Array(password.utf16)
        password = ""
        let submission = RemotePasswordSubmission(&units)
        passwordSubmission = submission
        stage = .firstFrame
        Task { [weak self] in
            await submission.send(to: screen)
            if self?.passwordSubmission === submission { self?.passwordSubmission = nil }
        }
    }

    func cancel() {
        if stage == .port {
            ending = ownerEnding(.cancel)
            stage = .ended
        } else {
            stop(.cancel)
        }
    }
    func disconnect() { stop(.disconnect) }

    func leave() {
        closeWindow()
        actions.back()
    }

    func closeWindow() {
        queued = false
        identityTask?.cancel()
        clearSurface()
        stop(.back)
        stage = .leaving
        unsentText = ""
        identity = nil
    }

    private func stop(_ exit: Exit) {
        guard let attempt = current else { return }
        guard attempt.exit == nil, stage != .ended else { return }
        attempt.exit = exit
        let finishReason = severeEnding(attempt) ?? ownerEnding(exit)
        if exit == .back { stage = .leaving }
        if let input = attempt.control {
            input.handle(exit == .background ? .background : .leave)
        } else if let screen = attempt.screen {
            Task {
                if exit == .background { await screen.background() }
                else { await screen.close() }
            }
        } else if !attempt.hasLink {
            task?.cancel()
        }
        finish(attempt, finishReason, keepControl: true)
    }

    private func clearSurface() {
        password = ""
        passwordSubmission?.discard()
        passwordSubmission = nil
        frame = nil
        control = nil
        keyboard = false
        editingPort = false
        page = nil
        probe?.cancel()
        probe = nil
    }

    private func finish(_ attempt: Attempt, _ reason: RemoteScreenEnding, keepControl: Bool) {
        if let input = attempt.control {
            if !keepControl { input.handle(.closed) }
            let recovered = input.takeRecoveredText()
            if stage != .leaving {
                unreliableInput = input.lastInputMayNotHaveReachedMachine
                if !recovered.isEmpty { unsentText = recovered }
            }
        }
        if reason.closeOnly || ending?.closeOnly == true { unsentText = "" }
        attempt.control = nil
        guard stage != .leaving, ending == nil || reason.closeOnly && ending?.closeOnly != true else { return }
        clearSurface()
        if reason.securityStop {
            identityTask?.cancel()
            identityTask = nil
            identity = nil
        }
        ending = reason
        stage = .ended
    }

    func phaseChanged(_ next: ScenePhase) {
        guard phase != next else { return }
        phase = next
        switch next {
        case .inactive:
            password = ""
            control?.handle(.inactive)
        case .background:
            queued = false
            password = ""
            if let attempt = current, stage != .ended, attempt.exit == nil {
                if attempt.route.approval == .pending {
                    if let failure = attempt.route.failure {
                        finish(attempt, routeEnding(failure, attempt: attempt), keepControl: false)
                    } else {
                        attempt.awayDuringApproval = true
                    }
                } else {
                    stop(.background)
                }
            }
        case .active:
            control?.handle(.active)
            if let attempt = current, attempt.awayDuringApproval, stage != .ended {
                if let failure = attempt.route.failure {
                    finish(attempt, routeEnding(failure, attempt: attempt), keepControl: false)
                } else {
                    // While pending, the same page stays open. This comparison uses only local state.
                    if attempt.route.approval == .pending { attempt.awayDuringApproval = false }
                    refresh(attempt)
                }
            }
        @unknown default: break
        }
    }

    private func refresh(_ attempt: Attempt) {
        guard attempt.exit == nil, stage != .ended, stage != .leaving,
              !attempt.hasFrame, stage != .firstFrame else { return }
        switch attempt.route.approval {
        case .pending:
            stage = .approval
        case .accepted where attempt.awayDuringApproval && phase != .background:
            attempt.awaitingReply = true
            attempt.awaitingPasswordAfterAbsence = !attempt.askedPassword
            stage = .verifying
            page = nil
            checkLife(attempt)
        case .accepted, .none:
            if phase == .background && attempt.awayDuringApproval { return }
            page = nil
            stage = attempt.askedPassword ? .password : .opening
        }
    }

    private func checkLife(_ attempt: Attempt) {
        let route = attempt.route
        guard phase == .active, route.canProbe, probe == nil else { return }
        probe = Task { [weak self] in
            do throws(AccessError) {
                try await route.probe()
                guard !Task.isCancelled, let self, let attempt = self.current, attempt.route === route,
                      self.stage == .verifying, attempt.exit == nil else { return }
                self.probe = nil
                attempt.awayDuringApproval = false
                attempt.awaitingReply = false
                self.refresh(attempt)
            } catch {
                guard !Task.isCancelled, let self, let attempt = self.current, attempt.route === route,
                      self.stage == .verifying, attempt.exit == nil else { return }
                self.probe = nil
                // The SSH cause is on record before probe returns. Stop the same attempt if
                // the transport failed the inquiry without an end of its own.
                self.stopAfterProbe(attempt, route.failure ?? .access(error))
            }
        }
    }

    private func stopAfterProbe(_ attempt: Attempt, _ failure: RouteError) {
        finish(attempt, routeEnding(failure, attempt: attempt), keepControl: false)
        if let screen = attempt.screen { Task { await screen.close() } }
        else { task?.cancel() }
    }

    func openApproval() {
        guard stage == .approval, current?.route.approval == .pending, current?.route.failure == nil,
              let url = current?.approval?.url else { return }
        page = Page(url: url)
    }

    func closeApproval(_ id: UUID, failed: Bool) {
        guard page?.id == id else { return }
        page = nil
        if failed { pageFailed = true }
    }

    func configureIdentity() {
        guard stage == .ended, ending?.identity == true, identityTask == nil else { return }
        identityResult = nil
        waitingForIdentity = true
        let load = actions.identity
        identityTask = Task { [weak self] in
            let identity = await load()
            guard !Task.isCancelled, let self else { return }
            self.identityTask = nil
            self.waitingForIdentity = false
            self.identity = identity
            if identity == nil { self.identityResult = .changed }
        }
    }

    func confirmIdentity() {
        guard let identity, identityTask == nil, phase == .active else { return }
        self.identity = nil
        let confirm = identity.confirm
        identityTask = Task { [weak self] in
            let result = await confirm()
            guard !Task.isCancelled, let self else { return }
            self.identityTask = nil
            self.identityResult = result
        }
    }

    fileprivate func routeEnded(_ route: RouteAttempt, _ error: RouteError) {
        guard let attempt = current, attempt.route === route else { return }
        finish(attempt, severeEnding(attempt) ?? routeEnding(error, attempt: attempt), keepControl: false)
    }

    private func severeEnding(_ attempt: Attempt) -> RemoteScreenEnding? {
        RemoteScreenEnding.security(attempt.route.failure, machine: name, hadFrame: attempt.hasFrame)
    }

    private func routeEnding(_ reason: RouteError, attempt: Attempt) -> RemoteScreenEnding {
        if let severe = severeEnding(attempt) { return severe }
        if isBackgroundEnd(reason, attempt) { return ownerEnding(.background) }
        return .route(reason, machine: name, port: attempt.route.port.number, approving: attempt.route.approval == .pending)
    }

    private func screenEnding(_ reason: ScreenEnd, attempt: Attempt) -> RemoteScreenEnding {
        if let severe = severeEnding(attempt) { return severe }
        if reason == .routeLost || reason == .dropped || reason == .unreachable {
            let loss = attempt.route.failure ?? .access(.dropped)
            if isBackgroundEnd(loss, attempt) { return ownerEnding(.background) }
            if reason == .routeLost, case .absent = actions.vpn() {
                return .vpn
            }
        }
        if reason == .timeout && (attempt.awaitingPasswordAfterAbsence || attempt.awayDuringApproval && !attempt.askedPassword) {
            return ownerEnding(.background)
        }
        return .screen(reason, machine: name, port: attempt.route.port.number, askedPassword: attempt.askedPassword)
    }

    private func isBackgroundEnd(_ error: RouteError, _ attempt: Attempt) -> Bool {
        switch error {
        case .access(.dropped), .access(.unreachable), .access(.vpnOff):
            return attempt.route.approval == .accepted && (attempt.awayDuringApproval || attempt.awaitingReply)
        case .timeout:
            return attempt.route.approval == .accepted && (!attempt.askedPassword && attempt.awayDuringApproval ||
                                                            attempt.awaitingPasswordAfterAbsence)
        default: return false
        }
    }

    private func ownerEnding(_ exit: Exit) -> RemoteScreenEnding {
        switch exit {
        case .cancel: .init("Conexão cancelada", "A Tela remota de \(name) não foi aberta.", retry: true)
        case .disconnect: .init("Desconectado", "Você encerrou a Tela remota de \(name).", retry: true)
        case .background: .init("Tela remota encerrada", "A Tela remota de \(name) foi encerrada quando o app foi para segundo plano.", retry: true)
        case .back: .init("Tela remota encerrada")
        }
    }
}
