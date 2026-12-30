import Foundation
@testable import Machines
import Testing

/// The table of sources and rows is in AppTests/ReopeningTests.swift, for both callers.
private let full = "aurora.exemplo.ts.net"

private func answer(_ rows: (dns: String, address: String)...) -> String {
    let peers = rows.map {
        #""\#($0.dns)":{"OS":"linux","DNSName":"\#($0.dns).","TailscaleIPs":["\#($0.address)"],"Online":true,"sshHostKeys":["x"]}"#
    }
    return #"{"Self":{},"Peer":{\#(peers.joined(separator: ","))}}"#
}

private func discovered() async throws -> Machine {
    let list = Stores().list(query: { _ in answer((full, "100.64.0.1")) })
    await list.refresh()
    return try #require(await list.state.machines.first)
}

@Test func onlyACompleteListProvesTheRemoval() async throws {
    let last = try await discovered()
    let other = answer(("casa.exemplo.ts.net", "100.64.0.2"))
    let list = Stores().list(query: { _ in other })
    // Before any answer, and while one is on its way.
    #expect(await list.reopening(last, trusted: true) == .open(last))
    await list.refresh()
    #expect(await list.reopening(last, trusted: true) == .removed)
    #expect(await list.reopening(last, trusted: false) == .open(last))

    // An older answer stays on the screen when the next query fails. It is no longer proof.
    let stores = Stores()
    try stores.cache.save(MachineCache(machines: await list.state.machines, source: MachineSource(seed: "a", answeredAt: Date())))
    for failure in [nil, SeedQueryFailure.vpnOff as any Error, TrustError.refreshRequired] {
        let stale = stores.list(query: { _ in if let failure { throw failure }; return nil })
        await stale.refresh()
        #expect(await stale.state.machines.map(\.name) == ["casa"])
        #expect(await stale.reopening(last, trusted: true) == .open(last))
    }
    stores.seeds.failReads.withLock { $0 = true }
    let unreadable = stores.list(query: { _ in other })
    await unreadable.refresh()
    #expect(await unreadable.reopening(last, trusted: true) == .open(last))
}

/// A reset in the middle of a query leaves the list ready and without its answer.
@Test func aDiscardedAnswerProvesNothing() async throws {
    let last = try await discovered()
    let trust = Stores().storage
    let list = MachineList(stores: trust, clock: Date.init, query: { _ in answer((full, "100.64.0.1")) },
                           beforeCache: { try? trust.cache.clear() })
    await list.refresh()
    let state = await list.state
    #expect(state.machines.isEmpty && state.source == nil)
    #expect(await list.reopening(last, trusted: true) == .open(last))
}

@Test func theSameMachineUnderAnotherName() async throws {
    let rows = Stores().list(query: { _ in answer((full, "100.64.0.1"), ("aurora.outra.ts.net", "100.64.0.9")) })
    await rows.refresh()
    guard case .open(let now) = await rows.reopening(Machine(manual: id(full)), trusted: true) else {
        Issue.record("Lost full name")
        return
    }
    #expect(now.name == "aurora" && now.magicDNSName == full)
    #expect(await rows.reopening(Machine(manual: id("100.64.0.1")), trusted: true) == .choose)
    // A short name says too little to choose between tailnets, even with a single row.
    #expect(await rows.reopening(Machine(manual: id("aurora")), trusted: true) == .choose)
    let one = Stores().list(query: { _ in answer(("aurora.outra.ts.net", "100.64.0.9")) })
    await one.refresh()
    #expect(await one.reopening(Machine(manual: id("aurora")), trusted: true) == .choose)

    // Renamed in the tailnet: the address suggests it, and only the owner can say.
    let last = try await discovered()
    let renamed = Stores().list(query: { _ in answer(("brisa.exemplo.ts.net", "100.64.0.1")) })
    await renamed.refresh()
    #expect(await renamed.reopening(last, trusted: true) == .choose)

    // The way back: the answer is gone and only the added row, with the full name, stays.
    let stores = Stores()
    try stores.manual.save([full])
    guard case .open(let kept) = await stores.list().reopening(last, trusted: true) else { Issue.record("Lost"); return }
    #expect(kept.magicDNSName == full && kept.os == last.os && kept.tailnetAddresses == last.tailnetAddresses)
}

