import Foundation
import Machines

/// The only way to log in to a Machine. Session, File browser, Remote screen and the Seed
/// query all come through here, each with a connection of its own.
public protocol Access: Sendable {
    /// Asks a Seed for the list. Returns only after Machines saved the answer.
    /// `retry` is for the owner's explicit choice to try again after refusing a first Seed.
    func status(_ seed: Seed, retry: Bool, ui: any AccessUI) async throws(AccessError) -> TrustSnapshot

    /// Cancelling the task ends the attempt in any phase. The caller closes the link.
    func connect(_ target: Target, purpose: LoginPurpose, ui: any AccessUI)
        async throws(AccessError) -> AuthenticatedLink
}

/// The window that started an attempt. Questions are asked here and nowhere else.
///
/// When its task is cancelled a question is over: dismiss it, and any answer is ignored.
/// `approval` and `progress` must not wait for anything. A slow one never delays the login. They are
/// called in order, on a thread that is neither the main one nor one of the tasks.
public protocol AccessUI: SearchWindow {
    /// A new UUID for each time a window opens, never the scene's persistent identifier.
    var scene: UUID { get }

    /// First contact with a Machine, for a Session or the File browser. Only an explicit tap is true.
    func confirm(_ key: HostKey, for machine: MachineID, attempt: AttemptID) async -> Bool

    /// The first Seed. Only an explicit tap is true.
    func confirmSeed(_ prompt: SeedPrompt, attempt: AttemptID) async -> Bool

    /// The login is held until the owner approves it. A later URL replaces the one shown.
    /// It ends when the call that started the attempt returns.
    func approval(_ url: ApprovalURL, attempt: AttemptID)

    func progress(_ stage: AccessStage, attempt: AttemptID)
}

public enum AccessStage: Sendable, Equatable {
    case reaching, checkingIdentity, loggingIn
    /// Another window is already asking about this very key. Its answer serves this attempt too.
    case decidingElsewhere(scene: UUID)
}

public struct AttemptID: Sendable, Hashable {
    private let id = UUID()
    package init() {}
}

public enum AccessError: Error, Equatable {
    case outsideTailnet, vpnOff, unreachable
    case trust(TrustError)
    /// The owner refused the key, or nobody answered in time.
    case declined, unanswered
    /// Another key than the trusted one, before the login or during the connection. The key is
    /// absent only if it could not be read.
    case hostKeyMismatch(HostKey?)
    /// The trust was reset, removed or replaced while the login was under way. Trying again
    /// follows the current rules.
    case trustWithdrawn
    /// These two end an open connection. Nothing else that happens to the trust does.
    case machineRemoved, identityReplaced
    /// Only the app says this: its list has another Machine that may be the one asked for. Nothing was dialled.
    case chooseMachine
    /// Remote screen only. The owner confirms the identity outside the visit.
    case identityRequired(IdentityGap)
    case loginRefused, policyDenied, unknownLoginUser
    /// Nobody said which user to log in as. The name was not looked up and nothing was dialled.
    case missingLoginUser
    case approvalDenied, approvalExpired
    case dropped, cancelled
    case channelRefused, sftpUnavailable
    /// The Machine ended this channel, or the operation on it failed. The link is still up.
    case channelEnded
    /// The link was opened for something else. Nothing was sent.
    case wrongPurpose
}

public enum IdentityGap: Sendable, Equatable { case missing, automaticOnly }

public enum ForwardError: Error, Equatable {
    case forwardingDenied, portRefused, targetConnectFailed, unsupported
    /// Includes a drop. Each fact has one form.
    case access(AccessError)
}

public enum LinkEnd: Sendable, Equatable { case closed, failed(AccessError) }

/// What the login asks while it is under way. One instance per attempt.
public protocol LoginChecks: Sendable {
    /// Returns if the key is trusted. Nothing is sent to authenticate before that. `over` says what
    /// ended the login, if anything did, also when only the transport knows. It never waits: ask it
    /// right before each effect, with no suspension between the two.
    func verify(_ presented: HostKeyBlob, over: @escaping @Sendable () -> AccessError?) async throws(AccessError)
    /// Text from the Machine, in order. Returns at once.
    func banner(_ raw: [UInt8])
}

/// One login over the transport. Only this module can build its result.
public protocol SSHAdapter: Sendable {
    func login(_ peer: TailnetPeer, user: String, purpose: LoginPurpose, algorithms: HostAlgorithms,
               checks: any LoginChecks) async throws(AccessError) -> AuthenticatedLink
}

// An error reaches logs by accident. It never carries a fingerprint there.
extension AccessError: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        case .outsideTailnet: "outsideTailnet"
        case .vpnOff: "vpnOff"
        case .unreachable: "unreachable"
        case .trust(.mismatch): "trust(mismatch)"
        case .trust(let error): "trust(\(error))"
        case .declined: "declined"
        case .unanswered: "unanswered"
        case .hostKeyMismatch: "hostKeyMismatch"
        case .trustWithdrawn: "trustWithdrawn"
        case .machineRemoved: "machineRemoved"
        case .identityReplaced: "identityReplaced"
        case .chooseMachine: "chooseMachine"
        case .identityRequired(let gap): "identityRequired(\(gap))"
        case .loginRefused: "loginRefused"
        case .policyDenied: "policyDenied"
        case .unknownLoginUser: "unknownLoginUser"
        case .missingLoginUser: "missingLoginUser"
        case .approvalDenied: "approvalDenied"
        case .approvalExpired: "approvalExpired"
        case .dropped: "dropped"
        case .cancelled: "cancelled"
        case .channelRefused: "channelRefused"
        case .sftpUnavailable: "sftpUnavailable"
        case .channelEnded: "channelEnded"
        case .wrongPurpose: "wrongPurpose"
        }
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
