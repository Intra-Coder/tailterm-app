import FileBrowser
import FileListing
import Testing

@Test func chainAndIntent() async throws {
    let remote = MachineDouble([link(" a "), link("b"), folder("d"), link("alias")])
    await remote.populate(path("/h/d"), [file("x.md", 42), link("up")])
    await remote.point("/h/ a ", to: "b")
    await remote.point("/h/b", to: "/h/d/./x.md")
    await remote.point("/h/alias", to: "d/")
    await remote.point("/h/d/up", to: "../alias/../d/x.md")
    let browser = remote.browser()
    await browser.send(.start)
    let entries = await browser.state.entries
    let row = try #require(entries.first)
    #expect(row.kind == .link(target: path("b"), state: .file(path("/h/d/x.md"))))
    #expect(row.size == 42)
    #expect(await remote.calls.filter { $0 == .read(path("/h/b")) }.count == 2)
    let result = try #require(await browser.send(.open(row, in: path("/h"))))
    #expect(result.entry == path("/h/ a "))
    #expect(result.destination == path("/h/d/x.md"))
    #expect(result.action == .editText)
    #expect(result.size == 42)
    await browser.send(.open(entries[3], in: path("/h")))
    #expect(await browser.state.folder == path("/h/d"))
    #expect(await browser.state.entries.last?.kind == .link(
        target: path("../alias/../d/x.md"), state: .file(result.destination)
    ))
    await browser.send(.editPath)
    let typed = try #require(await browser.send(.jump("up")))
    #expect(typed.entry == path("/h/d/up"))
    #expect(typed.destination == result.destination)
    await browser.send(.back)
    #expect(await browser.state.backLeavesVisit)
    #expect(await browser.state.folder == path("/h"))
}

@Test func brokenAndCyclic() async throws {
    let targets = ["missing", "foo/", "foo/other", "foo/..", "foo/.", "loop", "unknown", "denied"]
    let remote = MachineDouble(targets.indices.map { link("l\($0)") } + [file("foo"), link("loop")])
    for (index, target) in targets.enumerated() { await remote.point("/h/l\(index)", to: target) }
    await remote.point("/h/loop", to: "l5")
    await remote.fail(.stat(path("/h/unknown"), follow: false), .failed)
    await remote.fail(.stat(path("/h/denied"), follow: false), .permission)
    let browser = remote.browser()
    await browser.send(.start)
    let entries = await browser.state.entries
    try #require(entries.count == targets.count + 2)
    let states: [Entry.LinkState] = [.missing, .missing, .missing, .missing, .missing, .cyclic, .unknown, .inaccessible]
    for (i, state) in states.enumerated() {
        #expect(entries[i].kind == .link(target: path(targets[i]), state: state))
        await browser.send(.open(entries[i], in: path("/h")))
        #expect(await browser.state.failure?.target == .link(path("/h/l\(i)")))
        let expected: FileError = i < 5 ? .missing : i == 7 ? .permission : .failed
        #expect(await browser.state.failure?.error == expected)
    }
    #expect(await browser.state.backLeavesVisit)
}

@Test func fortyHops() async throws {
    let remote = MachineDouble([link("zero"), link("one"), folder("d")])
    await remote.populate(path("/h/d"), (2...40).map { link("l\($0)") } + [file("end.png")])
    await remote.point("/h/zero", to: "one")
    await remote.point("/h/one", to: "d/l2")
    for n in 2...40 { await remote.point("/h/d/l\(n)", to: n == 40 ? "end.png" : "l\(n+1)") }
    let browser = remote.browser()
    await browser.send(.start)
    let entries = await browser.state.entries
    try #require(entries.count == 3)
    #expect(entries[0].kind == .link(target: path("one"), state: .cyclic))
    #expect(entries[1].kind == .link(target: path("d/l2"), state: .file(path("/h/d/end.png"))))
    #expect(await browser.send(.open(entries[1], in: path("/h")))?.action == .viewImage)
}

