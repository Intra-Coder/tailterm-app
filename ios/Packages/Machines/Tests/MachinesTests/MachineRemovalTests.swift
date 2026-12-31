import Foundation
@testable import Machines
import Synchronization
import Testing

private let owner = MachineOptions(loginUser: "owner")
private let nobody = answer([(mac.name, nil, [a])])
private let named = answer([(desk.name, "n1", [a])])
/// It answered for itself, without a key.
private let own = #"{"Self":{"DNSName":"\#(desk.name)","OS":"linux","Online":true},"Peer":{}}"#
private let part = "Algo mudou durante a remoção. Parte do que havia dela pode já ter sido apagada. Confira o que falta."
/// Named, and without a key to tell who it is.
private let bare = answer([(mac.name, nil, [a]), (desk.name, "n1", [])])

private extension MachineRemoval {
    /// A touch on what the sheet says now.
    func remove() async { await remove(revision) }
}

/// The added names, on a disk that may write and not confirm.
private final class Names: RecoverableNames {
    let value = Mutex<[String]?>(nil)
    let confirms = Mutex(true)
    let fails = Mutex(false)
    func load() throws -> [String]? { value.withLock { $0 } }
    func save(_ names: [String]) throws {
        if fails.withLock({ $0 }) { throw StorageFailure.save }
        value.withLock { $0 = names }
        try synchronizeManual()
    }
    func replace(_ evidence: ManualDamage, with name: String) throws { throw StorageFailure.save }
    /// Runs once, when the disk does not confirm.
    let onDoubt = Mutex<(@Sendable () -> Void)?>(nil)
    func synchronizeManual() throws { if !confirms.withLock({ $0 }) {
        onDoubt.withLock { hook in defer { hook = nil }; return hook }?()
        throw DurableFile.Failure.published
    } }
}

/// desk typed by hand, with Options, and what each search says about it.
@MainActor private final class Desk {
    let site = Site(), names = Names(), reply = Memory<String>()
    let list: MachineList, trust: TrustStore
    var texts = 2, uncertain = 0, unreadable = 0, unattributed = 0, readable = true, sessions = 0
    private(set) var reads = 0
    let erasures = Mutex(0)
    /// What `erase` does before it answers.
    let erasing = Mutex<(@Sendable () async throws -> Void)?>(nil)
    private(set) var removal: MachineRemoval!

    init(_ name: String = desk.name) async throws {
        trust = TrustStore(testing: site.memory, registrations: MachineRegistrations(store: site.ledger), manual: names, cache: site.cache)
        list = site.list(MachineStores(trust: trust, recent: site.recent, options: site.options, seeds: site.seeds), reply: reply)
        try site.seeds.save([first.name])
        try await list.addManual(name)
        try site.options.save([id(name): owner])
        removal = MachineRemoval(id(name), list: list, drafts: { [weak self] _ in await self?.drafts() }, sessions: { [weak self] in self?.sessions ?? 0 })
        await removal.refresh()
    }

    private func drafts() -> RemovalDrafts? {
        reads += 1
        guard readable else { return nil }
        return RemovalDrafts(texts: texts, uncertain: uncertain, unreadable: unreadable, unattributed: unattributed,
                             marks: Set((0..<texts).map { Data("\(edition)-\($0)".utf8) })) { [self] in
            try await erasing.withLock { $0 }?()
            erasures.withLock { $0 += 1 }
            await emptied()
        }
    }
    private func emptied() { texts = 0 }
    /// Changes when a text is written again.
    var edition = 0

    func search(_ json: String) async throws {
        try reply.save(json)
        await list.refresh()
        await removal.refresh()
    }

    /// A search named it, and the last whole answer did not.
    func omit() async throws {
        try await search(named)
        try await search(nobody)
    }

    func opened() async throws {
        try await omit()
        await removal.open()
        #expect(removal.step == .question && removal.shown != nil)
    }

    var intact: Bool {
        get throws { try site.options.load()?[desk] == owner && names.load() == [desk.name] && erasures.withLock { $0 } == 0 }
    }
    func sheet(now: Date = Date(timeIntervalSince1970: 200), repeated: Bool = false) throws -> RemovalText.Sheet {
        RemovalText.sheet(removal.step, try #require(removal.shown), changed: removal.changed,
                          failedAgain: removal.failedAgain, repeated: repeated, now: now)
    }
}

@MainActor @Suite struct MachineRemovalTests {
    // MARK: HM28 to HM30

    @Test func eachSituationOffersOnlyWhatItCanDo() async throws {
        let d = try await Desk(), r = d.removal!
        #expect(!r.offersUnmark && r.offer == .remove)
        try await d.search(named)
        #expect(r.offersUnmark && r.offer == .no && r.row == .stays)
        // Without an identity the row is only there because it was typed.
        try await d.search(bare)
        #expect(r.offersUnmark && r.offer == .remove && r.row == .notOffered)
        try await d.search(nobody)
        #expect(r.offersUnmark && r.offer == .remove && r.row == .leaves)
        // A failed search proves nothing new.
        try d.site.seeds.save([])
        await d.list.refresh()
        await r.refresh()
        #expect(r.offer == .remove)
    }

    /// Known from a search, and no whole answer of a confirmed Seed is kept.
    @Test func withoutAConfirmedAnswerOnlyTheMarkCanGo() async throws {
        let d = try await Desk(), r = d.removal!
        _ = try await d.trust.ticket()
        try await d.trust.commit(named, from: other)
        await r.refresh()
        #expect(r.offersUnmark && r.offer == .no)
        await r.open()
        #expect(r.shown == nil)
        // Named without a key by a Seed that nobody confirmed: not "never reported", and still unknown.
        let typed = try await Desk()
        _ = try await typed.trust.ticket()
        #expect(typed.removal.offer == .remove && !typed.removal.offersUnmark)
        try await typed.trust.commit(bare, from: other)
        await typed.removal.refresh()
        #expect(typed.removal.offersUnmark && typed.removal.offer == .no && typed.removal.row == .leaves)
        #expect(RemovalText.effect(.leaves) == "Ela sai da lista até a consulta informá-la de novo. Opções, identidade e rascunhos não mudam.")
    }

