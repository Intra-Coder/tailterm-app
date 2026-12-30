import FileBrowser
import FileListing
import Testing

@Test func oneVisit() async {
    let remote = MachineDouble([folder("d")])
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.start)
    #expect(await remote.calls == [.real(path(".")), .list(path("/h"))])
    #expect(await browser.state.folder == path("/h"))
    await browser.send(.back)
    await browser.send(.close)
    await browser.send(.start)
    #expect(await remote.closes == 1)
    #expect(await browser.state.phase == .closed)
    #expect(await browser.state.entries.isEmpty)
    #expect(await browser.state.folder == nil)
}

@Test func byteHistoryAndScroll() async throws {
    let bad = Entry(name: [255, 32], kind: .folder)
    let raw = RemotePath(bytes: path("/h/").bytes + bad.name)
    let remote = MachineDouble([bad, folder("� "), file(".hidden")])
    await remote.populate(raw, [folder("nested")])
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.remember(path("/h"), index: 4, offset: 12))
    await browser.send(.open(bad, in: path("/h")))
    #expect(await browser.state.folder == raw)
    #expect(await browser.state.trail == [path("/"), path("/h"), raw])
    await browser.send(.remember(raw, index: 3, offset: 9))
    await browser.send(.editPath)
    let prefill = try #require(await browser.state.field?.text)
    await browser.send(.jump(prefill))
    #expect(await browser.state.field == nil)
    #expect(await browser.state.folder == raw)
    await browser.send(.crumb(path("/")))
    #expect(await browser.state.trail == [path("/")])
    await browser.send(.back)
    #expect(await browser.state.folder == raw)
    #expect(await browser.state.position?.offset == 9)
    await browser.send(.back)
    #expect(await browser.state.position?.index == 4)
    #expect(await browser.state.entries.count == 2)
    await browser.send(.toggleHidden)
    #expect(await browser.state.entries.count == 3)
    await browser.send(.crumb(path("/h")))
    await browser.send(.refresh)
    #expect(await browser.state.position?.offset == 12)
    #expect(await browser.state.backLeavesVisit)
    await browser.send(.open(bad, in: path("/h")))
    await browser.send(.close)
    #expect(await browser.state.position == nil)
    #expect(await browser.state.trail.isEmpty)
    #expect(await remote.closes == 1)
}

@Test func jumpSyntax() async {
    let remote = MachineDouble([folder("d"), folder("notes"), folder("nome"), folder("d ")])
    await remote.populate(path("/h/d"), [folder("~nome")])
    for name in ["/h/d/~nome", "/h/nome", "/h/notes", "/h/d "] { await remote.populate(path(name), []) }
    let browser = remote.browser()
    await browser.send(.start)
    for (input, expected) in [
        (" d  ", "/h/d"), ("~nome", "/h/nome"), ("~/notes", "/h/notes"),
        (" ~nome/../d ", "/h/d"), ("~notes", "/h/notes"),
        ("../d", "/h/d"), ("~", "/h"), (" /../../h//./d/ ", "/h/d"), (".", "/h/d")
    ] {
        await browser.send(.editPath)
        await browser.send(.jump(input))
        #expect(await browser.state.folder == path(expected))
        #expect(await browser.state.field == nil)
    }
    await browser.send(.back)
    #expect(await browser.state.folder == path("/h"))
    await browser.send(.open(folder("d"), in: path("/h")))
    await browser.send(.open(folder("~nome"), in: path("/h/d")))
    #expect(await browser.state.folder == path("/h/d/~nome"))
    await browser.send(.back)
    await browser.send(.back)
    await browser.send(.open(folder("d "), in: path("/h")))
    await browser.send(.editPath)
    await browser.send(.jump("/h/d "))
    #expect(await browser.state.folder == path("/h/d "))
    #expect(await browser.state.field == nil)
    await browser.send(.back)
    #expect(await browser.state.folder == path("/h"))
}

