import FileBrowser
import FileListing
import Testing

@Test func hiddenEvidence() async {
    let remote = MachineDouble([file(".env"), folder(".."), folder(".")])
    let browser = remote.browser()
    await browser.send(.start)
    #expect(await browser.state.hasOmittedHidden)
    #expect(await !browser.state.showHidden)
    await browser.send(.toggleHidden)
    #expect(await browser.state.showHidden)
    #expect(await !browser.state.hasOmittedHidden)
    #expect(await browser.state.entries == [file(".env")])
    await remote.populate(path("/h"), [folder("."), folder("..")])
    await browser.send(.toggleHidden)
    #expect(await !browser.state.showHidden)
    #expect(await !browser.state.hasOmittedHidden)
    #expect(await browser.state.entries.isEmpty)
}

@Test func previewState() async {
    let remote = MachineDouble([file(".env")])
    let browser = remote.browser()
    #expect(await browser.state == BrowserState())
    await browser.send(.start)
    let preview = BrowserState(phase: .ready, folder: path("/h"), hasOmittedHidden: true)
    #expect(await browser.state == preview)
    await browser.send(.editPath)
    #expect(await browser.state != preview)
}

@Test func unreachableOpening() async {
    let browser = Browser(machine: 7) { _, _ in .failure(.unreachable) }
    await browser.send(.start)
    #expect(await browser.state.phase == .ended(.unreachable))
    #expect(await browser.state.failure?.target == .folder(path("~")))
    #expect(await browser.state.canReconnect)
}

@Test func vpnResumesOpening() async throws {
    let gate = Gate()
    let browser = Browser(machine: 7) { _, report in
        await report(.vpn)
        await report(nil)
        await gate.wait()
        return .success(MachineDouble())
    }
    let pending = Task { await browser.send(.start) }
    try await eventually { await gate.entered }
    #expect(await browser.state.phase == .opening)
    await gate.release()
    _ = await pending.value
    #expect(await browser.state.folder == path("/h"))
}

@Test func folderInheritsToggle() async throws {
    let remote = MachineDouble([folder("d"), link(".secret")])
    await remote.populate(path("/h/d"), [file(".env")])
    let browser = remote.browser()
    await browser.send(.start)
    #expect(await remote.calls == [.real(path(".")), .list(path("/h"))])
    let gate = await remote.hold(.list(path("/h")))
    let toggle = Task { await browser.send(.toggleHidden) }
    try await eventually { await gate.entered }
    let pending = await browser.state
    #expect(pending.showHidden)
    #expect(!pending.listedWithHidden)
    #expect(pending.hasOmittedHidden)
    let tap = Task { await browser.send(.open(folder("d"), in: path("/h"))) }
    try await eventually { await browser.state.pending == .folder(path("/h/d")) }
    await gate.release()
    _ = await (tap.value, toggle.value)
    #expect(await browser.state.entries == [file(".env")])
    #expect(await browser.state.listedWithHidden)
    #expect(await browser.state.showHidden)
    #expect(await !browser.state.hasOmittedHidden)
}

@Test func oldRowUsesOriginalFolder() async {
    let remote = MachineDouble([folder("d"), file("log", 3)])
    await remote.populate(path("/h/d"), [file("log", 100)])
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.open(folder("d"), in: path("/h")))
    let intent = await browser.send(.open(file("log", 3), in: path("/h")))
    #expect(intent?.entry == path("/h/log"))
    #expect(intent?.size == 3)
    await remote.populate(path("/h"), [folder("d")])
    await browser.send(.open(file("log", 3), in: path("/h")))
    #expect(await browser.state.failure?.target == .file(path("/h/log")))
    #expect(await browser.state.failure?.error == .missing)
    #expect(await browser.state.entries == [file("log", 100)])
}