    @Test func theMarkGoesAndTheRestStays() async throws {
        let d = try await Desk(), r = d.removal!
        d.sessions = 1
        try await d.search(named)
        await r.unmark()
        #expect(r.outcome == .unmarked(rowLeft: false) && !r.offersUnmark)
        #expect(try d.names.load() == [] && d.site.options.load() == [desk: owner] && d.erasures.withLock { $0 } == 0)
        let gone = try await Desk()
        try await gone.omit()
        await gone.removal.unmark()
        #expect(gone.removal.outcome == .unmarked(rowLeft: true))
        #expect(try gone.site.options.load() == [desk: owner] && gone.erasures.withLock { $0 } == 0)
    }

    /// The row left with something typed in Options: one question, and no announcement of its own.
    /// "Continuar editando" can still save, and it counts when the Machine comes back.
    @Test func whatWasTypedOutlivesTheRow() async throws {
        #expect(RemovalText.afterUnmark(rowLeft: true, editing: true) == .ask)
        #expect(RemovalText.afterUnmark(rowLeft: true, editing: false) == .leave)
        for editing in [true, false] { #expect(RemovalText.afterUnmark(rowLeft: false, editing: editing) == .announce) }
        #expect(RemovalText.discard == "Descartar as alterações?")
        #expect(RemovalText.discarding(left: "desk") == "desk já saiu da lista. O que você mudou nas opções não foi salvo.")
        #expect(RemovalText.discarding(left: nil) == "O que você mudou não foi salvo.")
        let d = try await Desk(), r = d.removal!
        try await d.omit()
        var draft = try await d.list.editOptions(for: desk)
        draft.loginUser = "typed"
        await r.unmark()
        #expect(r.outcome == .unmarked(rowLeft: true))
        try await d.list.save(draft)
        try await d.search(named)
        #expect(await d.list.state.machines.first { $0.id == desk }?.loginUser == "typed")
    }

    @Test func aMarkThatDidNotGoSaysSo() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.search(named)
        d.names.fails.withLock { $0 = true }
        await r.unmark()
        #expect(r.unmarking == .failed && r.offersUnmark && r.outcome == nil)
        let said = try #require(RemovalText.unmarkFailure(r.unmarking, "desk"))
        #expect(said.title == "Não foi possível tirar da lista manual" && said.text == "Nada mudou.")
        #expect(try d.names.load() == [desk.name])
        d.names.fails.withLock { $0 = false }
        await r.unmark()
        #expect(r.outcome == .unmarked(rowLeft: false))
    }