@Test func tildeBytes() async {
    let name = [UInt8(0xff), 0x61]
    let homeChild = RemotePath(bytes: path("/h/").bytes + name)
    let listed = Entry(name: [0x7e] + name, kind: .folder)
    let literal = RemotePath(bytes: path("/h/d/").bytes + listed.name)
    let remote = MachineDouble([folder("d"), Entry(name: name, kind: .folder), folder("�a")])
    await remote.populate(path("/h/d"), [listed])
    await remote.populate(homeChild, [])
    await remote.populate(literal, [])
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.open(folder("d"), in: path("/h")))
    await browser.send(.editPath)
    await browser.send(.jump(RemotePath(bytes: listed.name)))
    #expect(await browser.state.folder == homeChild)
    #expect(await remote.calls.last == .list(homeChild))
    await browser.send(.back)
    #expect(await browser.state.folder == path("/h/d"))
    await browser.send(.open(listed, in: path("/h/d")))
    #expect(await browser.state.folder == literal)
    #expect(await remote.calls.last == .list(literal))
    await browser.send(.editPath)
    await browser.send(.jump("~nome/../d"))
    #expect(await browser.state.folder == path("/h/d"))
    #expect(await remote.calls.filter { $0 == .real(path(".")) }.count == 1)
    #expect(await remote.calls.allSatisfy { call in
        if case .stat(let candidate, _) = call {
            return candidate == path("/h") || candidate == homeChild || candidate == path("/h/d")
        }
        return true
    })
}

@Test func pathField() async {
    let remote = MachineDouble([folder("d")])
    let browser = remote.browser()
    await browser.send(.start)
    #expect(await browser.state.field == nil)
    await browser.send(.editPath)
    #expect(await browser.state.field?.text == "/h")
    #expect(await !browser.state.backLeavesVisit)
    await browser.send(.jump(" \t "))
    #expect(await remote.calls.count == 2)
    await browser.send(.jump(" absent "))
    await browser.send(.editPath)
    #expect(await browser.state.field?.text == " absent ")
    #expect(await browser.state.field?.error == .missing)
    #expect(await browser.state.failure == nil)
    #expect(await browser.state.entries == [folder("d")])
    await browser.send(.back)
    let count = await remote.calls.count
    await browser.send(.retry)
    #expect(await remote.calls.count == count)
    #expect(await browser.state.backLeavesVisit)
    await browser.send(.editPath)
    await browser.send(.refresh)
    #expect(await browser.state.field?.text == "/h")
    await browser.send(.open(folder("d"), in: path("/h")))
    #expect(await browser.state.failure?.target == .folder(path("/h/d")))
    #expect(await browser.state.field?.error == nil)
    await remote.populate(path("/h/d"), [])
    await browser.send(.retry)
    #expect(await browser.state.field == nil)
    await browser.send(.editPath)
    #expect(await browser.state.field?.text == "/h/d")
    await browser.send(.back)
    #expect(await browser.state.folder == path("/h/d"))
    await browser.send(.editPath)
    await browser.send(.crumb(path("/")))
    #expect(await browser.state.field == nil)
}

@Test func retryJumpAndBack() async {
    let remote = MachineDouble([folder("d")])
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.editPath)
    await browser.send(.jump(" d "))
    #expect(await browser.state.field?.error == .missing)
    await remote.populate(path("/h/d"), [])
    await browser.send(.retry)
    #expect(await browser.state.folder == path("/h/d"))
    #expect(await browser.state.field == nil)
    await browser.send(.crumb(path("/")))
    await remote.fail(.list(path("/h/d")), .permission)
    await browser.send(.back)
    #expect(await browser.state.failure?.error == .permission)
    #expect(await browser.state.folder == path("/"))
    await remote.fail(.list(path("/h/d")), nil)
    await browser.send(.retry)
    #expect(await browser.state.folder == path("/h/d"))
    await browser.send(.back)
    #expect(await browser.state.folder == path("/h"))
    #expect(await browser.state.backLeavesVisit)
}

@Test func fileIntentAndRetry() async throws {
    let name = " a.pdf "
    let remote = MachineDouble([file(name), file("a.PDF"), file("odd")])
    let browser = remote.browser()
    await browser.send(.start)
    await remote.populate(path("/h"), [file("a.PDF", 77)])
    await browser.send(.open(file(name), in: path("/h")))
    #expect(await browser.state.failure?.target == .file(path("/h/ a.pdf ")))
    #expect(await browser.state.failure?.error == .missing)
    await remote.populate(path("/h"), [file(name, 37), file("a.PDF", 77), file("odd")])
    let intent = try #require(await browser.send(.retry))
    #expect(intent.entry == path("/h/ a.pdf "))
    #expect(intent.destination == intent.entry)
    #expect(intent.size == 37)
    #expect(intent.action == .unsupported)
    await browser.send(.editPath)
    let pdf = try #require(await browser.send(.jump("a.PDF")))
    #expect(pdf.action == .openPDF)
    #expect(pdf.size == 77)
    #expect(await browser.state.field == nil)
    let odd = try #require(await browser.send(.open(file("odd"), in: path("/h"))))
    #expect(odd.size == nil)
    #expect(await browser.state.backLeavesVisit)
}

