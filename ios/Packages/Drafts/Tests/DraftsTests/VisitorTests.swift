import Foundation
@testable import Machines
import Synchronization
import Testing
@testable import Drafts

private func key(_ byte: UInt8) -> HostKeyBlob {
    HostKeyBlob([0,0,0,11] + Array("ssh-ed25519".utf8) + [0,0,0,32] + Array(repeating: byte, count: 32))!
}
private let k = key(21), l = key(22), z = key(23)

/// An uncertain save of `lab.x`, sent to node n1 (or an unknown one) under the key k.
private func publish(_ lab: Lab, node: String? = "n1") async throws -> PendingRef {
    let store = lab.restart()
    let visitor = MachineStanding(lab.x, node: node, keys: [k])
    let g = try await store.put(lab.x)
    let ref = try await store.beginSave(edit(), destination: target, host: k, sentHash: sent.sha256, to: visitor, generation: g)
    try await store.markPublishing(ref, to: visitor, generation: g)
    return try #require(try await store.pending(lab.x).pending.first)
}

extension DraftStore {
    fileprivate func save(_ visitor: MachineStanding, file: Data = path, destination: Data = target) throws -> PendingRef {
        let scope = DraftScope(machine: visitor.machine, epoch: visitor.epoch)
        let g = try load(scope, path: file).generation
        return try beginSave(edit(9), destination: destination, host: #require(visitor.keys.first), sentHash: sent.sha256,
                             to: visitor, generation: g)
    }

    /// Verify, see the file and choose, in a visit to `visitor`.
    fileprivate func choose(_ visitor: MachineStanding, file: Data = path, destination: Data = target,
                            outcome: PreviousVerification.Outcome = .verified) throws {
        let found = try #require(try blocking(visitor, path: file, destination: destination).first)
        let proof = PreviousVerification(copy: found.reference, visitor: visitor, path: file, destination: destination,
                                         attempt: found.attempt, outcome: outcome)
        try finishPrevious(proof, choice: RecordedChoice(verification: proof))
    }
}

private func roster(_ standings: [MachineStanding], listed: Set<MachineID>? = []) -> MachineRoster {
    MachineRoster(standings: Dictionary(uniqueKeysWithValues: standings.map { ($0.machine, $0) }), listed: listed)
}

@Suite struct VisitorTests {
    /// Who the visited machine is: whether an uncertain save of x stops it, and why.
    @Test func recognizesByNameThenByNodeThenByAnyKey() async throws {
        let known = try await Lab(), unknown = try await Lab()
        for (lab, node) in [(known, "n1"), (unknown, nil)] as [(Lab, String?)] {
            _ = try await publish(lab, node: node)
            let store = lab.restart()
            func stops(_ visitor: MachineStanding) async throws -> SaveRecognition? {
                let found = try await store.blocking(visitor, path: path, destination: target)
                #expect(found.allSatisfy { $0.machine == lab.x.machine && $0.temporary.starts(with: Data("/.tailterm-save-".utf8)) })
                if found.isEmpty {
                    try await store.finishNotSent(store.save(visitor))
                } else {
                    await #expect(throws: DraftError.pending) { try await store.save(visitor) }
                }
                return found.first?.recognition
            }
            let next = try await Lab.scope(name)
            #expect(try await stops(MachineStanding(next, node: "n2", keys: [z])) == .name)
            #expect(try await stops(MachineStanding(lab.y, node: "n1", keys: [z])) == (node == nil ? nil : .node))
            // The key negotiated now is another one. Any accepted key recognizes.
            #expect(try await stops(MachineStanding(lab.y, node: nil, keys: [l, k])) == .key)
            #expect(try await stops(MachineStanding(lab.y, node: "n2", keys: [k])) == (node == nil ? .key : nil))
            #expect(try await stops(MachineStanding(lab.y, node: nil, keys: [z])) == nil)
        }
    }

