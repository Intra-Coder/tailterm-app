import Foundation
import Machines
import Testing

struct ReviewTests {
    @Test func automaticCannotDowngradeReplacement() async throws {
        let store = TrustStore(storage: TrustMemory())
        try await store.publish([desk: [a]])
        try await store.publish([desk: [b]])
        try await store.publish([desk: [c]], from: other)
        #expect(try await store.snapshot().alerts[desk] == .replacement(first))
        await #expect(throws: TrustError.stale) {
            try await store.requestSeedConfirmation(store.open(desk), key: a) { _ in true }
        }
        let choice = try await store.requestReplacement(store.open(desk)) {
            $0.seed == first && $0.proposed == [b.display]
        }
        try await store.replaceIdentity(choice)
        try await store.check(desk, b)
    }

    @Test func delayedAnswerCannotRestoreRetiredKey() async throws {
        let store = TrustStore(storage: TrustMemory())
        try await store.publish([desk: [a, b], other: [a]])
        let ticket = try await store.ticket()
        let old = try await DiscoveryCandidate(status([desk: [a, b]]), from: first, ticket: ticket)
        try await store.publish([desk: [b, c]], from: other)
        let expected = try await store.snapshot()
        await #expect(throws: TrustError.stale) { try await store.commit(old, ticket: ticket) }
        #expect(try await store.snapshot() == expected)
        await #expect(throws: TrustError.mismatch(a.display)) { try await store.check(desk, a) }
        try await store.check(desk, c)
    }

    @Test func failedAutomaticWriteCanRecoverWithoutRestart() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        _ = try await store.ticket(other)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) {
            try await store.publish([first: [b], mac: [a]], from: other)
        }
        memory.failWrites = false
        await #expect(throws: TrustError.blocked) { try await store.check(first, a) }
        await #expect(throws: TrustError.stale) {
            try await store.requestSeedConfirmation(store.open(first), key: b) { _ in true }
        }
        let consent = try await store.requestSeedConfirmation(store.open(first), key: a) { $0.key == a.display }
        try await store.confirmSeed(consent)
        _ = try await store.ticket()
        try await store.publish([mac: [a]], from: other)
        try await store.check(mac, a)
        await #expect(throws: TrustError.mismatch(b.display)) { try await store.ticket(first, b) }
    }

    @Test(arguments: [true, false])
    func writeFailureIsNotAnImpostorWarning(previouslyPublished: Bool) async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        let affected = MachineID(fullSeeds[0])!
        let healthy = MachineID(fullSeeds[1])!
        _ = try await store.ticket(healthy)
        if previouslyPublished { try await store.publish([affected: [a, b]], from: healthy) }
        let calls = Memory<[String]>()
        let list = Stores.full().list { item in
            try calls.save((calls.load() ?? []) + [item.name])
            let id = MachineID(item.name)!
            if id == affected && memory.failWrites { return nil } // Offline on the first attempt.
            let ticket = try await store.ticket(id, id == affected ? c : a)
            let json = status(id == healthy ? [affected: [b, c]] : [desk: [a]])
            try await store.commit(DiscoveryCandidate(json, from: id, ticket: ticket), ticket: ticket)
            return json
        }

        memory.failWrites = true
        await list.refresh()
        #expect(await list.state.phase == .failed(.trust(.writeFailed), hasCache: false))
        #expect(await list.state.seedIssues.map(\.name) == [healthy.name])
        #expect(await list.state.changedSeeds.isEmpty)
        #expect(try calls.load() == [affected.name, healthy.name])
        memory.failWrites = false
        await #expect(throws: TrustError.blocked) { try await store.check(affected, b) }
        await #expect(throws: TrustError.refreshRequired) { try await store.ticket(affected, c) }

        try calls.save([])
        await list.refresh()
        let recovered = await list.state
        #expect(try calls.load() == [affected.name, healthy.name])
        #expect(recovered.phase == .ready)
        #expect(recovered.source?.seed == healthy.name)
        #expect(recovered.seedIssues.map(\.name) == [affected.name])
        #expect(recovered.seedIssues.map(\.cause) == [.refreshRequired])
        #expect(recovered.changedSeeds.isEmpty)
        #expect(try await store.snapshot().needsRefresh.isEmpty)
        await #expect(throws: TrustError.mismatch(a.display)) { try await store.check(affected, a) }

        try calls.save([])
        await list.refresh()
        #expect(try calls.load() == [affected.name])
        #expect(await list.state.source?.seed == affected.name)
        #expect(await list.state.seedIssues.isEmpty)
    }

    @Test func anotherWindowCanReviewCommittedPublication() async throws {
        let store = TrustStore(storage: TrustMemory())
        try await store.publish([desk: [a]])
        let scene = UUID()
        let ticket = try await store.verifySeed(store.open(first, scene), key: a) { _ in false }
        let answer = try await DiscoveryCandidate(status([desk: [b]]), from: first, ticket: ticket)
        try await store.commit(answer, ticket: ticket)
        await store.close(scene: scene)
        let next = UUID()
        let choice = try await store.requestReplacement(store.open(desk, next)) { $0.scene == next }
        try await store.replaceIdentity(choice)
        try await store.check(desk, b)
    }

    @Test func establishedContinuitySurvivesLastTouchedKeyRotation() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([other: [a]])
        try await store.publish([first: [a, b]], from: other)
        try await store.publish([first: [b, c]], from: other)
        let restored = TrustStore(storage: memory)
        _ = try await restored.verifySeed(restored.open(other), key: a) { _ in
            Issue.record("first contact repeated"); return false
        }
        _ = try await restored.verifySeed(restored.open(first), key: c) { _ in false }
        await #expect(throws: TrustError.mismatch(a.display)) { try await restored.ticket() }
    }

    @Test func publicationPersistsSourceAndDate() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        let ticket = try await store.ticket()
        let time = memory.now
        let candidate = try await DiscoveryCandidate(status([desk: [a]]), from: first, ticket: ticket)
        try await store.commit(candidate, ticket: ticket)
        let saved = try await TrustStore(storage: memory).snapshot()
        #expect(saved.source?.seed == first.name)
        #expect(saved.source?.answeredAt == time)
    }

    @Test func automaticCannotReleaseFailedEstablishedRotation() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a, b]])
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([desk: [b, c]]) }
        memory.failWrites = false
        try await store.publish([desk: [a, b]], from: other)
        await #expect(throws: TrustError.blocked) { try await store.check(desk, a) }
        try await store.publish([desk: [b, c]])
        try await store.check(desk, c)
    }

    @Test func malformedEstablishedReportCannotBeDismissedAsAutomatic() async throws {
        let store = TrustStore(storage: TrustMemory())
        try await store.publish([desk: [a]])
        try await store.publish([:], bad: [desk])
        await #expect(throws: TrustError.stale) {
            try await store.requestSeedConfirmation(store.open(desk), key: a) { _ in true }
        }
        try await store.publish([desk: [a]])
        try await store.check(desk, a)
    }
}

