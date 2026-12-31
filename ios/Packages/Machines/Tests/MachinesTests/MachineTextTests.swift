import Foundation
@testable import Machines
import Testing

private let nas1 = "nas.tail1234.ts.net", nas2 = "nas.tail5678.ts.net"
/// 253 letters, the longest name that DNS has.
private let longest = "nas." + ([63, 63, 63, 50].map { String(repeating: "a", count: $0) }).joined(separator: ".") + ".ts.net"

/// HM1 to HM6, HM9 to HM11, HM13 and HM14: what the views draw, decided here.
@Suite struct MachineTextTests {
    private func rows(_ names: [String], typed: [String] = [], online: Bool = true) async throws -> (MachineListState, [String: MachineText]) {
        let list = Stores.full().list { _ in answer(names.map { ($0, nil, [a]) }, online: online) }
        await list.refresh()
        for name in typed { try await list.addManual(name) }
        let state = await list.state, among = state.names()
        return (state, Dictionary(uniqueKeysWithValues: state.machines.map { ($0.rowID, MachineText($0, among: among)) }))
    }

    @Test func aRepeatedNameShowsTheWholeName() async throws {
        let (state, texts) = try await rows([nas2, "solo.tail1234.ts.net", nas1])
        #expect(state.machines.map(\.rowID) == [nas1, nas2, "solo.tail1234.ts.net"])
        let one = try #require(texts[nas1]), solo = try #require(texts["solo.tail1234.ts.net"])
        #expect(one.name == "nas" && one.place == nas1 && one.spoken == nas1 && one.identity == nas1)
        #expect(texts[nas2]?.place == nas2)
        #expect(!solo.isRepeated && solo.place == state.machines[2].rowAddress && solo.spoken == "solo")
        // Always there for a decision about one Machine, and nothing about an entry of its own.
        #expect(solo.identity == "solo.tail1234.ts.net" && solo.separateEntry == nil)
    }

