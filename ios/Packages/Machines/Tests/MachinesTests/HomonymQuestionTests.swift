import Foundation
@testable import Machines
import Testing

private let nas1 = "nas.tail1234.ts.net", nas2 = "nas.tail5678.ts.net", twice = "porto.tail1234.ts.net"

/// HM12: a short name that the list already has, before anything is written.
@Suite struct HomonymQuestionTests {
    private func list(_ names: [String], online: Bool = true) async -> MachineList {
        let list = Stores.full().list { _ in answer(names.map { ($0, nil, [a]) }, online: online) }
        await list.refresh()
        return list
    }

    @Test func aShortNameThatExistsAsksFirst() async throws {
        let list = await list([nas1, "solo.tail1234.ts.net"])
        var state = await list.state
        var question = try #require(HomonymQuestion(adding: "nas", to: state))
        #expect(question.machines == [id(nas1)] && question.chosen == id(nas1) && !question.asksWhich)
        #expect(question.title == "Já existe uma máquina chamada nas")
        #expect(HomonymQuestion(adding: "farol", to: state) == nil)
        // Adding it anyway is an answer about these Machines only.
        #expect(HomonymQuestion(adding: "nas", to: state, accepted: [id(nas1)]) == nil)
        try await list.addManual(nas2)
        state = await list.state
        question = try #require(HomonymQuestion(adding: "nas", to: state, accepted: [id(nas1)]))
        #expect(question.asksWhich && question.chosen == nil)
        #expect(question.machines.map(HomonymQuestion.line) == [nas1, nas2])
        // Nothing was written by asking.
        #expect(await list.state.machines.count == 3)
    }

    /// Repeating an addition that did not finish must not ask about itself.
    @Test func anEntryIsNotItsOwnHomonym() async throws {
        let list = await list([])
        try await list.addManual("nas")
        #expect(HomonymQuestion(adding: "nas", to: await list.state) == nil)
    }

    @Test func aWholeNameAsksNothing() async throws {
        let list = await list([nas1])
        let state = await list.state
        #expect(HomonymQuestion(adding: nas2, to: state) == nil)
        // The whole name, the short one and a repeated answer: "Essa máquina já está na lista."
        let other = await self.list([nas1, twice, twice])
        try await other.addManual("nas")
        for name in [nas1, "nas", twice] { #expect(await other.isListed(name)) }
        #expect(await !other.isListed(nas2))
    }

    /// The address of a row that a search reported, one typed by hand and one that nobody has.
    @Test func anAddressOfTheListAsksFirst() async throws {
        @Sendable func peer(_ name: String, _ address: String) -> String {
            #""\#(name)":{"DNSName":"\#(name)","OS":"linux","TailscaleIPs":["\#(address)","2001:db8::5"],"sshHostKeys":["x"]}"#
        }
        let json = "{\"Self\":{},\"Peer\":{\([peer(nas1, "100.64.0.5"), peer(twice, "100.64.0.6")].joined(separator: ","))}}"
        let list = Stores.full().list { _ in json }
        await list.refresh()
        var question = try #require(HomonymQuestion(adding: "100.64.0.5", to: await list.state))
        #expect(question.title == "Já existe uma máquina com o endereço 100.64.0.5")
        #expect(question.machines == [id(nas1)] && question.chosen == id(nas1) && !question.asksWhich)
        #expect(question.machines.map(HomonymQuestion.line) == [nas1])
        #expect(HomonymQuestion(adding: "100.64.0.5", to: await list.state, accepted: question.machines) == nil)
        // Typed by hand it is another entry, and "Essa máquina já está na lista." answers for it.
        try await list.addManual("100.64.0.9")
        #expect(HomonymQuestion(adding: "100.64.0.9", to: await list.state) == nil)
        #expect(await list.isListed("100.64.0.9"))
        #expect(HomonymQuestion(adding: "100.64.0.8", to: await list.state) == nil)
        // The same address in two rows, as between two answers of the network: both are shown.
        let both = Stores.full().list { _ in
            "{\"Self\":{},\"Peer\":{\([peer(nas2, "100.64.0.5"), peer(nas1, "100.64.0.5")].joined(separator: ","))}}"
        }
        await both.refresh()
        question = try #require(HomonymQuestion(adding: "100.64.0.5", to: await both.state))
        #expect(question.machines == [id(nas1), id(nas2)] && question.asksWhich && question.chosen == nil)
    }

    /// "Usar a da lista" leaves the search and opens the group where that row is.
    @Test func theChosenRowIsBroughtIntoSight() async throws {
        for online in [true, false] {
            let list = await list([nas1] + (1...9).map { "m\($0).tail1234.ts.net" }, online: online)
            let state = await list.state
            var browser = MachineBrowser()
            browser.openSearch(in: state)
            browser.search("m1")
            browser.reveal(id(nas1), in: state)
            #expect(browser.query == nil && browser.offlineExpanded == !online)
        }
    }
}
