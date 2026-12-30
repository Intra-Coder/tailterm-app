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