    /// It is written and the disk did not confirm. The second touch only succeeds when it does.
    @Test func anUnconfirmedMarkIsNotDone() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.omit()
        d.names.confirms.withLock { $0 = false }
        for _ in 0..<2 {
            await r.unmark()
            #expect(r.unmarking == .unconfirmed && r.offersUnmark && r.outcome == nil)
            #expect(try d.names.load() == [])
            #expect(await !d.list.state.machines.contains { $0.id == desk })
        }
        let said = try #require(RemovalText.unmarkFailure(r.unmarking, "desk"))
        #expect(said.title == "Falta concluir a gravação")
        #expect(said.text == "desk pode já ter saído da lista manual. Tente de novo para confirmar.")
        // Another failure says nothing about the write that may have happened.
        d.site.memory.fault = .locked
        await r.unmark()
        #expect(r.unmarking == .unconfirmed && r.offersUnmark && !r.isUnmarking)
        d.site.memory.fault = nil
        d.names.confirms.withLock { $0 = true }
        await r.unmark()
        #expect(r.outcome == .unmarked(rowLeft: true) && r.unmarking == .idle && !r.offersUnmark)
    }

    // MARK: Remover

    @Test func theQuestionListsOnlyWhatExists() async throws {
        let d = try await Desk(), r = d.removal!
        d.unattributed = 1
        d.sessions = 2
        try await d.opened()
        var sheet = try d.sheet()
        #expect(sheet.title == "Remover \(desk.name)?" && sheet.notice == nil && sheet.actions == [.cancel, .remove])
        #expect(sheet.paragraphs == ["Ela não apareceu na última consulta, respondida por \(first.name) há 3 min. Isso não prova que ela deixou de existir."])
        #expect(sheet.losses == ["opções", "identidade salva", "textos não salvos"])
        #expect(sheet.sessions == "As 2 sessões abertas nela serão encerradas.")
        #expect(sheet.stays?.hasPrefix("1 rascunho que o Tailterm não consegue ler.") == true)
        r.close()
        #expect(r.shown == nil)
        // Left out or named without an identity, and nothing to erase.
        for (json, begins) in [(nobody, "Ela não apareceu"), (bare, "Ela apareceu")] {
            let empty = try await Desk()
            empty.texts = 0
            try empty.site.options.save([:])
            try await empty.search(bare)
            try await empty.search(json)
            await empty.removal.open()
            sheet = try empty.sheet()
            #expect(sheet.losses.isEmpty && sheet.paragraphs.count == 2 && sheet.paragraphs[0].hasPrefix(begins))
            #expect(sheet.paragraphs[1] == "Se remover, ela sai da lista.")
        }
        let typed = try await Desk("nas")
        try typed.site.options.save([:])
        typed.texts = 0
        typed.sessions = 1
        await typed.removal.open()
        sheet = try typed.sheet(repeated: true)
        #expect(sheet.title == "Remover nas?" && sheet.place == "Conecta por nas" && sheet.paragraphs == ["Ela sai da lista."])
        #expect(sheet.losses.isEmpty && sheet.stays == nil && sheet.sessions == "A sessão aberta nela será encerrada.")
        #expect(try typed.sheet().place == nil)
        await typed.removal.remove()
        #expect(typed.removal.outcome == .removed)
    }

    @Test func removalErasesWhatItSaid() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.opened()
        await r.remove()
        #expect(r.outcome == .removed && r.shown == nil && d.erasures.withLock { $0 } == 1)
        #expect(try d.names.load() == [] && d.site.options.load() == [:])
        #expect(RemovalText.removed(desk.name) == "\(desk.name) foi removida")
    }

    @Test func draftsThatCannotBeVerifiedHideRemover() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.omit()
        for hide in [{ d.uncertain = 1 }, { d.unreadable = 1 }, { d.readable = false }] {
            (d.uncertain, d.unreadable, d.readable) = (0, 0, true)
            hide()
            await r.refresh()
            #expect(r.offer == .blocked && r.offersUnmark)
            await r.open()
            #expect(r.shown == nil)
        }
        (d.uncertain, d.unreadable, d.readable, d.unattributed) = (0, 0, true, 3)
        await r.refresh()
        #expect(r.offer == .remove)
        // They appear while the question is open.
        await r.open()
        d.uncertain = 1
        await r.remove()
        #expect(try r.step == .failed && d.intact)
    }

    /// HM31, with the search that arrives alone and the one that only the last touch finds.
    @Test func aSearchThatNamesItErasesNothing() async throws {
        for touch in [false, true] {
            let d = try await Desk(), r = d.removal!
            try await d.opened()
            try d.reply.save(named)
            await d.list.refresh()
            if touch { await r.remove() } else { await r.refresh() }
            #expect(try r.step == .appeared(erased: false, informed: true) && d.intact)
            let sheet = try d.sheet()
            #expect(sheet.title == "\(desk.name) apareceu na consulta" && sheet.paragraphs == ["Nada foi apagado."] && sheet.actions == [.close])
            // Left out again: the notice stays, and nothing removes from it.
            try await d.search(nobody)
            await r.remove()
            #expect(try r.step == .appeared(erased: false, informed: true) && d.intact)
            r.close()
            #expect(r.shown == nil && r.offer == .remove)
        }
    }

    /// The last search named it, and brought no key to tell who it is.
    @Test func withoutAnIdentityTheSheetSaysThatItAppeared() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.search(bare)
        await r.open()
        var sheet = try d.sheet()
        #expect(sheet.title == "Remover \(desk.name)?" && sheet.actions == [.cancel, .remove])
        #expect(sheet.paragraphs == ["Ela apareceu na última consulta, respondida por \(first.name) há 3 min, mas sem identidade para conferir."])
        #expect(sheet.losses == ["opções", "textos não salvos"])
        // Left out and named again: each time the paragraph is another, and the touch erases nothing.
        for (json, begins) in [(nobody, "Ela não apareceu"), (bare, "Ela apareceu")] {
            try d.reply.save(json)
            await d.list.refresh()
            await r.remove()
            sheet = try d.sheet()
            #expect(try r.step == .question && r.changed == .deciding && d.intact)
            #expect(sheet.notice == "Algo mudou enquanto você decidia. Confira de novo." && sheet.paragraphs[0].hasPrefix(begins))
        }
        // The key comes before the touch.
        try d.reply.save(named)
        await d.list.refresh()
        await r.remove()
        sheet = try d.sheet()
        #expect(try r.step == .appeared(erased: false, informed: true) && d.intact)
        #expect(sheet.title == "A consulta agora informa a identidade de \(desk.name)")
        #expect(sheet.paragraphs == ["Nada foi apagado."] && sheet.actions == [.close])
        r.close()
        try await d.search(bare)
        await r.open()
        await r.remove()
        #expect(r.outcome == .removed)
    }

    @Test func aKeyInTheMiddleStopsTheRest() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.search(bare)
        await r.open()
        try d.reply.save(named)
        let list = d.list
        d.erasing.withLock { $0 = { await list.refresh() } }
        await r.remove()
        let sheet = try d.sheet()
        #expect(sheet.title == "A consulta agora informa a identidade de \(desk.name)")
        #expect(sheet.paragraphs == ["A remoção parou. Parte do que havia dela pode já ter sido apagada deste aparelho."])
        #expect(try d.names.load() == [desk.name] && d.site.options.load() == [desk: owner])
    }

    /// It answered for itself, without a key. The row would still be there after Remover.
    @Test func aRowWithoutAKeyIsNotRemoved() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.search(bare)
        await r.open()
        try await d.search(own)
        #expect(r.offersUnmark && r.offer == .no && r.row == .stays && !r.canRemove)
        // No identity came, so the title does not say that one did.
        var sheet = try d.sheet()
        #expect(sheet.title == "A consulta agora oferece \(desk.name) para conexão")
        #expect(try sheet.paragraphs == ["Nada foi apagado."] && sheet.actions == [.close] && d.intact)
        // The sheet said that it was left out: it just appeared.
        let left = try await Desk()
        try await left.opened()
        try await left.search(own)
        sheet = try left.sheet()
        #expect(try sheet.title == "\(desk.name) apareceu na consulta" && sheet.paragraphs == ["Nada foi apagado."] && left.intact)
        // The same row, with the texts already gone.
        let stopped = try await Desk(), list = stopped.list
        try await stopped.search(bare)
        await stopped.removal.open()
        try stopped.reply.save(own)
        stopped.erasing.withLock { $0 = { await list.refresh() } }
        await stopped.removal.remove()
        sheet = try stopped.sheet()
        #expect(sheet.title == "A consulta agora oferece \(desk.name) para conexão")
        #expect(sheet.paragraphs == ["A remoção parou. Parte do que havia dela pode já ter sido apagada deste aparelho."])
    }

    /// "A identidade de … mudou" only sends to Remover when it is there.
    @Test func theOtherIdentitySendsToRemoverOnlyWhenItIsThere() async throws {
        let d = try await Desk(), r = d.removal!
        #expect(r.canRemove)
        try await d.search(named)
        #expect(!r.canRemove)
        try await d.search(nobody)
        #expect(r.canRemove)
        d.uncertain = 1
        await r.refresh()
        #expect(!r.canRemove)
        d.uncertain = 0
        try d.site.seeds.save([first.name, desk.name])
        await r.refresh()
        #expect(r.offer == .remove && !r.canRemove)
        #expect(RemovalText.reinstalled(canRemove: true) == "Se você a reinstalou, remova-a e adicione de novo.")
        #expect(RemovalText.reinstalled(canRemove: false) == nil)
    }

    /// Another window removes the Machine and adds it again while a sheet about the first one is open.
    @Test func theKeysOfARowNeverComeFromTheNextRegistration() async throws {
        let d = try await Desk(), machine = id(desk.name)
        func row() async throws -> Machine { try #require(await d.list.state.machines.first { $0.id == machine }) }
        func trust(_ key: HostKeyBlob) async throws {
            let attempt = try await d.trust.begin(for: machine, scene: UUID())
            try await d.trust.accept(key, for: attempt, unless: { false })
        }
        try await trust(a)
        let touched = try await row()
        #expect(await d.trust.savedKeys(of: machine, as: touched.mark) == [a])
        #expect(await d.trust.savedKeys(of: machine, as: nil) == [])
        #expect(await d.trust.savedKeysIfCurrent(of: machine, as: touched.mark) == [a])
        #expect(await d.trust.savedKeysIfCurrent(of: machine, as: nil) == nil)
        try await d.list.remove(d.list.removal(of: machine)) { _, _ in }
        try await d.list.addManual(desk.name)
        try await trust(b)
        #expect(await d.trust.savedKeys(of: machine, as: touched.mark) == [])
        #expect(await d.trust.savedKeysIfCurrent(of: machine, as: touched.mark) == nil)
        #expect(await d.trust.savedKeys(of: machine, as: try await row().mark) == [b])
        #expect(await d.trust.savedKeysIfCurrent(of: machine, as: try await row().mark) == [b])
    }

    /// The mark left without confirmation, and another window added the name again.
    @Test func anUnconfirmedMarkNeverTakesTheNextOne() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.omit()
        d.names.confirms.withLock { $0 = false }
        await r.unmark()
        #expect(r.unmarking == .unconfirmed)
        d.names.confirms.withLock { $0 = true }
        try await d.list.addManual(desk.name)
        await r.unmark()
        #expect(try r.unmarking == .idle && r.outcome == nil && d.names.load() == [desk.name])
        // Seen before the touch, the doubt about the mark that left goes away by itself.
        d.names.confirms.withLock { $0 = false }
        await r.unmark()
        #expect(r.unmarking == .unconfirmed)
        d.names.confirms.withLock { $0 = true }
        try await d.list.addManual(desk.name)
        await r.refresh()
        #expect(r.unmarking == .idle && r.offersUnmark)
    }

    @Test func aChangeIsReadBeforeItIsErased() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.opened()
        let changes: [() throws -> Void] = [{ d.texts = 3 }, { d.sessions = 1 }, { d.unattributed = 1 }, { try d.site.options.save([:]) }]
        for change in changes {
            let revision = r.revision
            try change()
            await r.remove()
            #expect(r.step == .question && r.changed == .deciding && r.revision > revision && d.erasures.withLock { $0 } == 0)
            #expect(try d.sheet().notice == "Algo mudou enquanto você decidia. Confira de novo.")
        }
        // Fewer Sessions is nothing more to lose.
        d.sessions = 0
        let revision = r.revision
        await r.refresh()
        #expect(r.revision == revision)
        // A draft typed between the last reading and the erasure. It is a change, and not a failure.
        d.erasing.withLock { $0 = { throw TrustError.stale } }
        await r.remove()
        #expect(r.step == .question && r.changed == .deciding && r.revision > revision && d.erasures.withLock { $0 } == 0)
        #expect(try d.sheet().actions == [.cancel, .remove])
        d.erasing.withLock { $0 = nil }
        // Nothing was erased, so a failure now says that too.
        d.readable = false
        await r.remove()
        #expect(r.step == .failed)
        d.readable = true
        await r.remove()
        #expect(r.outcome == .removed)
    }

    /// Edited in another window, or one left and another came: as many texts as in the question.
    @Test func aTextWrittenAgainIsAskedAbout() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.opened()
        let revision = r.revision
        d.edition = 1
        await r.remove()
        #expect(r.step == .question && r.changed == .deciding && r.revision > revision && r.outcome == nil)
        #expect(d.texts == 2 && d.erasures.withLock { $0 } == 0)
        await r.remove()
        #expect(r.outcome == .removed && d.erasures.withLock { $0 } == 1)
    }

    /// The list changes between the touch and its task. The person never read what is asked now.
    @Test func aTouchOnTheQuestionBeforeErasesNothing() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.opened()
        let seen = r.revision
        d.edition = 1
        await r.refresh()
        await r.remove(seen)
        #expect(r.step == .question && r.changed == .deciding && r.shown != nil && r.outcome == nil)
        #expect(try d.names.load() == [desk.name] && d.erasures.withLock { $0 } == 0)
        await r.remove(r.revision)
        #expect(r.outcome == .removed && d.erasures.withLock { $0 } == 1)
    }

    @Test func aFailureThatErasedNothingSaysSo() async throws {
        let d = try await Desk(), r = d.removal!
        d.texts = 0
        try await d.opened()
        d.site.options.failReads.withLock { $0 = true }
        await r.remove()
        d.site.options.failReads.withLock { $0 = false }
        #expect(try r.step == .failed && d.names.load() == [desk.name] && d.site.options.load() == [desk: owner])
        let sheet = try d.sheet()
        #expect(sheet.title == "Não foi possível remover \(desk.name)" && sheet.paragraphs == ["Nada foi apagado."])
        #expect(sheet.actions == [.close, .retry])
        // The drafts fail, and there were none to erase.
        d.erasing.withLock { $0 = { throw StorageFailure.save } }
        await r.remove()
        #expect(try r.step == .failed && d.names.load() == [desk.name])
        d.erasing.withLock { $0 = nil }
        // Trying again reads first: now it is a Seed too.
        try d.site.seeds.save([first.name, desk.name])
        await r.remove()
        #expect(r.step == .seed)
    }

    /// The drafts, the rest and the list each stop halfway. The same button finishes.
    @Test(arguments: ["drafts", "options", "trust", "manual"])
    func anInterruptedRemovalSaysThatItDidNotFinish(_ step: String) async throws {
        let d = try await Desk(), r = d.removal!
        try await d.opened()
        func fail(_ value: Bool) {
            switch step {
            case "drafts":
                let failing: @Sendable () async throws -> Void = { throw StorageFailure.save }
                d.erasing.withLock { $0 = value ? failing : nil }
            case "options": d.site.options.failWrites.withLock { $0 = value }
            case "trust": d.site.memory.failWrites = value
            default: d.names.fails.withLock { $0 = value }
            }
        }
        fail(true)
        await r.remove()
        #expect(r.step == .unfinished)
        let sheet = try d.sheet()
        #expect(sheet.title == "A remoção de \(desk.name) não terminou" && sheet.actions == [.close, .finish])
        #expect(sheet.actions.map(RemovalText.label) == ["Fechar", "Terminar remoção"])
        #expect(sheet.paragraphs == ["Parte do que havia dela pode já ter sido apagada deste aparelho. Tente terminar a remoção."])
        #expect(await d.list.state.machines.contains { $0.id == desk })
        let revision = r.revision
        await r.remove()
        #expect(r.step == .unfinished && r.revision > revision)
        #expect(try d.sheet().notice == "Ainda não foi possível.")
        #expect(try d.sheet().actions == [.close, .finish])

        // Failing before the first change of a new attempt does not bring back what is gone.
        d.readable = false
        await r.remove()
        #expect(r.step == .unfinished)
        d.readable = true
        fail(false)
        await r.remove()
        #expect(r.outcome == .removed)
        #expect(try d.names.load() == [] && d.site.options.load() == [:])
    }

    @Test func anotherWindowFinishesAnInterruptedRemoval() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.opened()
        d.names.fails.withLock { $0 = true }
        await r.remove()
        #expect(r.step == .unfinished && r.shown != nil)

        d.names.fails.withLock { $0 = false }
        try await d.list.remove(d.list.removal(of: desk)) { _, _ in }
        await r.refresh()
        #expect(r.outcome == .gone && r.shown == nil)
        #expect(await !d.list.state.machines.contains { $0.id == desk })
    }

    @Test(arguments: [false, true])
    func takingOutTheManualMarkDoesNotFinishAnInterruptedRemoval(_ optionsRemain: Bool) async throws {
        let d = try await Desk(), r = d.removal!
        if optionsRemain {
            try await d.search(bare)
            await r.open()
        } else {
            try await d.opened()
        }
        d.site.options.failWrites.withLock { $0 = optionsRemain }
        d.site.memory.failWrites = !optionsRemain
        await r.remove()
        try #require(r.step == .unfinished)
        try await d.list.removeManualMark(d.list.removal(of: desk))
        await r.refresh()
        #expect(r.outcome == nil && r.shown != nil && r.step == .unfinished)
        #expect(await !d.list.state.machines.contains { $0.id == desk })
        let sheet = try d.sheet()
        #expect(sheet.actions == [.close, .finish])
        #expect(sheet.paragraphs == ["Parte do que havia dela pode já ter sido apagada deste aparelho. Tente terminar a remoção."])
        let remainder = try await d.list.removal(of: desk)
        #expect(remainder.hasOptions == optionsRemain && remainder.hasIdentity == !optionsRemain && !remainder.isManual)

        d.site.options.failWrites.withLock { $0 = false }
        d.site.memory.failWrites = false
        await r.remove()
        #expect(r.outcome == .removed)
        let finished = try await d.list.removal(of: desk)
        #expect(!finished.hasIdentity && !finished.hasOptions)
    }

    @Test func removalWaitsWhenTheOldCacheCannotBeInvalidated() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.search(named)
        d.site.cache.failWrites.withLock { $0 = true }
        d.site.cache.failInvalidation.withLock { $0 = true }
        try await d.search(nobody)
        await r.open()
        await r.remove()
        #expect(r.step == .cachePending && r.outcome == nil)
        let notice = try d.sheet()
        #expect(notice.title == "A remoção de \(desk.name) não terminou")
        #expect(notice.paragraphs == ["Parte do que havia dela pode já ter sido apagada deste aparelho. "
                                      + "Falta gravar a mudança na lista de máquinas. Se continuar, verifique o espaço livre."])
        #expect(notice.actions.map(RemovalText.label) == ["Fechar", "Terminar remoção"])
        #expect(try d.names.load() == [desk.name])

        try await d.list.removeManualMark(d.list.removal(of: desk))
        await r.refresh()
        try #require(r.step == .cachePending && r.outcome == nil && r.shown != nil)
        let revision = r.revision
        await r.remove()
        #expect(r.step == .cachePending && r.revision > revision)
        #expect(try d.sheet().notice == "Ainda não foi possível.")
        #expect(r.outcome == nil && r.shown != nil)

        func reopened() -> MachineList {
            let site = d.site
            let trust = TrustStore(testing: site.memory, registrations: MachineRegistrations(store: site.ledger),
                                   manual: d.names, cache: site.cache)
            let stores = MachineStores(trust: trust, recent: site.recent, options: site.options, seeds: site.seeds)
            return site.list(stores, reply: Memory())
        }
        // The archive still exists. The durable removal mark hides the stale row offline.
        #expect(try d.site.cache.load()?.machines.contains { $0.id == desk } == true)
        let offline = reopened()
        #expect(await !offline.state.machines.contains { $0.id == desk })
        await offline.refresh()
        #expect(await !offline.state.machines.contains { $0.id == desk })

        d.site.cache.failInvalidation.withLock { $0 = false }
        await r.remove()
        #expect(r.outcome == .removed)
        #expect(try d.site.cache.load() == nil)
        let finished = reopened()
        await finished.refresh()
        #expect(await !finished.state.machines.contains { $0.id == desk })
    }

    @Test func finishingNeverErasesWhatCameAfter() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.opened()
        d.names.fails.withLock { $0 = true }
        await r.remove()
        #expect(r.step == .unfinished && d.erasures.withLock { $0 } == 1)
        d.names.fails.withLock { $0 = false }
        d.texts = 5
        await r.remove()
        #expect(r.step == .question && r.changed == .afterPart && d.erasures.withLock { $0 } == 1)
        // The new texts are in the list, so the line above it cannot say that the texts are gone.
        #expect(try d.sheet().notice == part && d.sheet().losses == ["textos não salvos"])
        // What is gone stays gone in what the sheet says next.
        try await d.search(named)
        #expect(r.step == .appeared(erased: true, informed: true))
        #expect(try d.sheet().paragraphs == ["A remoção parou. Parte do que havia dela pode já ter sido apagada deste aparelho."])
    }

    /// Fewer than what was shown, and still new: one text, or Options saved again.
    @Test(arguments: ["text", "options"]) func whatComesBackIsAskedAgain(_ what: String) async throws {
        let d = try await Desk(), r = d.removal!
        try await d.opened()
        d.names.fails.withLock { $0 = true }
        await r.remove()
        d.names.fails.withLock { $0 = false }
        #expect(r.step == .unfinished)
        if what == "text" { (d.texts, d.edition) = (1, 1) } else { try d.site.options.save([desk: owner]) }
        await r.remove()
        #expect(try r.step == .question && r.changed == .afterPart && d.names.load() == [desk.name] && d.erasures.withLock { $0 } == 1)
        await r.remove()
        #expect(r.outcome == .removed)
    }

    /// It stopped at the drafts, and another window saved other Options.
    @Test func optionsSavedAfterAnInterruptionAreAskedAgain() async throws {
        let d = try await Desk(), r = d.removal!
        try await d.opened()
        let failing: @Sendable () async throws -> Void = { throw StorageFailure.save }
        d.erasing.withLock { $0 = failing }
        await r.remove()
        #expect(r.step == .unfinished)
        d.erasing.withLock { $0 = nil }
        let other = MachineOptions(loginUser: "other")
        try d.site.options.save([desk: other])
        await r.remove()
        // Nobody knows whether the texts are gone: the drafts themselves failed.
        #expect(try r.step == .question && r.changed == .afterPart && d.site.options.load() == [desk: other])
        #expect(try d.sheet().notice == part)
    }

    /// With the texts already gone, another window saved something. It is never erased without being shown.
    @Test(arguments: ["options", "seed", "manual"]) func whatChangesDuringTheRemovalIsShownFirst(_ what: String) async throws {
        let d = try await Desk(), r = d.removal!, site = d.site, list = d.list
        let other = MachineOptions(loginUser: "other")
        try site.options.save([:])
        try await d.opened()
        d.erasing.withLock {
            $0 = {
                switch what {
                case "options": try site.options.save([desk: other])
                case "seed": try site.seeds.save([first.name, desk.name])
                default: try await list.removeManualMark(list.removal(of: desk))
                }
            }
        }
        await r.remove()
        d.erasing.withLock { $0 = nil }
        switch what {
        case "options":
            var sheet = try d.sheet()
            #expect(r.step == .question && r.changed == .afterTexts && sheet.actions == [.cancel, .remove])
            #expect(sheet.notice == "Algo mudou durante a remoção. Os textos não salvos já foram apagados. Confira o que falta.")
            #expect(sheet.losses == ["opções", "identidade salva"])
            #expect(try site.options.load() == [desk: other] && d.names.load() == [desk.name])
            // Without texts there is nothing to say about them.
            r.close()
            await r.open()
            sheet = try d.sheet()
            #expect(r.step == .question && sheet.notice == nil)
            await r.remove()
            #expect(try r.outcome == .removed && site.options.load() == [:])
        case "seed":
            #expect(try r.step == .seed && d.sheet().notice == "Os textos não salvos já foram apagados.")
            #expect(try d.names.load() == [desk.name])
        default: #expect(r.outcome == .gone && r.shown == nil)
        }
    }

    /// Only the texts are gone, and another one came. The sentence tells the two apart.
    @Test func aNewTextIsNotTheOneThatIsGone() async throws {
        let d = try await Desk(), r = d.removal!, site = d.site
        try await d.opened()
        d.erasing.withLock { $0 = { try site.options.save([desk: MachineOptions(loginUser: "other")]) } }
        await r.remove()
        d.erasing.withLock { $0 = nil }
        #expect(try r.changed == .afterTexts && !d.sheet().losses.contains("textos não salvos"))
        (d.texts, d.edition) = (1, 1)
        await r.refresh()
        let sheet = try d.sheet()
        #expect(sheet.notice == "Algo mudou durante a remoção. Os textos não salvos de antes já foram apagados, e há texto novo. Confira o que falta.")
        #expect(r.changed == .afterTexts && sheet.losses == ["opções", "identidade salva", "textos não salvos"])
    }

    /// It stopped at the Options or at the identity. Without texts too, "enquanto você decidia" would be false.
    @Test(arguments: [0, 2]) func whatStoppedPastTheTextsSaysThatPartMayBeGone(_ texts: Int) async throws {
        let d = try await Desk(), r = d.removal!
        d.texts = texts
        try await d.opened()
        d.site.options.failWrites.withLock { $0 = true }
        await r.remove()
        d.site.options.failWrites.withLock { $0 = false }
        #expect(r.step == .unfinished)
        try d.site.options.save([desk: MachineOptions(loginUser: "other")])
        await r.remove()
        #expect(try r.step == .question && r.changed == .afterPart && d.sheet().notice == part)
        #expect(try d.sheet().losses == ["opções", "identidade salva"])
        try d.site.seeds.save([first.name, desk.name])
        await r.refresh()
        #expect(try r.step == .seed && d.sheet().notice == "Parte do que havia dela pode já ter sido apagada.")
    }

    /// There were no texts: the change is said without them.
    @Test func aChangeWithoutTextsSaysNothingAboutThem() async throws {
        let d = try await Desk()
        let r = d.removal!, site = d.site
        d.texts = 0
        try await d.opened()
        d.erasing.withLock { $0 = { try site.options.save([desk: MachineOptions(loginUser: "other")]) } }
        await r.remove()
        #expect(try r.step == .question && d.sheet().notice == "Algo mudou enquanto você decidia. Confira de novo.")
    }

    /// It failed, and in the same moment another window saved something. "Terminar remoção" asks about it.
    @Test func finishingAsksAboutWhatCameWithTheFailure() async throws {
        let d = try await Desk()
        let r = d.removal!, site = d.site
        let other = MachineOptions(loginUser: "other")
        try await d.opened()
        d.erasing.withLock {
            $0 = {
                try site.options.save([desk: other])
                throw StorageFailure.save
            }
        }
        await r.remove()
        #expect(r.step == .unfinished)
        d.erasing.withLock { $0 = nil }
        await r.remove()
        #expect(try r.step == .question && r.changed != nil && site.options.load() == [desk: other])
        #expect(try d.sheet().losses.contains("opções"))
    }

    /// "Fechar" is there in both cases, and Options then shows what is saved, unless something is being edited.
    @Test(arguments: ["unfinished", "unconfirmed"]) func closingLeavesOptionsWithWhatIsSaved(_ step: String) async throws {
        let d = try await Desk(), r = d.removal!
        let before = try await d.list.editOptions(for: desk)
        var editing = before
        editing.autoTmux = true
        #expect(before.loginUser == "owner")
        try await d.opened()
        if step == "unfinished" { d.names.fails.withLock { $0 = true } } else { d.names.confirms.withLock { $0 = false } }
        await r.remove()
        #expect(r.step == (step == "unfinished" ? .unfinished : .unconfirmed))
        #expect(try d.sheet().actions.contains(.close))
        r.close()
        #expect(r.shown == nil && r.outcome == nil && r.offer == .remove)
        #expect(await r.reread(editing).autoTmux)
        #expect(await r.reread(editing).loginUser == "owner")
        // Also with just the exit from the list to confirm: nothing is saved for it any more.
        let after = await r.reread(before)
        #expect(!after.isDirty && after.loginUser == "")
        d.names.fails.withLock { $0 = false }
        d.names.confirms.withLock { $0 = true }
        await r.open()
        await r.remove()
        #expect(r.outcome == .removed)
    }

    /// Closing the sheet neither forgets what is gone nor hides how to finish.
    @Test func closingDoesNotForgetWhatWasErased() async throws {
        let d = try await Desk()
        let r = d.removal!
        try await d.opened()
        d.names.fails.withLock { $0 = true }
        await r.remove()
        d.names.fails.withLock { $0 = false }
        r.close()
        await r.open()
        #expect(r.step == .question)
        try await d.search(named)
        #expect(r.step == .appeared(erased: true, informed: true))
        let last = try await Desk()
        try await last.opened()
        last.names.confirms.withLock { $0 = false }
        await last.removal.remove()
        last.removal.close()
        #expect(last.removal.offer == .remove)
        await last.removal.open()
        #expect(last.removal.step == .unconfirmed)
        last.names.confirms.withLock { $0 = true }
        await last.removal.remove()
        #expect(last.removal.outcome == .removed)
    }

    /// A search arrives while the drafts are being erased.
    @Test func aSearchInTheMiddleStopsTheRest() async throws {
        let d = try await Desk()
        let r = d.removal!
        try await d.opened()
        try d.reply.save(named)
        let list = d.list
        d.erasing.withLock { $0 = { await list.refresh() } }
        await r.remove()
        #expect(r.step == .appeared(erased: true, informed: true))
        #expect(try d.names.load() == [desk.name] && d.site.options.load() == [desk: owner])
        try await d.trust.check(desk, a)
    }

    /// The drafts fail halfway, and by then a search had named it.
    @Test func aSearchAndAFailureTogetherSayWhatIsGone() async throws {
        let d = try await Desk()
        let r = d.removal!, list = d.list
        try await d.opened()
        try d.reply.save(named)
        d.erasing.withLock {
            $0 = {
                await list.refresh()
                throw StorageFailure.save
            }
        }
        await r.remove()
        #expect(r.step == .appeared(erased: true, informed: true))
    }

    @Test func theLastWriteWithoutConfirmationIsFinishedByTheSameButton() async throws {
        let d = try await Desk()
        let r = d.removal!
        try await d.opened()
        d.names.confirms.withLock { $0 = false }
        for _ in 0..<2 {
            await r.remove()
            #expect(try r.step == .unconfirmed && r.outcome == nil && d.names.load() == [])
            #expect(try d.sheet().paragraphs == ["Ela pode já ter saído da lista. Termine para confirmar."])
            #expect(try d.sheet().actions == [.close, .finish])
            // The row is gone, and the notice stays.
            await r.refresh()
            #expect(r.step == .unconfirmed && r.shown != nil)
        }
        d.names.confirms.withLock { $0 = true }
        await r.remove()
        #expect(r.outcome == .removed && r.shown == nil)
    }

    /// The name already left the file: no later failure may say that it is still in the list.
    @Test func aLaterFailureKeepsTheDoubt() async throws {
        let d = try await Desk()
        let r = d.removal!, memory = d.site.memory
        try await d.opened()
        d.names.confirms.withLock { $0 = false }
        // Not even what was left can be read right after.
        d.names.onDoubt.withLock { $0 = { memory.fault = .locked } }
        await r.remove()
        #expect(r.step == .unconfirmed)
        memory.fault = nil
        let failing: @Sendable () async throws -> Void = { throw StorageFailure.load }
        d.erasing.withLock { $0 = failing }
        await r.remove()
        #expect(r.step == .unconfirmed && r.outcome == nil)
        d.erasing.withLock { $0 = nil }
        d.names.confirms.withLock { $0 = true }
        await r.remove()
        #expect(r.outcome == .removed)
    }

    @Test func anotherWindowThatFinishedClosesTheQuestion() async throws {
        let d = try await Desk()
        let r = d.removal!
        try await d.opened()
        try await d.list.remove(d.list.removal(of: desk)) { _, _ in }
        await r.refresh()
        #expect(r.outcome == .gone && r.shown == nil)
    }

    // MARK: Another window took it out, with the sheet open

    @Test func anEditOfARemovedMachineCannotBeSaved() async throws {
        let d = try await Desk()
        let r = d.removal!
        try await d.opened()
        try await d.list.remove(d.list.removal(of: desk)) { _, _ in }
        await r.refresh()
        #expect(r.outcome == .gone && r.shown == nil)
        #expect(await r.afterGone(editing: true) == .removed)
        let alert = EditingText.removed(desk.name)
        #expect(alert.title == "\(desk.name) não está mais na lista" && alert.text == "Suas alterações não foram salvas." && alert.actions == [.close])
    }

    @Test func anEditOfAMachineOnlyTakenOutCanStillBeSaved() async throws {
        let d = try await Desk()
        let r = d.removal!
        try await d.opened()
        var draft = try await d.list.editOptions(for: desk)
        draft.loginUser = "piloto"
        try await d.list.removeManualMark(d.list.removal(of: desk))
        await r.refresh()
        #expect(r.outcome == .gone && r.shown == nil)
        #expect(await r.afterGone(editing: true) == .ask)
        #expect(RemovalText.discarding(left: desk.name) == "\(desk.name) já saiu da lista. O que você mudou nas opções não foi salvo.")
        try await d.list.save(draft)
        let saved = try d.site.options.load()?[desk]
        #expect(saved?.loginUserOverride == "piloto")
        // It came back by hand, and the same happens again: the window hears about it again.
        try await d.list.addManual(desk.name)
        await r.open()
        #expect(r.step == .question && r.outcome == nil)
        try await d.list.removeManualMark(d.list.removal(of: desk))
        await r.refresh()
        #expect(r.outcome == .gone)
    }

    @Test(arguments: [true, false]) func withoutAnEditOptionsCloses(_ removed: Bool) async throws {
        let d = try await Desk(), r = d.removal!
        try await d.opened()
        let now = try await d.list.removal(of: desk)
        if removed { try await d.list.remove(now) { _, _ in } } else { try await d.list.removeManualMark(now) }
        await r.refresh()
        #expect(r.outcome == .gone)
        #expect(await r.afterGone(editing: false) == .leave)
        #expect(EditingText.left(desk.name) == "\(desk.name) não está mais na lista")
    }

    // MARK: HM32

    @Test func aSeedOnlyGivesDirections() async throws {
        let d = try await Desk()
        let r = d.removal!
        try await d.omit()
        try d.site.seeds.save([desk.name])
        await r.open()
        #expect(r.step == .seed)
        var sheet = try d.sheet()
        #expect(sheet.title == "\(desk.name) também é máquina de consulta" && sheet.actions == [.cancel, .openSeeds])
        #expect(sheet.paragraphs == [
            "Tire-a primeiro de Máquinas de consulta. Depois, volte aqui para remover. Até lá, a identidade dela continua salva.",
            "Adicione outra antes, para a lista continuar funcionando.",
        ])
        await r.remove()
        #expect(try r.step == .seed && d.intact)
        // Coming back asks, and removes nothing by itself.
        try d.site.seeds.save([first.name])
        await r.refresh()
        #expect(try r.step == .question && r.changed == nil && d.intact)
        r.close()
        let linked = Removal(machine: desk, presence: .omitted, answer: nil, seed: .init(names: ["desk", desk.name], isOnlySeed: false),
                             isManual: true, addition: 1, mark: IdentityMark(epoch: nil, all: 0, own: 0), options: owner, keys: [:],
                             sighting: nil, isInformed: false)
        sheet = RemovalText.sheet(.seed, RemovalFacts(removal: linked, drafts: .init(), sessions: 0), changed: nil, repeated: false, now: .now)
        #expect(sheet.paragraphs.last == "Ela está lá como desk.")
    }

    // MARK: Focus

    @Test func theRowBelowIsNext() async throws {
        let list = Stores.full().list { _ in
            #"{"Self":{},"Peer":{"0":{"DNSName":"a.t.ts.net","OS":"linux","Online":true,"sshHostKeys":["x"]},"1":{"DNSName":"b.t.ts.net","OS":"linux","Online":true,"sshHostKeys":["x"]},"2":{"DNSName":"c.t.ts.net","OS":"linux","Online":false,"sshHostKeys":["x"]}}}"#
        }
        await list.refresh()
        let state = await list.state
        var browser = MachineBrowser()
        #expect(browser.row(after: id("a.t.ts.net"), in: state) == "b.t.ts.net")
        // The closed group hides the one after it.
        #expect(browser.row(after: id("b.t.ts.net"), in: state) == nil)
        browser.offlineExpanded = true
        #expect(browser.row(after: id("b.t.ts.net"), in: state) == "c.t.ts.net")
        #expect(browser.row(after: id("c.t.ts.net"), in: state) == nil && browser.row(after: id("z"), in: state) == nil)
    }
}
