import Access
import FileBrowser
import Foundation
import Machines

/// A new question and a new consumer for every attempt. No callback from
/// the previous attempt can replace the next one's approval or ending.
@MainActor
final class FilesLogin {
    let window = ConnectionWindow()
    var recentList: MachineList?
    private var location: ConnectionIdentity
    private var opening: UUID?
    private weak var visit: SFTPVisit?
    private let content: FilesContent?
    private var removalObserver: TrustObservation?
    private let access: any Access
    private let user: @MainActor (Machine) -> String
    /// Recheck the list and options whenever there is no explicit address choice.
    private let reopening: @MainActor (Machine) async -> Reopening

    init(machine: Machine, access: any Access, user: @escaping @MainActor (Machine) -> String = { $0.loginUser },
         reopening: @escaping @MainActor (Machine) async -> Reopening = { .open($0) }, trust: TrustStore? = nil, content: FilesContent? = nil) {
        location = ConnectionIdentity(machine)
        self.access = access
        self.user = user
        self.content = content
        content?.identityChanged = { [weak self] in await self?.invalidateIdentity() }
        self.reopening = reopening
        removalObserver = trust?.observe { [weak self] event in
            guard case .removed(let id) = event else { return }
            Task { @MainActor in
                guard let self, self.location.opened.id == id else { return }
                await self.visit?.removed()
            }
        }
    }

    isolated deinit { removalObserver?.cancel() }

    private func invalidateIdentity() async {
        await visit?.invalidateIdentity()
    }

    private func notifyInvalidIdentity(_ cause: AccessError) async {
        if cause.openVisitEnd == .identityMismatch || cause.openVisitEnd == .machineRemoved {
            await content?.invalidateIdentity()
        }
    }

    func follow(_ rows: [Machine]) { location.follow(rows) }

    func isFor(_ row: Machine) -> Bool { location.matches(row) }

    func open(address: Machine? = nil, report: @escaping @Sendable (VisitWait?) async -> Void) async -> Result<any RemoteFiles, VisitEnd> {
        let attempt = UUID()
        // Only the first attempt belongs to the tap. Access checks the mark of that exact row.
        let chosen = opening == nil && location.opened.id?.isAddress == true && location.opened.mark != nil
        let first = opening == nil
        opening = attempt
        let answer: Reopening
        if let address { answer = .open(address) }
        else { answer = chosen ? .open(location.opened) : await reopening(location.machine) }
        guard !Task.isCancelled, opening == attempt else { return .failure(.cancelled) }
        func refuse(_ cause: AccessError) async -> Result<any RemoteFiles, VisitEnd> {
            await window.fileLogin(location.machine, attempt: attempt) {}.finish()
            window.filesEnded(cause, attempt: attempt, wasOpen: false)
            await notifyInvalidIdentity(cause)
            return .failure(cause.visitEnd)
        }
        switch answer {
        case .open(let now):
            if first, address == nil, now.mark != location.opened.mark { return await refuse(.chooseMachine) }
            location = ConnectionIdentity(now)
        case .choose: return await refuse(.chooseMachine)
        case .removed: return await refuse(.machineRemoved)
        }
        let machine = location.opened
        guard let target = Target(machine, user: user(machine)) else { return await refuse(.outsideTailnet) }
        let login = window.fileLogin(machine, attempt: attempt) { await report(.approval) }
        let link: AuthenticatedLink
        do {
            link = try await access.connect(target, purpose: .files, ui: login.ui)
        } catch {
            await login.finish()
            let approving = window.approval != nil
            window.filesEnded(error, attempt: attempt, wasOpen: false)
            await notifyInvalidIdentity(error)
            return .failure(error == .dropped && !approving ? .unreachable : error.visitEnd)
        }
        await login.finish()
        guard !Task.isCancelled, opening == attempt, window.isCurrent(attempt) else {
            await link.close()
            return .failure(.cancelled)
        }
        window.filesOpened(attempt)
        await report(nil)
        do throws(AccessError) {
            guard !Task.isCancelled, opening == attempt, window.isCurrent(attempt) else { throw .cancelled }
            let channels = try await link.openFiles()
            guard !Task.isCancelled, opening == attempt, window.isCurrent(attempt) else {
                await channels.close()
                return .failure(.cancelled)
            }
            let remote = SFTPVisit(channels) { [weak window, weak content] cause in
                await window?.filesEnded(cause, attempt: attempt, wasOpen: true)
                await content?.ended(channels, reason: cause.openVisitEnd)
            }
            if let content, !(await content.install(channels)) {
                if Task.isCancelled || opening != attempt {
                    await remote.close()
                    return .failure(.cancelled)
                }
                await remote.invalidateIdentity(channels.link.key.display)
                return .failure(.identityMismatch)
            }
            guard !Task.isCancelled, opening == attempt else {
                await remote.close()
                return .failure(.cancelled)
            }
            visit = remote
            await recentList?.opened(machine)
            return .success(remote)
        } catch {
            await link.close()
            window.filesEnded(error, attempt: attempt, wasOpen: true)
            await notifyInvalidIdentity(error)
            return .failure(error.visitEnd)
        }
    }
}

@MainActor
struct FilePresentation {
    let login: FilesLogin
    let model: FilesModel

    init?(_ machine: Machine, services: MachineServices) {
        guard machine.mark != nil, let access = services.access,
              let target = Target(machine, user: services.user(machine)) else { return nil }
        let content = services.sample ? nil : FilesContent(trust: services.trust, device: services.files.device, scene: UUID())
        let login = FilesLogin(machine: machine, access: access, user: services.user, reopening: services.reopening,
                               trust: services.trust, content: content)
        login.recentList = services.list
        self.login = login
        model = FilesModel(target: target, content: content, onChoice: { login.window.restoreFilesNotice() }) { _, report in
            await login.open(report: report)
        }
    }

    func reopen(_ row: Machine) {
        model.reopen { [login] _, report in await login.open(address: row, report: report) }
    }

    func isFor(_ machine: Machine) -> Bool {
        login.isFor(machine)
    }

    func canResume(on row: Machine) -> Bool {
        guard isFor(row) else { return false }
        switch model.state.phase {
        case .closed, .ended(.chooseMachine), .ended(.machineRemoved): return false
        case .ended: return row.id?.isAddress != true
        default: return true
        }
    }

    /// The row of the Machine that this visit has open, which a reconnection may have updated.
    var row: String { login.window.machine?.rowID ?? model.target.machine.name }
}

extension Target {
    init?(_ machine: Machine, user: String) {
        guard let id = machine.id else { return nil }
        self.init(machine: id, loginUser: user, reportedAddresses: machine.tailnetAddresses, mark: machine.mark)
    }
}