@Test func noResolvedHome() async {
    let remote = MachineDouble()
    await remote.fail(.real(path(".")), .permission)
    await remote.populate(path("/"), [folder("etc"), file("f")])
    await remote.populate(path("/etc"), [])
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.editPath)
    #expect(await browser.state.field?.text == "")
    for input in ["~/etc", "~", "etc"] {
        await browser.send(.jump(input))
        #expect(await browser.state.field?.error == .failed)
        #expect(await browser.state.field?.text == input)
        #expect(await remote.calls.count == 1)
    }
    await browser.send(.jump("/missing"))
    #expect(await browser.state.field?.error == .missing)
    await browser.send(.back)
    #expect(await browser.state.failure?.error == .permission)
    #expect(await browser.state.failure?.target == .folder(path("~")))
    await browser.send(.editPath)
    #expect(await browser.send(.jump("/f"))?.entry == path("/f"))
    #expect(await browser.state.failure?.error == .permission)
    await browser.send(.retry)
    #expect(await remote.calls.last == .real(path(".")))
    await browser.send(.editPath)
    await browser.send(.jump("/etc"))
    #expect(await browser.state.folder == path("/etc"))
    #expect(await browser.state.failure == nil)
    #expect(await browser.state.backLeavesVisit)
}

@Test func homeListingRetryAfterFile() async {
    let remote = MachineDouble([file("f")])
    await remote.fail(.list(path("/h")), .permission)
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.editPath)
    #expect(await browser.state.field?.text == "")
    #expect(await browser.send(.jump("f"))?.entry == path("/h/f"))
    #expect(await browser.state.failure?.target == .folder(path("/h")))
    await remote.fail(.list(path("/h")), nil)
    await browser.send(.retry)
    #expect(await browser.state.entries == [file("f")])
    #expect(await browser.state.backLeavesVisit)
}

@Test func listCommitsAtomically() async throws {
    let remote = MachineDouble([file("old")])
    let browser = remote.browser()
    await browser.send(.start)
    await remote.populate(path("/h"), [link("l"), file("new"), link("r")])
    await remote.point("/h/l", to: "new")
    await remote.point("/h/r", to: "new")
    let gate = await remote.hold(.read(path("/h/l")))
    let refresh = Task { await browser.send(.refresh) }
    try await eventually { await gate.entered }
    try await eventually { await remote.calls.contains(.read(path("/h/r"))) }
    #expect(await browser.state.entries == [file("old")])
    await remote.finish(.identityMismatch)
    try await eventually { await remote.closes == 1 }
    await gate.release()
    _ = await refresh.value
    #expect(await browser.state.entries == [file("old")])
    #expect(await browser.state.phase == .ended(.identityMismatch))
}

@Test func dismissDuringHomeRetry() async throws {
    let remote = MachineDouble([file("ok")])
    await remote.fail(.list(path("/h")), .permission)
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.editPath)
    await remote.fail(.list(path("/h")), nil)
    let gate = await remote.hold(.list(path("/h")))
    let retry = Task { await browser.send(.retry) }
    try await eventually { await gate.entered }
    await browser.send(.back)
    #expect(await browser.state.field == nil)
    #expect(await browser.state.failure == nil)
    await gate.release()
    _ = await retry.value
    #expect(await browser.state.phase == .ready)
    #expect(await browser.state.folder == path("/h"))
    #expect(await browser.state.entries == [file("ok")])
    #expect(await browser.state.failure == nil)
    await browser.send(.retry)
    #expect(await remote.calls == [.real(path(".")), .list(path("/h")), .list(path("/h"))])
}

@Test func invalidJumpKeepsHomeRetry() async {
    let remote = MachineDouble()
    await remote.fail(.real(path(".")), .permission)
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.editPath)
    await browser.send(.jump("etc"))
    #expect(await browser.state.field?.error == .failed)
    #expect(await browser.state.failure?.error == .permission)
    #expect(await remote.calls == [.real(path("."))])
    await remote.fail(.real(path(".")), nil)
    await browser.send(.retry)
    #expect(await remote.calls == [.real(path(".")), .real(path(".")), .list(path("/h"))])
    #expect(await browser.state.folder == path("/h"))
    #expect(await browser.state.failure == nil)
}

@Test func invalidJumpKeepsFolderRetry() async {
    let remote = MachineDouble()
    await remote.fail(.real(path(".")), .permission)
    await remote.populate(path("/"), [folder("etc")])
    await remote.populate(path("/etc"), [folder("d")])
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.editPath)
    await browser.send(.jump("/etc"))
    await browser.send(.open(folder("d"), in: path("/etc")))
    #expect(await browser.state.failure?.target == .folder(path("/etc/d")))
    await browser.send(.editPath)
    await browser.send(.jump("~"))
    #expect(await browser.state.field?.error == .failed)
    #expect(await browser.state.failure?.target == .folder(path("/etc/d")))
    await remote.populate(path("/etc/d"), [])
    await browser.send(.retry)
    #expect(await browser.state.folder == path("/etc/d"))
    #expect(await browser.state.failure == nil)
}

