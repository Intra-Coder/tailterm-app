import Foundation

/// One synchronous read of the complete installation evidence. A failed
/// read throws. Only authenticated content may be returned as verified.
public struct TrustContainer: Sendable, Equatable {
    public enum Record: Sendable, Equatable {
        case missing, damaged, verified(Data)
    }
    public let marker: Bool
    public let record: Record
    public let integrityKey: Bool
    public let matchesInstallation: Bool
    /// Stable identity of the complete evidence, including unreadable-format
    /// bytes. Must change whenever the damaged content changes. Never log it.
    public let contentIdentity: Data

    public init(marker: Bool, record: Record, integrityKey: Bool, matchesInstallation: Bool, contentIdentity: Data) {
        self.marker = marker
        self.record = record
        self.integrityKey = integrityKey
        self.matchesInstallation = matchesInstallation
        self.contentIdentity = contentIdentity
    }

    var hasTrace: Bool { marker || record != .missing }

    var state: TrustState {
        guard hasTrace else { return .absent }
        guard marker, integrityKey, matchesInstallation, case .verified(let bytes) = record,
              let snapshot = try? JSONDecoder().decode(TrustWire.self, from: bytes).restore() else { return .corrupt }
        return .present(snapshot)
    }
}

/// The platform owns authenticated storage. Replacing the complete record
/// returns only after durable commit. After rename, any further error must be DurableFile.Failure.published.
/// Throw TrustError.stale, with nothing changed, if the evidence is not the one of the last read.
public protocol TrustStorage: AnyObject, Sendable {
    func read() throws -> TrustContainer
    func discardOrphan() throws
    func replace(_ value: Data) throws
    /// Retry the directory barrier only. Never repeat the original replacement.
    func synchronize() throws
    var now: Date { get }
    var instant: ContinuousClock.Instant { get }
}

public extension TrustStorage {
    // Older adapters cannot safely resolve an ambiguous commit.
    func synchronize() throws { throw StorageFailure.save }
    var now: Date { Date() }
    var instant: ContinuousClock.Instant { .now }
}

/// Dedicated installation-local envelope for the independent epoch ledger.
/// nil means authenticated damage or proved loss. A transient failure must throw.
public protocol RegistrationProtection: Sendable {
    func sealRegistrations(_ bytes: Data) throws -> Data
    func openRegistrations(_ bytes: Data) throws -> Data?
}
