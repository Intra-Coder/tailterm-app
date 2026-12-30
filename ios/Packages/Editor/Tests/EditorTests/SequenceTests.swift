import Editor
import Foundation
import Testing
@testable import Drafts

private enum Outcome: CaseIterable {
    case published, refused, verified, abandoned, coincident

    var failure: SaveFailure? {
        switch self {
        case .published: nil
        case .refused: .permission
        case .verified, .abandoned, .coincident: .unknown
        }
    }
}

// Try every path through this small sequence. The expected version is tracked
// independently of the Editor and the fake accepts any base, exposing bad sends.
@Test func shortPublicationSequences() async throws {
    var cases: [@Sendable () async throws -> Void] = []
    for throughAlias in [false, true] {
        for drop in [false, true] {
            cases.append { try await cleanAbandonSequence(throughAlias: throughAlias, drop: drop) }
        }
    }
    for restart in [false, true] {
        for thirdParty in [false, true] {
            for action in Restoration.allCases {
                cases.append { try await restoreSequence(action, restart: restart, changeAgain: thirdParty) }
            }
            for tick in TickInterval.allCases {
                cases.append { try await journalSequence(tick, restart: restart, restored: thirdParty, published: true) }
                if !thirdParty {
                    cases.append { try await journalSequence(tick, restart: restart, restored: false, published: false) }
                }
            }
        }
    }
    for outcome in Outcome.allCases {
        for reopen in [false, true] {
            for editAgain in [false, true] {
                for drop in [false, true] {
                    for thirdParty in [false, true] {
                        cases.append { try await sequence(outcome, reopen, editAgain, drop, thirdParty) }
                    }
                }
            }
        }
    }
    // They share nothing. Side by side, each one waits less for the other tests.
    let all = cases
    try await withThrowingTaskGroup(of: Void.self) { group in
        for lane in 0..<8 {
            group.addTask { for index in stride(from: lane, to: all.count, by: 8) { try await all[index]() } }
        }
        try await group.waitForAll()
    }
}

private func sequence(_ outcome: Outcome, _ reopen: Bool, _ editAgain: Bool,
                      _ drop: Bool, _ thirdParty: Bool) async throws {
    let lab = try await Lab()
    var editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(outcome.failure)
    await editor.save()
    #expect(await lab.machine.saves.map(\.edit.base) == [version("original\n")])
    if outcome == .published {
        #expect(await editor.state.status == .saved)
        #expect(try await lab.draft() == nil)
    }
    if editAgain { await editor.type("later") }
    if reopen {
        await editor.endVisit()
        editor = try await lab.open()
    }
    let previous: String
    let tag: UInt8
    switch outcome {
    case .refused: (previous, tag) = ("original\n", 1)
    case .published, .verified: (previous, tag) = ("sent\n", 2)
    case .abandoned, .coincident:
        (previous, tag) = editAgain ? ("later\n", 4) : ("sent\n", 2)
    }
    let expected = version(previous, tag)
    if outcome.failure == .unknown {
        let ref = try #require(try await lab.visit.inventory().pending.first)
        let result: SaveEvidence.Result = outcome == .verified ? .published(expected) : .rejected
        try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: result))
    }
    if drop {
        await lab.machine.reading(Data(), error: .dropped)
        await editor.check(abandoning: outcome == .abandoned)
        if outcome.failure == .unknown {
            #expect(await !editor.state.canSave)
            #expect(await !editor.state.canSaveAndClose)
        }
    }
    await lab.machine.reading(Data(previous.utf8), tag: tag)
    await editor.check(abandoning: !drop && outcome == .abandoned)
    let reconciled = await editor.state
    #expect(reconciled.prompt == nil)
    if editAgain { #expect(reconciled.text == "later") }
    let matches = previous == (editAgain ? "later\n" : "sent\n")
    #expect((reconciled.status == .clean) == matches)
    if matches { #expect(try await lab.draft() == nil) }
    await editor.type("final")
    if reconciled.status == .clean {
        // The first write after a clean comparison exposes the adopted base.
        await editor.inactive()
        #expect(try await lab.draft()?.edit.base == expected)
    }
    await lab.machine.saving(publishAs: 3)
    if thirdParty {
        await lab.machine.reading(Data("third\n".utf8), tag: 6)
        await editor.retryDraft()
        await editor.save()
        #expect(await editor.state.prompt == .conflict)
        #expect(await lab.machine.saves.count == 1)
        #expect(try await lab.draft()?.edit.base == expected)
    } else {
        await editor.save()
        #expect(await lab.machine.saves.map(\.edit.base) == [version("original\n"), expected])
        #expect(await lab.machine.saves.last?.edit.text == "final")
        #expect(await lab.machine.content == Data("final\n".utf8))
        #expect(await editor.state.status == .saved)
        #expect(try await lab.draft() == nil)
    }
    await editor.endVisit()
}