@Test func tildeRecoversAfterAbsoluteJump() async {
    let remote = MachineDouble([folder("d")])
    await remote.populate(path("/h/d"), [])
    await remote.populate(path("/"), [folder("etc"), folder("h")])
    await remote.populate(path("/etc"), [])
    await remote.fail(.real(path(".")), .permission)
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.editPath)
    await browser.send(.jump("/etc"))
    #expect(await browser.state.folder == path("/etc"))
    await remote.fail(.real(path(".")), nil)
    await browser.send(.editPath)
    await browser.send(.jump(" ~/d "))
    #expect(await browser.state.folder == path("/h/d"))
    await browser.send(.back)
    #expect(await browser.state.folder == path("/etc"))
    await browser.send(.editPath)
    await browser.send(.jump("~"))
    #expect(await browser.state.folder == path("/h"))
    #expect(await remote.calls.filter { $0 == .real(path(".")) }.count == 2)
}

/// The field shows invalid UTF-8 as �. Adding to that text must stay in the same folder.
@Test func addingToAPathKeepsItsInvalidBytes() async {
    let raw = Entry(name: [255], kind: .folder), bad = RemotePath(bytes: [47, 104, 47, 255])
    let remote = MachineDouble([raw, Entry(name: [255, 97, 98], kind: .folder), folder("é"), Entry(name: [255, 97], kind: .folder), Entry(name: [255, 98], kind: .folder), Entry(name: [255, 122], kind: .folder), folder("\u{FFFD}"), folder("a\u{FFFD}")])
    await remote.populate(path("/"), [folder("h"), raw, folder("\u{FFFD}")])
    await remote.populate(RemotePath(bytes: [47, 255]), [])
    await remote.populate(path("/\u{FFFD}"), [folder("h")])
    for typed in ["/h/\u{FFFD}", "/h/a\u{FFFD}", "/\u{FFFD}/h"] { await remote.populate(path(typed), []) }
    await remote.populate(bad, [folder("x")])
    await remote.populate(RemotePath(bytes: bad.bytes + "/x".utf8), [folder("y")])
    for name in ["/x/y", "z"] { await remote.populate(RemotePath(bytes: bad.bytes + name.utf8), []) }
    let browser = remote.browser()
    await browser.send(.start)
    func jump(_ typed: String, from entry: Entry? = nil, inside parent: String = "/h") async -> [UInt8]? {
        await browser.send(.crumb(path("/")))
        await browser.send(.open(entry ?? raw, in: path(parent)))
        await browser.send(.editPath)
        await browser.send(.jump(path(typed)))
        return await browser.state.folder?.bytes
    }
    for (added, name) in [("/x", "/x"), ("/x/y", "/x/y"), ("z", "z"), ("/./x/", "/x")] {
        #expect(await jump(" /h/\u{FFFD}" + added) == bad.bytes + name.utf8)
    }
    // Taking from the end keeps the bytes before it, and never cuts inside a character.
    let long = Entry(name: [255, 97, 98], kind: .folder), accent = folder("é")
    for name in [long.name, [255, 97], [255, 98], accent.name] {
        await remote.populate(RemotePath(bytes: [47, 104, 47] + name), [])
    }
    for (typed, kept) in [("a", [255, 97]), ("", [255]), ("b", [255, 98])] as [(String, [UInt8])] {
        #expect(await jump("/h/\u{FFFD}" + typed, from: long) == [47, 104, 47] + kept)
    }
    #expect(await jump("/h/\u{FFFD}", from: accent) == Array("/h/\u{FFFD}".utf8))
    // Only the part that was kept. Another folder is what the person typed.
    for typed in ["/h/a\u{FFFD}", "/\u{FFFD}/h"] { #expect(await jump(typed) == Array(typed.utf8)) }
    #expect(await jump("~/\u{FFFD}", inside: "/") == Array("/h/\u{FFFD}".utf8))
}
