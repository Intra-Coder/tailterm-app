import Foundation
import Machines
import Testing

struct PresentationTests {
    private let answer = """
        {"Self":{"DNSName":"Pátio-Mac.lab.ts.net.","OS":"macOS"},
         "Peer":{"a":{"DNSName":"joão-mac.lab.ts.net.","OS":"linux","sshHostKeys":["a"],
                       "Online":true,"Expired":true}}}
        """

    @Test func searchAndGroupsAreLocalToEachWindow() async throws {
        let list = Stores().list { [answer] _ in answer }
        await list.refresh()
        for i in 1...6 { try await list.addManual("lab-\(i)") }
        var first = MachineBrowser()
        var second = MachineBrowser()
        let eight = await list.state
        first.openSearch(in: eight)
        #expect(!eight.searchable)
        #expect(first.query == nil)
        try await list.addManual("lab-7")
        let nine = await list.state
        #expect(nine.searchable)
        first.openSearch(in: nine)
        first.search("  MÁc ")
        first.openSearch(in: nine)
        #expect(first.query == "  MÁc ")
        #expect(first.content(for: nine) == .matches("MÁc", [nine.machines[0], nine.machines[8]]))
        first.search("joao")
        #expect(first.content(for: nine) == .matches("joao", [nine.machines[8]]))
        first.search(" nowhere ")
        #expect(first.content(for: nine) == .matches("nowhere", []))
        #expect(second.query == nil)
        guard case let .groups(groups) = second.content(for: nine) else {
            Issue.record("Expected unfiltered groups")
            return
        }
        #expect(groups.online.count == 8)
        #expect(groups.online.last?.status == .unknown)
        #expect(groups.offlineCount == 1)
        #expect(groups.offline.isEmpty)
        second.offlineExpanded = true
        guard case let .groups(expanded) = second.content(for: nine) else { return }
        #expect(expanded.offline.map(\.name) == ["joão-mac"])
        first.search("")
        #expect(first.query == "")
        #expect(first.content(for: nine) == .groups(groups))
        first.closeSearch()
        #expect(first.query == nil)
        first.openSearch(in: nine)
        first.search("lab")
        _ = first.content(for: eight)
        #expect(first.query == nil)
    }

    @Test func onlyOfflineAndRowDestinations() async throws {
        let list = Stores().list { [answer] _ in
            answer.replacingOccurrences(of: "macOS", with: "iOS")
        }
        await list.refresh()
        var browser = MachineBrowser()
        guard case let .groups(groups) = browser.content(for: await list.state) else {
            Issue.record("Expected unfiltered groups")
            return
        }
        #expect(groups.noneOnline)
        #expect(groups.offline.isEmpty)
        #expect(groups.offlineCount == 1)
        let machine = try #require(await list.state.machines.first)
        #expect(machine.destinations == [.files(machine), .newSession(machine), .remoteScreen(machine), .options(machine)])
    }

    @Test func recentNamesAreBoundedVisibleAndCurrent() async throws {
        let stores = Stores()
        let list = stores.list()
        for name in ["a", "b", "c", "d", "e"] {
            try await list.addManual(name)
            await list.opened(name)
        }
        await list.opened("c")
        await list.opened("gone")
        #expect(try stores.recent.load() == ["c", "e", "d", "b"])
        var options = try await list.editOptions(for: "c")
        options.loginUser = "root"
        try await list.save(options)
        let state = await stores.list().state
        #expect(state.recent.map(\.name) == ["c", "e", "d"])
        #expect(state.recent.first?.loginUser == "root")
        try stores.recent.save(["gone", "e", "c", "b"])
        #expect(await stores.list().state.recent.map(\.name) == ["e", "c", "b"])
    }
}