    /// The address stays in the row of a name that is the only one.
    @Test func onlyARepetitionTakesThePlaceOfTheAddress() async throws {
        let reply = Memory<String>()
        let list = Stores.full().list { _ in try reply.load() }
        func peer(_ name: String, _ address: String) -> String {
            #""\#(address)":{"DNSName":"\#(name)","OS":"linux","Online":true,"TailscaleIPs":["\#(address)"],"sshHostKeys":["a"]}"#
        }
        try reply.save(#"{"Self":{},"Peer":{\#(peer(nas1, "100.64.0.1"))}}"#)
        await list.refresh()
        var state = await list.state
        #expect(MachineText(state.machines[0], among: state.names()).place == "100.64.0.1")
        // The other one only has an open Session.
        #expect(MachineText(state.machines[0], among: state.names(sessions: [id(nas2)])).place == nas1)
        try reply.save(#"{"Self":{},"Peer":{\#(peer(nas1, "100.64.0.1")),\#(peer(nas2, "100.64.0.2"))}}"#)
        await list.refresh()
        state = await list.state
        #expect(state.machines.map { MachineText($0, among: state.names()).place } == [nas1, nas2])
        #expect(state.machines.map(\.shownAddress) == ["100.64.0.1", "100.64.0.2"])
        #expect(MachineText(state.machines[0], among: nil).place == "100.64.0.1")
    }

    @Test func aFilterOrRecentsShowTheSameText() async throws {
        let names = [nas1, nas2] + (1...8).map { "m\($0).tail1234.ts.net" }
        let stores = Stores.full()
        let list = stores.list { _ in answer(names.map { ($0, nil, [a]) }) }
        await list.refresh()
        await list.opened(id(nas2))
        await list.opened(id(nas1))
        let state = await list.state
        var browser = MachineBrowser()
        browser.openSearch(in: state)
        browser.search("NAS")
        guard case .matches(_, let both) = browser.content(for: state) else { Issue.record("No search"); return }
        #expect(both.map(\.rowID) == [nas1, nas2])
        browser.search("tail5678")
        guard case .matches(_, let one) = browser.content(for: state) else { Issue.record("No search"); return }
        #expect(one.map { MachineText($0, among: state.names()).place } == [nas2])
        #expect(state.recent.map { MachineText($0, among: state.names()).place } == [nas1, nas2])
        #expect(state.recent.map(\.id) == [id(nas1), id(nas2)])
    }

    @Test func voiceOverReadsTheWholeName() async throws {
        let (_, texts) = try await rows([nas1, nas2, "solo.tail1234.ts.net"], typed: ["nas", "100.64.0.5"])
        let one = try #require(texts[nas1]), solo = try #require(texts["solo.tail1234.ts.net"])
        #expect(one.rowLabel(action: "Conectar a", status: "online", user: "demo") == "nas, nas.tail1234.ts.net, online, entra como demo")
        #expect(one.rowLabel(action: "Voltar a", status: "online", user: "demo", session: "Sessão aberta")
            == "nas, nas.tail1234.ts.net, sessão aberta, online, entra como demo")
        #expect(solo.rowLabel(action: "Voltar a", status: "online", user: "demo", session: "Sessão encerrada")
            == "Voltar a solo, sessão encerrada, online, solo.tail1234.ts.net, entra como demo")
        #expect(one.rowHint(action: "Conectar a") == "Conectar a nas")
        #expect(one.optionsLabel == "Opções de nas, nas.tail1234.ts.net")
        #expect(one.voiceNames == ["nas", "nas tail1234"])
        #expect(solo.rowLabel(action: "Conectar a", status: "online", user: "demo") == "Conectar a solo, online, solo.tail1234.ts.net, entra como demo")
        #expect(solo.rowHint(action: "Conectar a") == "" && solo.optionsLabel == "Opções de solo" && solo.voiceNames == ["solo"])
        let typed = try #require(texts["nas"]), address = try #require(texts["100.64.0.5"])
        #expect(typed.rowLabel(action: "Conectar a", status: "adicionada manualmente", user: "demo")
            == "nas, conecta por nas, adicionada manualmente, entra como demo")
        #expect(typed.voiceNames == ["nas", "nas Manual"])
        #expect(address.rowLabel(action: "Opções de", status: "adicionada manualmente", user: "demo")
            == "Opções de 100.64.0.5, adicionada manualmente, conecta por 100.64.0.5, entra como demo")
    }

    @Test func aTypedEntrySaysHowItConnects() async throws {
        let (state, texts) = try await rows([nas1], typed: ["nas", "100.64.0.5", "farol"])
        #expect(state.machines.count == 4)
        for name in ["nas", "100.64.0.5", "farol"] {
            let text = try #require(texts[name])
            #expect(text.place == "Conecta por \(name)" && text.identity == text.place)
            #expect(text.separateEntry == "Identidade, opções e rascunhos desta entrada são só dela.")
        }
        #expect(texts["nas"]?.isRepeated == true && texts["farol"]?.isRepeated == false && texts["nas"]?.spoken == "nas")
    }

    /// Typed by its full name and then found: one row, without the mark, with what was saved.
    @Test func aTypedFullNameThatIsFoundIsOneRow() async throws {
        let stores = Stores.full(), reply = Memory<String>()
        let list = stores.list { _ in try reply.load() }
        try await list.addManual(nas1)
        var draft = try await list.editOptions(for: id(nas1))
        draft.loginUser = "piloto"
        try await list.save(draft)
        await list.opened(id(nas1))
        var state = await list.state
        #expect(state.machines[0].status == .unknown && MachineText(state.machines[0], among: state.names()).place == nas1)
        #expect(MachineText(state.machines[0], among: state.names()).separateEntry == nil)
        try reply.save(answer([(nas1, nil, [a])]))
        await list.refresh()
        state = await list.state
        #expect(state.machines.map(\.status) == [.online] && state.machines[0].loginUser == "piloto")
        #expect(state.recent.map(\.id) == [id(nas1)])
        // Renamed: another Machine, with nothing of the old name, which is gone.
        try stores.manual.save([])
        try reply.save(answer([("cofre.tail1234.ts.net", nil, [a])]))
        await list.refresh()
        state = await list.state
        #expect(state.machines.map(\.name) == ["cofre"] && state.machines[0].loginUser == defaultUser && state.recent.isEmpty)
    }

    /// The sheets have only the MachineID.
    @Test func theIdentitySheetsReadTheSame() async throws {
        let (state, _) = try await rows([nas1, nas2, "solo.tail1234.ts.net"])
        let one = MachineText(id(nas1), among: state.names()), solo = MachineText(id("solo.tail1234.ts.net"), among: state.names())
        #expect(one.name == "nas" && one.identity == nas1 && one.spoken == nas1)
        #expect(solo.name == "solo" && solo.identity == "solo.tail1234.ts.net" && solo.spoken == "solo")
        // Without a DNS, which one it is comes from how it connects, in both sheets.
        for (typed, line) in [("nas", "Conecta por nas"), ("100.64.0.5", "Conecta por 100.64.0.5")] {
            #expect(MachineText(id(typed), among: state.names()).identity == line)
            #expect(MachineText(Machine(manual: id(typed)), among: state.names()).identity == line)
        }
        #expect(one.unknownIdentity == "A identidade de \(nas1) não está salva neste aparelho. A impressão digital deve ser igual à que a própria máquina mostra.")
        #expect(solo.unknownIdentity.hasPrefix("A identidade de solo não está salva neste aparelho."))
    }

    /// The saved user cannot be read: the row does not show the default one as if it were that.
    @Test func aRowSaysOnlyTheUserThatItKnows() async throws {
        let (state, _) = try await rows([nas1, nas2, "solo.tail1234.ts.net"])
        let one = MachineText(id(nas1), among: state.names()), solo = MachineText(id("solo.tail1234.ts.net"), among: state.names())
        #expect(one.rowLabel(action: "Conectar a", status: "online", user: nil) == "nas, \(nas1), online")
        #expect(solo.rowLabel(action: "Conectar a", status: "online", user: nil) == "Conectar a solo, online")
        #expect(one.detail(user: "demo") == MachineText.breaking(nas1) + " · demo")
        #expect(one.detail(user: nil) == MachineText.breaking(nas1) && solo.detail(user: "demo") == "demo" && solo.detail(user: nil) == nil)
    }

    @Test func theSheetsThatEditSayWhatToDo() throws {
        func seed(_ input: String) throws -> String? {
            var draft = try MachineArchive.seeds(["homelab"])
            draft.input = input
            return EditingText.refusal(draft)
        }
        #expect(try seed("") == nil && seed("box") == nil && seed("2024.exemplo.ts.net") == nil)
        #expect(try seed("a b") == "Use o nome da máquina na tailnet, como homelab ou homelab.exemplo.ts.net.")
        #expect(try seed("homelab") == "Esse nome já está na lista.")
        let digits = "Um nome só de números não funciona sozinho. Use o nome completo, como 123.exemplo.ts.net."
        #expect(try seed(" 123 ") == digits && EditingText.refusal(address: "123") == digits)
        // What the text says to type works.
        #expect(EditingText.refusal(address: "123.exemplo.ts.net") == nil)
        #expect(EditingText.refusal(address: "")?.hasPrefix("Digite um nome da tailnet") == true)
        for text in [EditingText.seedField, EditingText.invalidSeed, EditingText.silentSeed, digits] {
            #expect(!text.contains("MagicDNS") && !text.contains("DNS completo"))
        }
        #expect(EditingText.silentSeed == "Não pode ser consultada. Remova e adicione com o nome completo.")
    }

    @Test func aChangeInAnotherWindowSaysWhereItWas() {
        let options = EditingText.optionsConflict, gone = EditingText.removed(nas1), list = EditingText.listConflict
        #expect(options.title == "As opções mudaram enquanto você editava" && options.text == "Suas alterações não foram salvas.")
        #expect(options.actions.map { EditingText.label($0, of: options) } == ["Continuar editando", "Abrir opções atuais"])
        #expect(gone.title == "\(nas1) não está mais na lista" && gone.text == "Suas alterações não foram salvas.")
        #expect(gone.actions.map { EditingText.label($0, of: gone) } == ["Fechar"])
        #expect(list.title == "A lista mudou enquanto você editava" && list.text == "Nada foi substituído.")
        #expect(list.actions.map { EditingText.label($0, of: list) } == ["Continuar editando", "Abrir lista atual"])
    }

    @Test func aLongNameBreaksAndLosesNothing() async throws {
        #expect(longest.utf8.count == 253)
        let shown = MachineText.breaking(longest)
        #expect(shown.filter { $0 == "a" }.count == longest.filter { $0 == "a" }.count)
        let parts = shown.unicodeScalars.split(separator: "\u{200B}").map { String($0) }
        #expect(parts.dropLast().allSatisfy { $0.hasSuffix(".") } && parts.joined() == longest)
        // Not after a hyphen: that part still fits in one line.
        #expect(MachineText.breaking("sala-dois.x") == "sala-\u{2060}dois.\u{200B}x")
        let (_, texts) = try await rows([longest, nas1])
        #expect(texts[longest]?.place == longest && texts[longest]?.optionsLabel == "Opções de nas, " + longest)
    }

    /// HM16 and HM18: they end the list, never connect and say why.
    @Test func rowsThatDoNotConnectEndTheListAndSayWhy() async throws {
        let stores = Stores.full(), bad = "casa_nova.tail1234.ts.net", twice = "porto.tail1234.ts.net"
        try stores.options.save([id(twice): MachineOptions(loginUser: "piloto")])
        try stores.recent.save([id(twice), id(nas1)].map { RecentMachine($0) })
        let list = stores.list { _ in
            answer([(bad, nil, [a]), (twice, nil, [a]), (twice, nil, [a]), (nas1, nil, [a]), ("", nil, [a])])
        }
        await list.refresh()
        let state = await list.state, names = state.names()
        var browser = MachineBrowser()
        guard case .groups(let groups) = browser.content(for: state) else { Issue.record("No groups"); return }
        #expect(groups.online.map(\.rowID) == [nas1] && groups.offlineCount == 0 && groups.total == 3 && groups.nameless == 1)
        #expect(groups.unavailable.map(\.name) == ["casa_nova", "porto"])
        #expect(groups.unavailable.allSatisfy { $0.id == nil && $0.destinations.isEmpty })
        #expect(state.recent.map(\.id) == [id(nas1)])
        let texts = groups.unavailable.map { MachineText($0, among: names) }
        #expect(texts.map(\.problem) == ["Nome inválido na rede. Corrija no Tailscale e atualize a lista.",
                                         "A consulta informou esta máquina mais de uma vez. Atualize a lista."])
        #expect(texts[0].problemLabel == "casa_nova, indisponível, Nome inválido na rede. Corrija no Tailscale e atualize a lista.")
        #expect(MachineText(state.machines[0], among: names).problemLabel == nil)
        // What was saved for that name waits for an answer that reports it once.
        #expect(try stores.options.load() == [id(twice): MachineOptions(loginUser: "piloto")])
    }

    /// They follow the Offline group, which is closed, and a homonym still shows its whole name.
    @Test func anOfflineOneIsNotHidden() async throws {
        let bad = "nas.tail_9.ts.net"
        let (state, texts) = try await rows([bad, nas1], online: false)
        var browser = MachineBrowser()
        guard case .groups(let groups) = browser.content(for: state) else { Issue.record("No groups"); return }
        #expect(groups.offlineCount == 1 && groups.offline.isEmpty && groups.unavailable.map(\.magicDNSName) == [bad])
        #expect(groups.noneOnline)
        let row = try #require(state.machines.last)
        #expect(texts[row.rowID]?.problemLabel?.hasPrefix("nas, \(bad), indisponível, ") == true)
        #expect(texts[nas1]?.place == nas1)
    }

    @Test func theNoteCountsTheOnesWithoutAName() {
        #expect([0, 1, 2].map(MachineText.nameless)
            == [nil, "1 máquina sem nome válido não aparece.", "2 máquinas sem nome válido não aparecem."])
    }

    @Test func theAgeOfAnAnswer() {
        #expect([MachineSource.Age.now, .minutes(5), .hours(2), .days(1), .days(3)].map(\.text)
            == ["agora", "há 5 min", "há 2 h", "há 1 dia", "há 3 dias"])
    }
}