    @Test func theChoiceFreesOnlyWhereItWasMade() async throws {
        for (renamed, outcome) in [(true, .verified), (false, .abandonedAfterFailedCheck)] as [(Bool, PreviousVerification.Outcome)] {
            let lab = try await Lab()
            let ref = try await publish(lab)
            // B took the name of A, or A has another name now.
            let next = try await Lab.scope(name)
            let b = renamed ? MachineStanding(lab.y, node: "n1", keys: [k]) : MachineStanding(next, node: "n2", keys: [z])
            let clone = MachineStanding(try await Lab.scope("clone"), node: nil, keys: [k])
            let store = lab.restart()
            #expect(try await store.blocking(b, path: alias, destination: target).map(\.concludes) == [false])
            // Verifying from there settles nothing about what A received.
            for result in [SaveEvidence.Result.published(sent), .rejected] {
                await #expect(throws: DraftError.stale) {
                    try await store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: result, visitor: b))
                }
            }
            try await store.choose(b, file: alias, outcome: outcome)
            let all = roster([b, clone])
            for store in [store, lab.restart()] {
                try await store.finishNotSent(store.save(b, file: alias))
                try await store.finishNotSent(store.save(b))
                await #expect(throws: DraftError.pending) { try await store.save(clone) }
                // The destination is what was seen. The same name leading elsewhere is another file.
                await #expect(throws: DraftError.pending) { try await store.save(b, destination: other) }
                let save = try #require(try await store.uncertainSaves(all).first)
                #expect(save.machine == lab.x.machine && save.temporary == ref.temporary)
                #expect(try await store.blocking(clone, path: path, destination: target).map(\.chosenIn) == [[b.machine]])
                #expect(save.chosenIn == [b.machine] && save.blockedIn == [clone.machine])
                let saved = try #require(try await store.savedDrafts(all).first { $0.machine == lab.x.machine && $0.phase == .uncertain })
                if saved.text != nil { try await store.discardSaved(saved, roster: { all }) { _ in true } }
            }
            // Another epoch of B starts blocked again.
            let later = MachineStanding(machine: b.machine, epoch: try await Lab.scope("later").epoch, node: b.node, keys: b.keys)
            await #expect(throws: DraftError.pending) { try await lab.restart().save(later) }
        }
    }

    /// One attempt, chosen in two places: the second choice adds to the first.
    @Test func aSecondChoiceKeepsTheFirst() async throws {
        let lab = try await Lab()
        _ = try await publish(lab)
        let one = MachineStanding(lab.y, node: "n1", keys: [k])
        let two = MachineStanding(try await Lab.scope("clone"), node: "n1", keys: [k])
        let store = lab.restart()
        try await store.choose(one)
        try await store.choose(two)
        for store in [store, lab.restart()] {
            #expect(try await store.uncertainSaves(roster([one, two])).first?.chosenIn == [one.machine, two.machine].sorted { $0.name < $1.name })
            for visitor in [one, two] { try await store.finishNotSent(store.save(visitor)) }
        }
    }

    @Test func theSameMachineConcludesAndAChangedKeyDoesNot() async throws {
        for (node, visitor, concludes) in [("n1", "n1", true), (nil, nil, false), ("n1", nil, false), (nil, "n1", false)] as [(String?, String?, Bool)] {
            let lab = try await Lab()
            let ref = try await publish(lab, node: node)
            // In the same epoch with another key.
            let now = MachineStanding(lab.x, node: visitor, keys: [l])
            let store = lab.restart()
            #expect(try await store.blocking(now, path: path, destination: target).map(\.concludes) == [concludes])
            let proof = SaveEvidence(attempt: ref, result: .rejected, visitor: now)
            if concludes {
                await #expect(throws: DraftError.stale) { try await store.choose(now) }
                try await store.finishSave(ref, evidence: proof)
                #expect(try await store.uncertainSaves(roster([now])).isEmpty)
                #expect(try await store.load(lab.x, path: path).draft?.edit == edit())
                continue
            }
            await #expect(throws: DraftError.stale) { try await store.finishSave(ref, evidence: proof) }
            // The text stays where it is and the attempt goes apart, also when it stops in between.
            lab.disk.refuseDelete.withLock { $0 = true }
            lab.disk.blockedRecord.withLock { $0 = ref.record }
            await #expect(throws: DraftError.storage) { try await store.choose(now) }
            await #expect(throws: DraftError.pending) { try await lab.restart().save(now) }
            lab.disk.refuseDelete.withLock { $0 = false }
            lab.disk.blockedRecord.withLock { $0 = nil }
            let again = lab.restart()
            try await again.choose(now)
            #expect(try lab.disk.snapshot().count == 2)
            let draft = try #require(try await again.load(lab.x, path: path).draft)
            #expect(draft.edit == edit() && draft.pending == nil)
            _ = try await again.save(now)
            let clone = MachineStanding(lab.y, node: nil, keys: [k])
            #expect(try await again.blocking(clone, path: path, destination: target).count == 1)
            #expect(try await again.savedDrafts(roster([now], listed: [now.machine])).map(\.phase) == [.uncertain])
        }
    }

    /// A clone took the name with the same key: nobody knows which of the two is there.
    @Test func aDisputedNodeNeverConcludes() async throws {
        let lab = try await Lab()
        let ref = try await publish(lab)
        var clone = MachineStanding(lab.x, node: nil, keys: [k])
        let store = lab.restart()
        #expect(try await store.blocking(clone, path: path, destination: target).map(\.concludes) == [true])
        clone.isDisputed = true
        #expect(try await store.blocking(clone, path: path, destination: target).map(\.concludes) == [false])
        await #expect(throws: DraftError.stale) {
            try await store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .rejected, visitor: clone))
        }
        try await store.choose(clone)
        // The one already decided here is still in the sheet that removes the Machine, and stays.
        let shown = try await store.inventory(Removal(testing: lab.x), roster: roster([clone]))
        #expect(shown.texts == 1 && shown.uncertain.map(\.temporary) == [ref.temporary])
        #expect(shown.uncertain.map(\.chosenIn) == [[lab.x.machine]])
        #expect(try await store.removeAll(shown) { _ in lab.x.epoch } == RemovalRemainder(uncertain: 1, unreadable: 0, unattributed: 0, otherEpochs: 0))
        // Finishing an interrupted removal, when the epoch is already gone, says the same.
        let again = try await store.inventory(Removal(testing: lab.x.machine, nil), roster: roster([]))
        #expect(again.uncertain.count == 1)
        #expect(try await store.removeAll(again) { _ in nil } == RemovalRemainder(uncertain: 1, unreadable: 0, unattributed: 0, otherEpochs: 0))
    }

    @Test func aVisitCannotSaveAsAnotherMachine() async throws {
        let lab = try await Lab(), store = lab.restart()
        let g = try await store.put(lab.x)
        let next = try await Lab.scope(name)
        for visitor in [MachineStanding(next, keys: [k]), MachineStanding(lab.y, keys: [k]), MachineStanding(lab.x, keys: [l])] {
            await #expect(throws: DraftError.stale) {
                try await store.beginSave(edit(), destination: target, host: k, sentHash: sent.sha256, to: visitor, generation: g)
            }
        }
        let own = MachineStanding(lab.x, keys: [k])
        let ref = try await store.beginSave(edit(), destination: target, host: k, sentHash: sent.sha256, to: own, generation: g)
        await #expect(throws: DraftError.stale) {
            try await store.markPublishing(ref, to: MachineStanding(lab.x, keys: [l]), generation: g)
        }
        // A save that happened elsewhere after the reservation still stops it.
        let c = MachineStanding(lab.y, node: nil, keys: [k])
        let other = try await store.put(lab.y, alias)
        let first = try await store.beginSave(edit(), destination: alias, host: k, sentHash: sent.sha256, to: c, generation: other)
        try await store.markPublishing(first, to: c, generation: other)
        #expect(try await store.blocking(MachineStanding(lab.x, node: nil, keys: [k]), path: path, destination: target).isEmpty)
        try await store.markPublishing(ref, to: own, generation: g)
    }

    @Test func draftsOfAnUnlistedMachineAreSaved() async throws {
        let lab = try await Lab(), store = lab.restart()
        _ = try await store.put(lab.x)
        let standing = MachineStanding(lab.x)
        #expect(try await store.savedDrafts(roster([standing], listed: [lab.x.machine])).isEmpty)
        // Unknown is not absent.
        #expect(try await store.savedDrafts(roster([standing], listed: nil)).isEmpty)
        let shown = try #require(try await store.savedDrafts(roster([standing])).first)
        #expect(shown.text == text && shown.machine == lab.x.machine)
        await #expect(throws: DraftError.unavailableNow) { try await store.savedDrafts(nil) }
        await #expect(throws: DraftError.unavailableNow) { try await store.uncertainSaves(nil) }
        // It came back to the list while the question was open.
        await #expect(throws: DraftError.stale) {
            try await store.discardSaved(shown, roster: { roster([standing], listed: [lab.x.machine]) }) { _ in true }
        }
        try await store.discardSaved(shown, roster: { roster([standing]) }) { _ in true }
        #expect(try lab.disk.snapshot().isEmpty)
    }
}