@Test func linkPermissions() async throws {
    let remote = MachineDouble([link("named"), link("read"), link("last"), file("f")])
    for name in ["named", "read", "last"] { await remote.point("/h/" + name, to: "f") }
    await remote.fail(.stat(path("/h/named"), follow: false), .permission)
    await remote.fail(.read(path("/h/read")), .permission)
    await remote.fail(.stat(path("/h/f"), follow: true), .permission)
    let browser = remote.browser()
    await browser.send(.start)
    let rows = await browser.state.entries
    try #require(rows.count == 4)
    for i in 0...2 {
        #expect(rows[i].kind == .link(target: i == 1 ? nil : path("f"), state: .inaccessible))
        await browser.send(.open(rows[i], in: path("/h")))
        #expect(await browser.state.failure?.error == .permission)
    }
    #expect(await remote.calls.filter { $0 == .read(path("/h/read")) }.count == 2)
    await remote.fail(.stat(path("/h/f"), follow: true), nil)
    await remote.fail(.stat(path("/h"), follow: true), .permission)
    await remote.fail(.stat(path("/"), follow: true), .permission)
    await browser.send(.refresh)
    #expect(await browser.state.entries[2].kind == .link(target: path("f"), state: .file(path("/h/f"))))
}

@Test func deniedParentStillShowsListing() async throws {
    let remote = MachineDouble([link("l"), file("f")])
    await remote.point("/h/l", to: "f")
    await remote.fail(.stat(path("/h"), follow: false), .permission)
    let browser = remote.browser()
    await browser.send(.start)
    let rows = await browser.state.entries
    try #require(rows.count == 2)
    #expect(rows[0].kind == .link(target: path("f"), state: .inaccessible))
    #expect(await remote.calls.filter { $0 == .read(path("/h/l")) }.count == 1)
    await browser.send(.open(rows[0], in: path("/h")))
    #expect(await browser.state.failure?.error == .permission)
}

@Test func boundedLinkReads() async {
    let count = 40
    let entries = (0..<count).flatMap { [link("l\($0)"), file("f\($0)")] }
    let remote = MachineDouble(entries)
    for i in 0..<count { await remote.point("/h/l\(i)", to: "f\(i)") }
    await remote.measureReads()
    let browser = remote.browser()
    await browser.send(.start)
    let peak = await remote.peakReads
    #expect(peak > 1)
    #expect(peak <= 16)
    let rows = await browser.state.entries
    #expect(rows.map(\.name) == entries.map(\.name))
    for (index, row) in rows.enumerated() where index.isMultiple(of: 2) {
        let name = "f\(index / 2)"
        #expect(row.kind == .link(target: path(name), state: .file(path("/h/" + name))))
    }
}

@Test(arguments: [
    Call.stat(path("/h/l"), follow: false), .read(path("/h/l")), .stat(path("/h/f"), follow: false)
])
func cancelLinkWalk(held: Call) async throws {
    let remote = MachineDouble([link("l"), file("f")])
    await remote.point("/h/l", to: "f")
    let gate = await remote.hold(held)
    let browser = remote.browser()
    let start = Task { await browser.send(.start) }
    try await eventually { await gate.entered }
    await browser.send(.close)
    await gate.release()
    _ = await start.value
    #expect(await remote.calls.last == held)
    #expect(await browser.state.phase == .closed)
}

/// Only the failing read learns of the end. The visit cannot close this transport
/// until the task group has cancelled the sibling that is waiting for its answer.
private actor InterruptedLinks: RemoteFiles {
    var waiting = false
    var cancelled = false
    let done = Gate()
    func realpath(_ input: RemotePath) -> RemotePath { path("/") }
    func list(_ input: RemotePath) -> [Entry] { [link("a"), link("b")] }
    func stat(_ input: RemotePath, follow: Bool) -> Entry { link("link") }
    func readLink(_ input: RemotePath) async throws(FileError) -> RemotePath {
        if input == path("/a") {
            waiting = true
            do { try await Task.sleep(for: .seconds(3)) }
            catch { cancelled = true }
            throw .failed
        }
        while !waiting { await Task.yield() }
        throw .ended(.dropped)
    }
    func end() async -> VisitEnd { await done.wait(); return .dropped }
    func close() async { await done.release() }
}

@Test func terminalLinkReadCancelsItsSibling() async {
    let remote = InterruptedLinks()
    let browser = Browser(machine: 7) { _, _ in .success(remote) }
    await browser.send(.start)
    #expect(await remote.cancelled)
    #expect(await browser.state.phase == .ended(.dropped))
    #expect(await browser.state.entries.isEmpty)
    await browser.send(.close)
}
