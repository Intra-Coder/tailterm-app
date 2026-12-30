import Foundation
import Machines
import Testing

/// Reuse with an isolated, disposable platform container. The factory must
/// reopen the same installation, never an object retaining its old snapshot.
enum TrustAdapterContract {
    enum Fixture { case missing, inaccessible, damaged, differentDamage, valid, failNextWrite, failDirectorySync, missingMarker, lostKey, foreign, tampered }
    static func verify(
        sample: Data, emptyRecord: Data, prepare: (Fixture) throws -> Void, reopen: () throws -> any TrustStorage
    ) throws {
        try prepare(.missing)
        let empty = try reopen().read()
        #expect(!empty.marker && empty.record == .missing)
        try prepare(.inaccessible)
        let inaccessible = try reopen()
        #expect(throws: (any Error).self) { try inaccessible.read() }
        for fault in [Fixture.missingMarker, .lostKey, .foreign, .tampered] {
            try prepare(fault)
            let invalid = try reopen().read()
            #expect(invalid.record == .damaged)
        }
        try prepare(.damaged)
        let broken = try reopen().read()
        #expect(broken.record == .damaged)
        #expect(try reopen().read().contentIdentity == broken.contentIdentity)
        try prepare(.differentDamage)
        let other = try reopen().read()
        #expect(other.record == .damaged)
        #expect(other.contentIdentity != broken.contentIdentity)
        try reopen().replace(emptyRecord)
        #expect(try reopen().read().record == .verified(emptyRecord))
        try prepare(.valid)
        let store = try reopen()
        let original = try store.read()
        #expect(original.marker && original.matchesInstallation && original.integrityKey)
        try store.replace(sample)
        let replaced = try reopen().read()
        #expect(replaced.marker && replaced.integrityKey && replaced.matchesInstallation)
        #expect(replaced.record == .verified(sample))
        try prepare(.failNextWrite)
        let failing = try reopen()
        #expect(throws: (any Error).self) { try failing.replace(emptyRecord) }
        #expect(try reopen().read() == replaced)
        try prepare(.failDirectorySync)
        let published = try reopen()
        #expect(throws: DurableFile.Failure.published) { try published.replace(emptyRecord) }
        #expect(try reopen().read().record == .verified(emptyRecord))
        try published.synchronize()
        #expect(try reopen().read().record == .verified(emptyRecord))
    }
}