@Suite struct RemovalOfDraftsTests {
    @Test func removalErasesTextAndKeepsWhatMayHaveBeenSent() async throws {
        let lab = try await Lab(), store = lab.restart()
        let earlier = try await store.put(await Lab.scope(name), other)
        _ = try await store.put(lab.x, alias)
        let ref = try await publish(lab)
        let own = MachineStanding(lab.x, node: "n1", keys: [k])
        let all = roster([own, MachineStanding(lab.y, node: "n1", keys: [z])], listed: [lab.x.machine])
        #expect(await store.hasDrafts(lab.x.machine, lab.x.epoch) == true)
        #expect(await store.hasDrafts(lab.y.machine, lab.y.epoch) == false)
        let removal = Removal(testing: lab.x)
        await #expect(throws: DraftError.unavailableNow) { try await store.inventory(removal, roster: nil) }
        var shown = try await store.inventory(removal, roster: all)
        #expect(shown.texts == 2 && shown.unreadable == 0)
        #expect(shown.uncertain.map(\.temporary) == [ref.temporary])
        #expect(shown.uncertain.first?.blockedIn == [lab.y.machine, lab.x.machine].sorted { $0.name < $1.name })
        // Another draft since then: nothing is erased.
        let g = try await store.put(lab.x, other)
        let before = try lab.disk.snapshot()
        await #expect(throws: DraftError.stale) { try await store.removeAll(shown) { _ in lab.x.epoch } }
        #expect(try lab.disk.snapshot() == before)
        shown = try await store.inventory(removal, roster: all)
        // Another machine took the name since: these are saved drafts by now, and keep their text.
        let taken = try await Lab.scope(name)
        for epoch in [taken.epoch, nil] {
            await #expect(throws: DraftError.stale) { try await store.removeAll(shown) { _ in epoch } }
        }
        await #expect(throws: DraftError.unavailableNow) { try await store.removeAll(shown) { _ in throw StorageFailure.load } }
        // Nor does a count made with one of the two serve the other.
        await #expect(throws: DraftError.stale) { try await store.inventory(removal, roster: roster([MachineStanding(taken)])) }
        await #expect(throws: DraftError.stale) { try await store.inventory(Removal(testing: taken), roster: all) }
        #expect(try lab.disk.snapshot() == before)
        #expect(try await store.removeAll(shown) { _ in lab.x.epoch } == RemovalRemainder(uncertain: 1, unreadable: 0, unattributed: 0, otherEpochs: 1))
        await #expect(throws: DraftError.stale) { try await store.store(edit(2), generation: g) }
        try await store.store(edit(2), generation: earlier)
        // Added again: first contact, the same file is still blocked and the text is gone.
        let again = try await Lab.scope(name)
        let now = MachineStanding(again, node: nil, keys: [z])
        await #expect(throws: DraftError.pending) { try await lab.restart().save(now) }
        let left = try await lab.restart().savedDrafts(roster([now], listed: [again.machine]))
        #expect(left.map(\.text).filter { $0 == nil }.count == 1 && left.filter { $0.text == text }.count == 1)
        #expect(left.first { $0.phase == .uncertain }?.temporary == ref.temporary)
        #expect(try await store.inventory(Removal(testing: lab.x.machine, nil), roster: roster([])).texts == 0)
    }

