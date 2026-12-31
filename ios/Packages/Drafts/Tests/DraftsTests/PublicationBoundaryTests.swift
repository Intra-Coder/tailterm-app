@_spi(RemotePublication) @testable import Drafts
import Foundation
@testable import Machines
import Testing

@Test func reservationIsDurableBeforeTheFirstByte() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let opening = try await store.load(lab.x, path: path)
    let visitor = MachineStanding(lab.x)
    lab.disk.refuseWrite.withLock { $0 = true }

    await #expect(throws: DraftError.storage) {
        try await store.reservePublication(edit(), path: path, destination: target, host: host,
                                           visitor: visitor, generation: opening.generation)
    }
    #expect(try await store.pending(lab.x).pending.isEmpty)
    lab.disk.refuseWrite.withLock { $0 = false }
    let reservation = try await store.reservePublication(edit(), path: path, destination: target, host: host,
                                                          visitor: visitor, generation: opening.generation)
    let saved = try #require(try await lab.restart().load(lab.x, path: path).draft)
    #expect(saved.edit.fileBytes == edit().fileBytes)
    #expect(saved.pending?.temporary == reservation.temporary)
    #expect(saved.pending?.publishing == false)
}

@Test func unconfirmedSendSurvivesProcessAndConfirmationFailure() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let visitor = MachineStanding(lab.x)
    let opening = try await store.load(lab.x, path: path)
    let submitted = edit()
    let expected = try #require(submitted.contentVersion)
    let reservation = try await store.reservePublication(submitted, path: path, destination: target, host: host,
                                                          visitor: visitor, generation: opening.generation)
    let marked = try await store.markPublication(reservation, host: host, visitor: visitor)
    await #expect(throws: DraftError.stale) {
        try await store.confirmPublication(reservation, result: .notSent, path: path,
                                           destination: target, host: host, visitor: visitor)
    }

    lab.disk.refuseDelete.withLock { $0 = true }
    await #expect(throws: DraftError.storage) {
        try await store.confirmPublication(marked, result: .published(expected), path: path,
                                           destination: target, host: host, visitor: visitor)
    }
    let reopened = lab.restart()
    let copy = try #require(try await reopened.load(lab.x, path: path).draft)
    #expect(copy.edit.fileBytes == submitted.fileBytes)
    #expect(copy.pending?.publishing == true)
    #expect(copy.pending?.temporary == reservation.temporary)
    #expect(try await reopened.pending(lab.x).pending.count == 1)
}

@Test func confirmationMatchesDestinationIdentityAndSentBytesAndRetainsLaterText() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let visitor = MachineStanding(lab.x)
    let opening = try await store.load(lab.x, path: path)
    let expected = try #require(edit().contentVersion)
    let reservation = try await store.reservePublication(edit(), path: path, destination: target, host: host,
                                                          visitor: visitor, generation: opening.generation)
    let marked = try await store.markPublication(reservation, host: host, visitor: visitor)
    try await store.confirmPublication(marked, result: .rejected, path: path,
                                       destination: target, host: host, visitor: visitor)
    let retry = try await store.reservePublication(edit(), path: path, destination: target, host: host,
                                                   visitor: visitor, generation: opening.generation)
    let sent = try await store.markPublication(retry, host: host, visitor: visitor)
    await #expect(throws: DraftError.stale) {
        try await store.confirmPublication(marked, result: .published(expected), path: path,
                                           destination: target, host: host, visitor: visitor)
    }
    let newer = edit(2, "Texto posterior")
    _ = try await store.store(newer, generation: opening.generation)

    await #expect(throws: DraftError.stale) {
        try await store.confirmPublication(sent, result: .published(expected), path: other,
                                           destination: target, host: host, visitor: visitor)
    }
    await #expect(throws: DraftError.stale) {
        try await store.confirmPublication(sent, result: .published(expected), path: path,
                                           destination: alias, host: host, visitor: visitor)
    }
    await #expect(throws: DraftError.stale) {
        try await store.confirmPublication(sent, result: .published(expected), path: path,
                                           destination: target, host: host, visitor: MachineStanding(lab.y))
    }
    await #expect(throws: DraftError.stale) {
        try await store.confirmPublication(sent, result: .published(base), path: path,
                                           destination: target, host: host, visitor: visitor)
    }

    try await store.confirmPublication(sent, result: .published(expected), path: path,
                                       destination: target, host: host, visitor: visitor)
    let kept = try #require(try await store.load(lab.x, path: path).draft)
    #expect(kept.edit.fileBytes == newer.fileBytes)
    #expect(kept.edit.base == expected)
    #expect(kept.pending == nil)
}

@Test func aSecondOpeningInvalidatesTheFirstWindowsConfirmation() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let visitor = MachineStanding(lab.x)
    let opening = try await store.load(lab.x, path: path)
    let expected = try #require(edit().contentVersion)
    let reservation = try await store.reservePublication(edit(), path: path, destination: target, host: host,
                                                          visitor: visitor, generation: opening.generation)
    let marked = try await store.markPublication(reservation, host: host, visitor: visitor)
    let anotherWindow = Lab.scope(lab.x.machine.name, epoch: lab.x.epoch.persistentID)
    let second = try await store.load(anotherWindow, path: path)
    let ref = try #require(second.draft?.pending)
    await #expect(throws: DraftError.stale) {
        try await store.reservePublication(checking: ref, scope: lab.x, path: path, destination: target,
                                           host: host, visitor: visitor)
    }
    let verification = try await store.reservePublication(checking: ref, scope: anotherWindow, path: path, destination: target,
                                                           host: host, visitor: visitor)

    await #expect(throws: DraftError.stale) {
        try await store.confirmPublication(marked, result: .published(expected), path: path,
                                           destination: target, host: host, visitor: visitor)
    }
    _ = try await store.load(lab.x, path: path)
    await #expect(throws: DraftError.stale) {
        try await store.confirmPublication(verification, result: .verified(expected), path: path,
                                           destination: target, host: host, visitor: visitor)
    }
    #expect(try await store.pending(lab.x).pending == [ref])
}

@Test func existingMarkedRecordCanBeVerifiedWithoutAFormatChange() async throws {
    let lab = try await Lab()
    let old = lab.restart()
    let visitor = MachineStanding(lab.x)
    let opening = try await old.load(lab.x, path: path)
    let expected = try #require(edit().contentVersion)
    let original = try await old.beginSave(edit(), destination: target, host: host,
                                          sentHash: expected.sha256, generation: opening.generation)
    try await old.markPublishing(original, generation: opening.generation)
    let reopened = lab.restart()
    let copy = try #require(try await reopened.load(lab.x, path: path).draft)
    #expect(copy.edit.fileBytes == edit().fileBytes)
    let ref = try #require(copy.pending)
    let verification = try await reopened.reservePublication(checking: ref, scope: lab.x, path: path, destination: target,
                                                              host: host, visitor: visitor)
    try await reopened.confirmPublication(verification, result: .verified(expected), path: path,
                                          destination: target, host: host, visitor: visitor)
    #expect(try await reopened.load(lab.x, path: path).draft == nil)
}
