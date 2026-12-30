import Foundation

public enum RecordCondition: Equatable, Sendable { case intact, unavailableNow, damaged }

public struct ResetQuestion: Equatable, Sendable {
    public let scope: ResetScope
    public let manual: RecordCondition
    public let drafts: RecordCondition
}

public protocol DraftStatusProviding: Sendable {
    var draftStatus: RecordCondition { get }
}

/// Opaque evidence for one encrypted original. It is never a replacement grant.
public struct ManualDamage: Error, Equatable, CustomStringConvertible {
    private let identity: Data
    public init(identity: Data) { self.identity = identity }
    public var description: String { "ManualDamage" }
}

public protocol RecoverableNames: MachineStore<[String]> {
    func replace(_ evidence: ManualDamage, with name: String) throws
    func synchronizeManual() throws
}

extension MachineStore where Value == [String] {
    var condition: RecordCondition {
        do { _ = try load(); return .intact }
        catch is ManualDamage { return .damaged }
        catch { return .unavailableNow }
    }
}

extension TrustStore {
    func checkManualReplacement() throws {
        _ = try read()
    }

    func replaceManual(_ damage: ManualDamage, name: String, id: MachineID) throws {
        try checkManualReplacement()
        guard let names = manual as? any RecoverableNames else { throw StorageFailure.load }
        do { _ = try names.load(); throw TrustError.stale }
        catch let current as ManualDamage {
            guard current == damage else { throw TrustError.stale }
        }
        try typed.change { turn in
            do { try registrations.register([id]) }
            catch TrustError.published { throw StorageFailure.save }
            turn.additions[name, default: 0] += 1
            do { try names.replace(damage, with: name) }
            catch DurableFile.Failure.published {
                turn.unfinished = [name]
                throw DurableFile.Failure.published
            }
            turn.unfinished = []
        }
    }
}