    /// `.stale` means that nothing was erased. Whatever fails after the first erasure says otherwise.
    @Test func aRemovalThatStopsInTheMiddleIsAStorageFailure() async throws {
        let lab = try await Lab(), store = lab.restart()
        _ = try await store.put(lab.x, alias)
        let ref = try await publish(lab)
        let removal = Removal(testing: lab.x), all = roster([MachineStanding(lab.x, keys: [k])])
        let shown = try await store.inventory(removal, roster: all)
        lab.disk.blockedRecord.withLock { $0 = ref.record }
        await #expect(throws: DraftError.storage) { try await store.removeAll(shown) { _ in lab.x.epoch } }
        lab.disk.blockedRecord.withLock { $0 = nil }
        // Whatever was left is asked again, and removing finishes.
        let left = try await store.inventory(removal, roster: all)
        #expect((1...2).contains(left.texts))
        try await store.removeAll(left) { _ in lab.x.epoch }
        #expect(try await store.inventory(removal, roster: all).texts == 0)
        // Another machine takes the name after the first erasure: what is left keeps its text.
        for file in [alias, other] { _ = try await store.put(lab.x, file) }
        let two = try await store.inventory(removal, roster: all), asked = Mutex(0)
        await #expect(throws: DraftError.storage) {
            try await store.removeAll(two) { _ in asked.withLock { $0 += 1; return $0 > 1 ? nil : lab.x.epoch } }
        }
        #expect(try await store.inventory(removal, roster: all).texts >= two.texts - 1)
    }

    /// One record, and another machine takes the name while the folder is being read.
    @Test func aReplacementDuringTheReadingKeepsTheText() async throws {
        let lab = try await Lab(), replaced = Mutex(false), during = Mutex(false)
        let store = DraftStore(disk: lab.disk, installation: lab.installation) {
            if during.withLock({ $0 }) { replaced.withLock { $0 = true } }
            return lab.keys.withLock { $0 }
        }
        _ = try await store.put(lab.x)
        let shown = try await store.inventory(Removal(testing: lab.x), roster: roster([MachineStanding(lab.x, keys: [k])]))
        #expect(shown.texts == 1)
        during.withLock { $0 = true }
        let before = try lab.disk.snapshot()
        await #expect(throws: DraftError.stale) {
            try await store.removeAll(shown) { _ in replaced.withLock { $0 } ? nil : lab.x.epoch }
        }
        #expect(try lab.disk.snapshot() == before)
    }

    @Test func typingAfterAnInterruptedRemovalIsAnotherText() async throws {
        let lab = try await Lab(), store = lab.restart()
        let ref = try await publish(lab)
        try await store.removeAll(lab.x)
        // The epoch did not end. The erased text must not come back as if it continued the save.
        let open = try await store.load(lab.x, path: path)
        #expect(open.draft == nil)
        try await store.store(edit(1, "after"), generation: open.generation)
        let draft = try #require(try await lab.restart().load(lab.x, path: path).draft)
        #expect(draft.edit.text == "after" && draft.pending?.id == ref.id && draft.pending?.continuesPublication == false)
        // Verified without typing anything: the record ends.
        let erased = try await Lab()
        _ = try await publish(erased)
        let last = erased.restart()
        try await last.removeAll(erased.x)
        let g = try await last.load(erased.x, path: path).generation
        let pending = try #require(try await last.pending(erased.x).pending.first)
        try await last.finishSave(pending, evidence: SaveEvidence(attempt: pending, result: .published(sent)))
        #expect(try erased.disk.snapshot().isEmpty)
        try await last.store(edit(), generation: g)
    }

    /// Every record that stays is reported, whoever it is from.
    @Test(arguments: ["lost", "damaged", "newer"])
    func unreadableRecordsThatStayAreReported(_ kind: String) async throws {
        let lab = try await Lab(), store = lab.restart()
        let old = try await Lab.scope(name)
        func spoil(_ id: UUID) throws {
            switch kind {
            case "lost": break
            case "damaged": lab.disk.flip(id)
            default: try lab.disk.write(newer(lab, id), id: id, new: false)
            }
        }
        _ = try await store.put(old)
        let foreign = try #require(try lab.disk.snapshot().keys.first)
        _ = try await publish(lab)
        let own = try #require(try lab.disk.snapshot().keys.first { $0 != foreign })
        try spoil(foreign)
        try spoil(own)
        if kind == "lost" { lab.keys.withLock { $0.content[1] = .lost; $0.content[2] = .available(Data(repeating: 11, count: 32)); $0.activeContent = 2 } }
        _ = try await store.put(lab.x, other)
        let shown = try await store.inventory(Removal(testing: lab.x), roster: roster([MachineStanding(lab.x, keys: [k])]))
        #expect(shown.texts == 1 && shown.unreadable == 1 && shown.unattributed == 1)
        let result = try await store.removeAll(lab.x)
        #expect(result == RemovalRemainder(uncertain: 0, unreadable: 1, unattributed: 1, otherEpochs: 0))
        #expect(try Set(lab.disk.snapshot().keys) == [foreign, own])
    }

    /// The same record as a later version of the app would write it.
    private func newer(_ lab: Lab, _ id: UUID) throws -> Data {
        var envelope = try Envelope(lab.disk.snapshot()[id]!)
        var header = try #require(try JSONSerialization.jsonObject(with: envelope.header) as? [String: Any])
        header["version"] = 2
        envelope.header = try JSONSerialization.data(withJSONObject: header)
        var signed = Data()
        for field in [Data("draft-v1".utf8), Data(lab.installation.uuidString.utf8), envelope.header] {
            withUnsafeBytes(of: UInt64(field.count).bigEndian) { signed.append(contentsOf: $0) }
            signed.append(field)
        }
        envelope.signature = try Platform.mac(signed, key: Data(repeating: 8, count: 32))
        return envelope.bytes
    }
}
