import Access
import FileBrowser
import FileListing
@testable import Machines
import Testing
@testable import Tailterm

private func path(_ text: String) -> RemotePath { RemotePath(bytes: Array(text.utf8)) }

/// The strip exactly as the screen builds it.
@MainActor private func strip(_ model: FilesModel, _ login: FilesLogin) -> FilesNotice? {
    var ending: ConnectionEnding?
    if case .ended(let end) = login.window.phase { ending = end }
    return FilesNotice(model.state, machine: "aurora", cause: login.window.filesCause, ending: ending)
}

@Suite struct FilesNoticeTests {
    @MainActor @Test func lostFilesAreNotAMachineWithoutSFTP() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        tree["/demo/Notas"] = .folder
        access.transport.script.files = tree
        let login = FilesLogin(machine: Machine(manual: "aurora"), access: access)
        let target = Target(machine: MachineID("aurora")!, loginUser: "demo", mark: nil)
        let model = FilesModel(target: target) { _, report in await login.open(report: report) }
        defer { model.close() }
        let deadline = ContinuousClock.now + .seconds(8)
        func wait(_ phase: BrowserState.Phase) async throws {
            while model.state.phase != phase, ContinuousClock.now < deadline { await Task.yield() }
            try #require(model.state.phase == phase)
        }
        await model.perform(.start)
        try await wait(.ready)
        #expect(strip(model, login) == nil)
        let row = try #require(model.rows.first)
        await model.perform(.open(row.entry, in: path("/demo")))
        while model.state.folder != path("/demo/Notas"), ContinuousClock.now < deadline { await Task.yield() }

        tree.fail("/demo/Notas", .filesUnavailable)
        await model.perform(.refresh)
        try await wait(.ended(.sftpLost))
        let lost = try #require(strip(model, login))
        #expect(lost.title == "O acesso aos arquivos de aurora caiu")
        #expect(lost.target == "Pasta «/demo/Notas»")
        #expect(lost.text == "Reconecte para continuar.")
        #expect(lost.action == .reconnect("Reconectar"))

        tree.fail("/demo/Notas", nil)
        await model.perform(.reconnect)
        try await wait(.ready)
        #expect(model.state.folder == path("/demo/Notas"))
        #expect(strip(model, login) == nil)

        tree.fail("/demo/Notas", .filesUnavailable)
        await model.perform(.refresh)
        try await wait(.ended(.sftpLost))
        access.transport.script.opening = { _ throws(SSHCode) in throw .filesUnavailable }
        await model.perform(.reconnect)
        try await wait(.ended(.sftpUnavailable))
        let none = try #require(strip(model, login))
        #expect(none.title == "Não foi possível abrir os arquivos de aurora")
        #expect(none.text?.contains("não oferece SFTP") == true)
        #expect(none.action == .close)
    }

    @Test func afterLeavingThePathFieldTheLostFolderIsTheOpenOne() {
        let state = BrowserState(phase: .ended(.sftpLost), folder: path("/demo"))
        #expect(FilesNotice(state, machine: "aurora", cause: .sftpUnavailable, ending: nil)?.target == "Pasta «/demo»")
    }

    @Test func aFolderThatCannotBeReadHasATitleAndItsPath() {
        func notice(_ error: FileError, _ phase: BrowserState.Phase = .ready) -> FilesNotice? {
            FilesNotice(BrowserState(phase: phase, folder: path("/demo"),
                                     failure: .init(target: .folder(path("/demo/Reservada")), error: error)),
                        machine: "aurora", cause: nil, ending: nil)
        }
        let denied = notice(.permission)
        #expect(denied?.title == "Sem permissão para ler")
        #expect(denied?.target == "Pasta «/demo/Reservada»")
        #expect(denied?.text == nil)
        #expect(denied?.action == .retry)
        #expect(denied?.spoken == "Sem permissão para ler\nPasta «/demo/Reservada»")
        #expect(notice(.missing)?.spoken == "Este caminho não existe\nPasta «/demo/Reservada»")
        #expect(notice(.permission, .loading)?.action == nil)
    }

    @Test func pathsShowWhatWouldBeInvisible() {
        let hostile = path("/demo/\u{202E}fdp\u{200B}\n.txt")
        #expect(hostile.text == "/demo/‹U+202E›fdp‹U+200B›␊.txt")
        #expect(hostile.component == "‹U+202E›fdp‹U+200B›␊.txt")
        #expect(hostile.bytes == Array("/demo/\u{202E}fdp\u{200B}\n.txt".utf8))
    }

    /// R9: the field keeps its error and the folder keeps its own notice, with the only retry.
    @MainActor @Test func anErrorInThePathFieldKeepsTheRetryOfTheFolder() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        tree["/Outra"] = .folder
        tree["/Outra/Reservada"] = .folder
        access.transport.script.files = tree
        let login = FilesLogin(machine: Machine(manual: "aurora"), access: access)
        let target = Target(machine: MachineID("aurora")!, loginUser: "demo", mark: nil)
        let model = FilesModel(target: target) { _, report in await login.open(report: report) }
        defer { model.close() }
        let deadline = ContinuousClock.now + .seconds(8)
        func wait(_ done: () -> Bool) async throws {
            while !done(), ContinuousClock.now < deadline { await Task.yield() }
            try #require(done())
        }
        // Without a personal folder, neither a relative path nor a tilde can be resolved.
        tree.fail(".", .permission)
        await model.perform(.start)
        try await wait { model.state.failure != nil }
        await model.perform(.editPath)
        await model.perform(.jump("Documentos"))
        try await wait { model.state.field?.error != nil }
        let home = try #require(strip(model, login))
        #expect(home.title == "Sem permissão para ler")
        #expect(home.action == .retry)

        await model.perform(.jump("/Outra"))
        try await wait { model.state.folder == path("/Outra") }
        tree.fail("/Outra/Reservada", .permission)
        await model.perform(.open(try #require(model.rows.first).entry, in: path("/Outra")))
        try await wait { model.state.failure != nil }
        await model.perform(.editPath)
        await model.perform(.jump("~"))
        try await wait { model.state.field?.error == .failed && model.state.phase == .ready }
        let folder = try #require(strip(model, login))
        #expect(folder.target == "Pasta «/Outra/Reservada»")
        #expect(folder.action == .retry)
        tree.fail("/Outra/Reservada", nil)
        await model.perform(.retry)
        try await wait { model.state.folder == path("/Outra/Reservada") }
        #expect(strip(model, login) == nil)
    }

    @Test func voiceOverHearsWhatTheRowShows() throws {
        let name = Array("contrato\u{202E}fdp.txt".utf8)
        let row = try #require(FileListing([Entry(name: name, kind: .file, size: 1)], zone: .gmt).rows.first)
        #expect(row.spokenLabel == "contrato‹U+202E›fdp.txt, arquivo, 1 byte · —")
    }
}