@Test func twoFullNamesAtTheSameAddressRequireAChoice() async throws {
    let list = Stores().list(query: { _ in
        answer((full, "100.64.0.1"), ("brisa.exemplo.ts.net", "100.64.0.1"))
    })
    await list.refresh()
    try #require(await list.state.machines.count == 2)
    let last = Machine(manual: id("100.64.0.1"))
    #expect(await list.reopening(last, trusted: true) == .choose)
    #expect(await list.reopening(last, trusted: false) == .choose)
}

@Test func anUnusableAddressClaimStillPreventsAnAutomaticChoice() async throws {
    let repeated = #"{"OS":"linux","DNSName":"aurora.exemplo.ts.net.","TailscaleIPs":["100.64.0.1"],"sshHostKeys":["x"]}"#
    let other = #"{"OS":"linux","DNSName":"brisa.exemplo.ts.net.","TailscaleIPs":["100.64.0.1"],"sshHostKeys":["x"]}"#
    let list = Stores().list(query: { _ in #"{"Self":{},"Peer":{"a":\#(repeated),"b":\#(repeated),"c":\#(other)}}"# })
    await list.refresh()
    try #require(await list.state.machines.count == 2)
    #expect(await list.state.machines.filter { $0.id == nil }.count == 1)
    #expect(await list.reopening(Machine(manual: id("100.64.0.1")), trusted: true) == .choose)
}

/// The rows tell the two apart by the whole name, and each has its own options and its own mark.
@Test func aHomonymLendsNothing() async throws {
    let last = try await discovered(), other = "aurora.outra.ts.net"
    let stores = Stores()
    try stores.options.save([id(other): MachineOptions(loginUser: "outra")])
    let both = stores.list(query: { _ in answer((other, "100.64.0.9"), (full, "100.64.0.1")) })
    await both.refresh()
    guard case .open(let now) = await both.reopening(last, trusted: true) else { Issue.record("Lost"); return }
    #expect(now.id == id(full) && now.loginUser == last.defaultLoginUser)
    let row = try #require(await both.state.machines.first { $0.id == id(full) })
    #expect(now.mark != nil && now.mark == row.mark)
    // Only the other one is left: neither it nor its options open.
    let one = stores.list(query: { _ in answer((other, "100.64.0.1")) })
    await one.refresh()
    #expect(await one.reopening(last, trusted: true) == .choose)
}

/// The answer named it twice, so its row has no identity and cannot connect.
@Test func aRepeatedMachineIsNotOpened() async throws {
    let last = try await discovered()
    let peer = #"{"OS":"linux","DNSName":"\#(full).","TailscaleIPs":["100.64.0.1"],"Online":true,"sshHostKeys":["x"]}"#
    let list = Stores().list(query: { _ in #"{"Self":{},"Peer":{"a":\#(peer),"b":\#(peer)}}"# })
    await list.refresh()
    try #require(await list.state.machines.map(\.id) == [nil])
    #expect(await list.reopening(last, trusted: true) == .choose)
    // Also when it was typed by the address that this row has.
    #expect(await list.reopening(Machine(manual: id("100.64.0.1")), trusted: true) == .choose)
}

/// An older answer proves no absence, but it shows another Machine in the place of this one.
@Test func aHomonymInAnOlderAnswerStillAsks() async throws {
    let last = try await discovered()
    let source = Stores().list(query: { _ in answer(("aurora.outra.ts.net", "100.64.0.9")) })
    await source.refresh()
    let stores = Stores()
    try stores.cache.save(MachineCache(machines: await source.state.machines, source: MachineSource(seed: "a", answeredAt: Date())))
    let stale = stores.list(query: { _ in nil })
    await stale.refresh()
    #expect(await stale.state.machines.map(\.id) == [id("aurora.outra.ts.net")])
    #expect(await stale.reopening(last, trusted: true) == .choose)
    #expect(await stale.reopening(last, trusted: false) == .choose)
}

/// Without the row, the mark is still the one of the Machine that was opened.
@Test func theMarkIsNeverRenewedForAMachineThatLeftTheList() async throws {
    let stores = Stores()
    let list = stores.list(query: { _ in answer((full, "100.64.0.1")) })
    await list.refresh()
    let last = try #require(await list.state.machines.first)
    let mark = try #require(last.mark)
    guard case .open(let now) = await stores.list().reopening(last, trusted: false) else { Issue.record("Lost"); return }
    #expect(now.id == last.id && now.mark == mark)
    // Typed by address, and the registrations cannot be read now. The mark of that entry says
    // nothing about the Machine found there, and without one the login refuses.
    var typed = Machine(manual: id("100.64.0.1"))
    typed.mark = mark
    let ledger = Memory<Data>()
    ledger.failReads.withLock { $0 = true }
    let trust = TrustStore(testing: TrustMemory(), registrations: MachineRegistrations(store: ledger),
                           manual: stores.manual, cache: stores.cache)
    let blind = MachineList(stores: MachineStores(trust: trust, recent: stores.recent, options: stores.options, seeds: stores.seeds),
                            clock: Date.init, query: { _ in nil })
    #expect(await blind.reopening(typed, trusted: false) == .choose)
    // Neither does a row of the same Machine lend itself the old mark.
    guard case .open(let same) = await blind.reopening(last, trusted: false) else { Issue.record("Lost"); return }
    #expect(same.id == last.id && same.mark == nil)
}

@Test func optionsFollowTheMachineAndSurviveAnUnreadableFile() async throws {
    var last = try await discovered()
    last.options = MachineOptions(loginUser: "antes")
    let stores = Stores()
    let list = stores.list()
    func user(_ machine: Machine) async throws -> String {
        guard case .open(let now) = await list.reopening(machine, trusted: true) else { throw StorageFailure.load }
        return now.loginUser
    }
    // The row is gone, and the options of now still count.
    try stores.options.save([id(full): MachineOptions(loginUser: "agora")])
    #expect(try await user(last) == "agora")
    try stores.options.save([:])
    #expect(try await user(last) == last.defaultLoginUser)
    stores.options.failReads.withLock { $0 = true }
    #expect(try await user(last) == "antes")
    stores.options.failReads.withLock { $0 = false }

    // Chosen under the full name, before the list gave it a short one.
    try stores.options.save([id(full): MachineOptions(loginUser: "completo")])
    let rows = stores.list(query: { _ in answer((full, "100.64.0.1")) })
    await rows.refresh()
    guard case .open(let now) = await rows.reopening(Machine(manual: id(full)), trusted: true) else { Issue.record("Lost"); return }
    #expect(now.name == "aurora" && now.loginUser == "completo")

    // Chosen under the address, and then found there under its name.
    try stores.options.save([id("100.64.0.1"): MachineOptions(loginUser: "endereço")])
    #expect(await rows.reopening(Machine(manual: id("100.64.0.1")), trusted: true) == .choose)
}

@Test func anAddressNeverSelectsANameEvenFromCache() async throws {
    let last = Machine(manual: id("100.64.0.1"))
    let named = try await discovered()
    let stores = Stores()
    try stores.cache.save(MachineCache(machines: [named], source: MachineSource(seed: "a", answeredAt: Date())))
    try stores.manual.save(["100.64.0.1"])
    let list = stores.list(query: { _ in nil })
    await list.refresh()
    #expect(await list.reopening(last, trusted: true) == .choose)
    for rows in [[last, named], [named, last], [named]] {
        let state = answeredList(rows)
        for trusted in [true, false] {
            #expect(MachineList.reopening(last, in: state, trusted: trusted, options: nil) == .choose)
        }
    }
    stores.manual.failReads.withLock { $0 = true }
    let blind = stores.list(query: { _ in nil })
    await blind.refresh()
    #expect(await blind.state.manualReadFailed)
    #expect(await blind.reopening(last, trusted: true) == .choose)
}

@Test func unreadableOptionsBelongToOneRegistration() async throws {
    var last = try await discovered()
    last.options = MachineOptions(loginUser: "antes")
    let epoch = MachineEpoch(persistentID: UUID())
    last.mark = IdentityMark(epoch: epoch, all: 0, own: 0)
    for mark in [last.mark, IdentityMark(epoch: epoch, all: 0, own: 1),
                 IdentityMark(epoch: MachineEpoch(persistentID: UUID()), all: 0, own: 0), nil] {
        var row = last
        row.mark = mark
        let state = answeredList([row])
        guard case .open(let now) = MachineList.reopening(last, in: state, trusted: true, options: nil) else {
            Issue.record("Lost full name")
            return
        }
        #expect(now.mark == mark)
        #expect(now.knowsOptions == (mark == last.mark))
        #expect(now.loginUser == (mark == last.mark ? "antes" : row.defaultLoginUser))
    }
}

private func answeredList(_ rows: [Machine]) -> MachineListState {
    MachineListState(phase: .ready, seedIssues: [], source: MachineSource(seed: "a", answeredAt: Date()),
                     age: nil, machines: rows, added: [], recent: [], nameless: 0, manualCondition: .intact, unfinished: [])
}

@Test func addingTheSameNameAgainDoesNotRestoreItsLogin() async throws {
    let stores = Stores()
    let list = stores.list()
    try await list.addManual(full)
    try stores.options.save([id(full): MachineOptions(loginUser: "antes", autoTmux: true)])
    let last = try #require(await list.state.machines.first)
    try #require(last.loginUser == "antes")
    try await list.remove(list.removal(of: id(full))) { _, _ in }
    try await list.addManual(full)
    stores.options.failReads.withLock { $0 = true }
    let row = try #require(await list.state.machines.first)
    try #require(row.mark != nil && row.mark != last.mark)
    guard case .open(let now) = await list.reopening(last, trusted: true) else {
        Issue.record("Lost full name")
        return
    }
    #expect(now.mark == row.mark)
    #expect(!now.knowsOptions)
    #expect(now.loginUser == row.defaultLoginUser)
    #expect(!now.autoTmux)
}

@Test func onlyTheLastReadableOptionsOfThisRegistrationFollowTheConnection() async throws {
    var row = try await discovered()
    let mark = try #require(row.mark)
    var identity = ConnectionIdentity(row)
    row.options = MachineOptions(loginUser: "agora", autoTmux: true)
    identity.follow([row])
    row.knowsOptions = false
    row.options = MachineOptions()
    identity.follow([row])
    let now = MachineList.reopening(identity.machine, in: answeredList([row]), trusted: true, options: nil)
    guard case .open(let kept) = now else { Issue.record("Lost full name"); return }
    #expect(kept.loginUser == "agora" && kept.autoTmux && kept.knowsOptions)

    row.knowsOptions = true
    for other in [IdentityMark(epoch: mark.epoch, all: mark.all, own: mark.own + 1), nil] {
        row.mark = other
        identity.follow([row])
        #expect(identity.machine == kept)
    }
    row.mark = mark
    identity.follow([row])
    #expect(identity.machine.loginUser == row.defaultLoginUser)
    #expect(!identity.machine.autoTmux)
}

@Test func twoMissingMarksDoNotAuthorizeAnOptionsUpdate() async throws {
    var last = try await discovered()
    last.mark = nil
    var identity = ConnectionIdentity(last)
    var row = last
    row.options = MachineOptions(loginUser: "agora")
    identity.follow([row])
    #expect(identity.machine == last)
}