extension ReviewTests {
    @Test func unusualNamesCannotSuppressUnrelatedRotation() async throws {
        let store = TrustStore(storage: TrustMemory())
        try await store.publish([desk: [a, b]])
        let line = "ssh-ed25519 " + Data(c.bytes).base64EncodedString()
        let common = "ssh-ed25519 " + Data(a.bytes).base64EncodedString()
        let json = """
            {"Self":{},"Peer":{
                "1":{"DNSName":"desk.lab.ts.net.","OS":"linux","sshHostKeys":["\(common)","\(line)"]},
                "2":{"DNSName":"1234.lab.ts.net.","OS":"linux","sshHostKeys":["\(line)"]},
                "3":{"DNSName":"shared.lab.ts.net.","OS":"linux","sshHostKeys":["\(line)"]},
                "4":{"DNSName":"shared.other.ts.net.","OS":"linux","sshHostKeys":["\(common)"]}
            }}
            """
        let ticket = try await store.ticket()
        let candidate = try await DiscoveryCandidate(json, from: first, ticket: ticket)
        try await store.commit(candidate, ticket: ticket)
        #expect(try await store.snapshot().machines.map(\.id)
            == [id("1234.lab.ts.net"), id("desk.lab.ts.net"), id("shared.lab.ts.net"), id("shared.other.ts.net")])
        #expect(try await store.snapshot().pins[id("shared.lab.ts.net")]?.keys.map(\.self) == [c])
        #expect(try await store.snapshot().pins[id("shared.other.ts.net")]?.keys.map(\.self) == [a])
        #expect(try await store.snapshot().pins[id("1234.lab.ts.net")]?.keys.map(\.self) == [c])
        try await store.check(desk, c)
        await #expect(throws: TrustError.mismatch(b.display)) { try await store.check(desk, b) }
    }
}

extension ReviewTests {
    @Test func discoveryRetainsIndividualCauses() async throws {
        let list = Stores().list { seed in
            if seed.name == defaultSeeds[0] { throw TrustError.mismatch(a.display) }
            if seed.name == defaultSeeds[1] { throw TrustError.blocked }
            throw TrustError.writeFailed
        }
        await list.refresh()
        let result = await list.state
        #expect(result.changedSeeds == [defaultSeeds[0]])
        #expect(result.seedIssues.map(\.name) == defaultSeeds)
        #expect(result.seedIssues.map(\.cause) == [.mismatch(a.display), .blocked, .writeFailed])
        #expect(result.phase == .failed(.trust(.writeFailed), hasCache: false))
    }
}

extension ReviewTests {
    @Test func unrelatedAnswerCannotConsumeInitialRetry() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        _ = try await store.ticket(other)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([desk: [a]], from: other) }
        memory.failWrites = false
        try await store.publish([desk: [b]], from: other)
        try await store.publish([desk: [a]], from: mac)
        #expect(try await store.snapshot().pins[desk] == nil)
        await #expect(throws: TrustError.blocked) { try await store.check(desk, a) }
        try await store.publish([desk: [a]], from: other)
        try await store.check(desk, a)
        await #expect(throws: TrustError.mismatch(b.display)) { try await store.check(desk, b) }
    }

    @Test func secondFailedConflictStillAllowsIndependentRecovery() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        _ = try await store.ticket(mac)
        try await store.publish([first: [b]], from: other)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([first: [c]], from: mac) }
        memory.failWrites = false
        let consent = try await store.requestSeedConfirmation(store.open(first), key: a) { $0.key == a.display }
        try await store.confirmSeed(consent)
        _ = try await store.ticket()
    }
}