@Test func invalidNamesAndFailure() async {
    let remote = MachineDouble([folder(".."), folder("."), folder(""), folder("a/b"), folder("a\0b"), folder("d")])
    let browser = remote.browser()
    await browser.send(.start)
    #expect(await browser.state.entries == [folder("d")])
    await browser.send(.open(folder("../x"), in: path("/h")))
    #expect(await remote.calls.count == 2)
    await remote.fail(.list(path("/h/d")), .failed)
    await browser.send(.open(folder("d"), in: path("/h")))
    #expect(await browser.state.failure?.error == .failed)
    await remote.fail(.list(path("/h/d")), .permission)
    await browser.send(.retry)
    #expect(await browser.state.failure?.error == .permission)
    #expect(await browser.state.entries == [folder("d")])
    #expect(await browser.state.backLeavesVisit)
}

@Test func homeRetryAndRoot() async {
    let remote = MachineDouble([file("f")], home: "/")
    await remote.fail(.list(path("/")), .permission)
    let browser = remote.browser()
    await browser.send(.start)
    #expect(await browser.state.failure?.target == .folder(path("/")))
    await remote.fail(.list(path("/")), nil)
    await browser.send(.retry)
    #expect(await browser.state.trail == [path("/")])
    #expect(await remote.calls == [.real(path(".")), .list(path("/")), .list(path("/"))])
    #expect(await browser.state.backLeavesVisit)
}

@Test func latePosition() async {
    let remote = MachineDouble([folder("d")])
    await remote.populate(path("/h/d"), [])
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.open(folder("d"), in: path("/h")))
    await browser.send(.remember(path("/h"), index: 15, offset: 32))
    #expect(await browser.state.position == nil)
    await browser.send(.back)
    #expect(await browser.state.position?.index == 15)
    #expect(await browser.state.position?.offset == 32)
}

@Test func failedHiddenToggle() async {
    let remote = MachineDouble([file(".env")])
    let browser = remote.browser()
    await browser.send(.start)
    await remote.fail(.list(path("/h")), .permission)
    await browser.send(.toggleHidden)
    #expect(await !browser.state.showHidden)
    #expect(await browser.state.entries.isEmpty)
    await remote.fail(.list(path("/h")), nil)
    await browser.send(.retry)
    #expect(await browser.state.showHidden)
    #expect(await browser.state.entries == [file(".env")])
}

@Test func supersededToggle() async throws {
    let remote = MachineDouble([file(".env"), file("log")])
    let browser = remote.browser()
    await browser.send(.start)
    let gate = await remote.hold(.list(path("/h")))
    let toggle = Task { await browser.send(.toggleHidden) }
    try await eventually { await gate.entered }
    let tap = Task { await browser.send(.open(file("log"), in: path("/h"))) }
    try await eventually { await browser.state.pending == .file(path("/h/log")) }
    await gate.release()
    _ = await toggle.value
    #expect(await tap.value?.entry == path("/h/log"))
    #expect(await !browser.state.showHidden)
    #expect(await browser.state.entries == [file("log")])
}

@Test func unreadableHome() async {
    let remote = MachineDouble()
    await remote.fail(.list(path("/h")), .permission)
    await remote.populate(path("/"), [folder("h"), folder("etc")])
    await remote.populate(path("/etc"), [])
    let browser = remote.browser()
    await browser.send(.start)
    #expect(await browser.state.folder == nil)
    await browser.send(.editPath)
    #expect(await browser.state.field != nil)
    await browser.send(.jump("/etc"))
    #expect(await browser.state.folder == path("/etc"))
    #expect(await browser.state.backLeavesVisit)
}

@Test func tapAfterRefresh() async {
    let remote = MachineDouble([file("log", 3)])
    let browser = remote.browser()
    await browser.send(.start)
    await remote.populate(path("/h"), [file("log", 5)])
    await browser.send(.refresh)
    let intent = await browser.send(.open(file("log", 3), in: path("/h")))
    #expect(intent?.entry == path("/h/log"))
    #expect(intent?.size == 5)
}

@Test func unresolvedHomeTarget() async {
    let remote = MachineDouble()
    await remote.fail(.real(path(".")), .failed)
    let browser = remote.browser()
    await browser.send(.start)
    #expect(await browser.state.failure?.target == .folder(path("~")))
    #expect(await remote.calls == [.real(path("."))])
}
