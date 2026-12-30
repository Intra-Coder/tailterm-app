#if DEBUG
@testable import Machines
import UIKit
import XCTest
@testable import Tailterm

/// The rules of the shortcuts of the icon, without the home screen.
@MainActor
final class ShortcutTests: XCTestCase {
    private func state(_ names: [String], opened: [String] = [], manual: RecordCondition = .intact) -> MachineListState {
        let rows = names.map { Machines.Machine(manual: $0) }
        return MachineListState(phase: .ready, seedIssues: [], source: nil, age: nil, machines: rows, added: rows,
                                recent: [], nameless: 0, manualCondition: manual, unfinished: [],
                                lastOpened: opened.compactMap { name in rows.first { $0.id?.name == name } })
    }

    private func request(_ name: String) -> ShortcutRequest {
        ShortcutRequest(type: ShortcutItemFormat.type, name: name, title: name)!
    }

    private func machine(_ name: String) -> Machines.Machine { Machines.Machine(manual: name) }

    func testUpToFourShortcutsInTheOrderOfTheRecents() throws {
        let names = ["a", "b", "c", "d", "e"]
        let entries = try XCTUnwrap(ShortcutEntry.all(state(names, opened: ["e", "d", "c", "b", "a"])))
        XCTAssertEqual(entries.map(\.name), ["e", "d", "c", "b"])
        XCTAssertEqual(entries.first, ShortcutEntry(name: "e", title: "e", subtitle: "Abrir sessão em e"))
    }

    func testMachinesThatShareAShortNameAreToldApart() throws {
        let names = ["nas.acorn.example.ts.net", "nas.birch.example.ts.net"]
        let rows = names.map { Machines.Machine(reported: $0) }
        let state = MachineListState(phase: .ready, seedIssues: [], source: nil, age: nil, machines: rows, added: [],
                                     recent: [], nameless: 0, manualCondition: .intact, unfinished: [], lastOpened: [rows[1]])
        let entry = try XCTUnwrap(ShortcutEntry.all(state)?.first)
        XCTAssertEqual(entry.title, "nas")
        XCTAssertEqual(entry.subtitle, "Abrir sessão em " + names[1])
    }

    func testTheShortcutsFollowTheListAndWaitWhileItCannotBeRead() {
        XCTAssertEqual(ShortcutEntry.all(state([])), [])
        XCTAssertNil(ShortcutEntry.all(state([], manual: .unavailableNow)))
    }

    func testTheItemCarriesTheNameAndNothingElseOfTheMachine() throws {
        let item = try XCTUnwrap(ShortcutEntry.all(state(["alfa"], opened: ["alfa"]))?.first).item
        XCTAssertEqual(item.type, ShortcutItemFormat.type)
        XCTAssertEqual(item.localizedTitle, "alfa")
        XCTAssertEqual(item.localizedSubtitle, "Abrir sessão em alfa")
        XCTAssertEqual(item.userInfo?.keys.sorted(), [ShortcutItemFormat.machine])
        XCTAssertEqual(item.userInfo?[ShortcutItemFormat.machine] as? String, "alfa")
    }

    func testOnlyTheShortcutOfTheAppWithAPlausibleNameCounts() {
        let type = ShortcutItemFormat.type
        XCTAssertNil(ShortcutRequest(type: "other", name: "alfa", title: "alfa"))
        XCTAssertNil(ShortcutRequest(type: type, name: nil, title: "alfa"))
        XCTAssertNil(ShortcutRequest(type: type, name: "", title: "alfa"))
        XCTAssertNil(ShortcutRequest(type: type, name: "  ", title: "alfa"))
        XCTAssertNil(ShortcutRequest(type: type, name: String(repeating: "a", count: 254), title: "alfa"))
        XCTAssertNotNil(ShortcutRequest(type: type, name: String(repeating: "a", count: 253), title: "alfa"))
    }

    func testAShortcutIsCarriedOutOnce() {
        var decision = ShortcutDecision()
        decision.receive(request("alfa"))
        let list = state(["alfa"])
        XCTAssertEqual(decision.next(list, covered: false), .open(machine("alfa")))
        XCTAssertEqual(decision.next(list, covered: false), .none)
    }

    func testAShortcutGoesToTheOneWindowThatGotIt() {
        let inbox = ShortcutInbox()
        inbox.receive(request("alfa"), in: "first")
        let list = state(["alfa"])
        XCTAssertEqual(inbox.next(in: "second", list, covered: false), .none)
        XCTAssertEqual(inbox.arrival(in: "second"), 0)
        XCTAssertEqual(inbox.next(in: "first", list, covered: false), .open(machine("alfa")))
        XCTAssertEqual(inbox.next(in: "first", list, covered: false), .none)
    }

    func testAShortcutWaitsForTheList() {
        var decision = ShortcutDecision()
        decision.receive(request("alfa"))
        XCTAssertEqual(decision.next(nil, covered: false), .none)
        XCTAssertEqual(decision.next(state([], manual: .unavailableNow), covered: false), .none)
        XCTAssertEqual(decision.next(state(["alfa"]), covered: false), .open(machine("alfa")))
    }

    func testAMachineThatLeftIsSaidAndNothingOpens() {
        var decision = ShortcutDecision()
        decision.receive(request("alfa"))
        let step = decision.next(state(["brisa"]), covered: true)
        XCTAssertEqual(step, .missing("alfa"))
        XCTAssertEqual(step.notice, "alfa não está mais na lista de máquinas.")
        XCTAssertEqual(decision.next(state(["alfa"]), covered: false), .none)
    }

    func testACoveredWindowKeepsOneNameAndLooksItUpAgain() {
        var decision = ShortcutDecision()
        decision.receive(request("alfa"))
        let both = state(["alfa", "brisa"])
        XCTAssertEqual(decision.next(both, covered: true).notice, "A sessão em alfa abre quando você fechar esta tela.")
        XCTAssertEqual(decision.next(both, covered: true), .none)
        // The same tap again is said again. A later one takes the place of the one that waited.
        decision.receive(request("alfa"))
        XCTAssertEqual(decision.next(both, covered: true), .wait("alfa"))
        decision.receive(request("brisa"))
        XCTAssertEqual(decision.next(both, covered: true), .wait("brisa"))
        XCTAssertEqual(decision.next(both, covered: false), .open(machine("brisa")))
        XCTAssertEqual(decision.next(both, covered: false), .none)

        decision.receive(request("alfa"))
        XCTAssertEqual(decision.next(both, covered: true), .wait("alfa"))
        XCTAssertEqual(decision.next(state(["brisa"]), covered: false), .missing("alfa"))
    }
}
#endif
