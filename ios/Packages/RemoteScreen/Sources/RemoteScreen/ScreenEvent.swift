internal import Foundation

public enum ScreenEnd: Error, Equatable {
    case unsupportedVersion, unauthenticatedRefused, unsupportedAuthentication, authenticationFailed
    case protocolError, unsupportedEncoding(Int32)
    case identityReplaced, machineRemoved
    case closedByOwner, cancelled, background, hostKeyMismatch, routeLost, timeout, unreachable, dropped, inputOverflow

    public var canRetry: Bool {
        switch self {
        case .closedByOwner, .authenticationFailed, .background, .routeLost, .timeout, .unreachable, .dropped, .inputOverflow: true
        default: false
        }
    }
}

public enum ScreenEvent: Sendable, Equatable {
    case passwordRequired
    case connected(width: Int, height: Int)
    case frame(ScreenFrame)
    case closed(ScreenEnd)
}

/// Causes that can be reported by the already-open channel.
enum LinkLoss: Sendable {
    case routeLost, hostKeyMismatch, timeout, cancelled, identityReplaced, machineRemoved

    var reason: ScreenEnd {
        switch self {
        case .routeLost: .routeLost
        case .hostKeyMismatch: .hostKeyMismatch
        case .timeout: .timeout
        case .cancelled: .cancelled
        case .identityReplaced: .identityReplaced
        case .machineRemoved: .machineRemoved
        }
    }
}

/// A snapshot never changes its pixels. Ending the attempt releases the visible snapshot.
/// The view must also drop any image or array it has copied out of this object.
public final class ScreenFrame: @unchecked Sendable, Equatable {
    public let width: Int
    public let height: Int
    private let lock = NSLock()
    private var storage: [UInt32]?
    public var pixels: [UInt32]? { lock.withLock { storage } }

    init(width: Int, height: Int, pixels: [UInt32]) {
        self.width = width
        self.height = height
        storage = pixels
    }

    func discard() { lock.withLock { storage = nil } }

    public static func == (lhs: ScreenFrame, rhs: ScreenFrame) -> Bool {
        lhs === rhs || (lhs.width == rhs.width && lhs.height == rhs.height && lhs.pixels == rhs.pixels)
    }
}
