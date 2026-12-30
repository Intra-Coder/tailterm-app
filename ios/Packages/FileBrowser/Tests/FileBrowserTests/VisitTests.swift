import FileBrowser
import FileListing
import Testing

private actor Attempts {
    var count = 0
    var cancelled = false
    func next() -> Int { count += 1; return count }
    func recordCancellation() { cancelled = true }
}

@Test func explicitOpeningDoesNotOutliveItsNotice() async throws {
    let gate = Gate(), late = MachineDouble()
    let browser = Browser(machine: 7) { _, _ in .failure(.chooseMachine) }
    await browser.send(.start)
    await browser.reopen { _, _ in .failure(.unreachable) }
    #expect(await browser.state.phase == .ended(.chooseMachine))
    let pending = Task {
        await browser.reopen { _, _ in
            await gate.wait()
            return .success(late)
        }
    }
    try await eventually { await gate.entered }
    #expect(await !browser.state.backLeavesVisit)
    await browser.send(.cancelWait)
    await gate.release()
    await pending.value
    #expect(await late.closes == 1)
    #expect(await late.calls.isEmpty)
    #expect(await browser.state.phase == .ended(.chooseMachine))
    let remote = MachineDouble()
    await browser.reopen { _, _ in .success(remote) }
    #expect(await browser.state.phase == .ready)
    await browser.send(.close)
}

@Test(arguments: [true, false])
func ordinaryReconnectAfterChoosing(hasFolder: Bool) async throws {
    let attempts = Attempts(), gate = Gate()
    let chosen = MachineDouble(), late = MachineDouble()
    let browser = Browser(machine: 7) { _, report in
        if await attempts.next() == 1 { return .failure(.chooseMachine) }
        await report(.approval)
        await gate.wait()
        return .success(late)
    }
    await browser.send(.start)
    if !hasFolder { await chosen.fail(.real(path(".")), .ended(.dropped)) }
    await browser.reopen { _, _ in .success(chosen) }
    if hasFolder {
        try #require(await browser.state.phase == .ready)
        await chosen.finish(.dropped)
    }
    try await eventually { await browser.state.canReconnect }
    let retry = Task { await browser.send(.reconnect) }
    try await eventually { await gate.entered }
    #expect(await attempts.count == 2)
    #expect(await browser.state.phase == .waiting(.approval))
    #expect(await browser.state.backLeavesVisit == !hasFolder)
    await browser.send(.cancelWait)
    await gate.release()
    _ = await retry.value
    #expect(await browser.state.phase == (hasFolder ? .ended(.cancelled) : .closed))
    #expect(await browser.state.folder == (hasFolder ? path("/h") : nil))
    #expect(await late.calls.isEmpty)
    #expect(await late.closes == 1)
    await browser.send(.close)
}

@Test func lateOpening() async throws {
    let gate = Gate()
    let remote = MachineDouble()
    let browser = Browser(machine: 7) { _, _ in
        await gate.wait()
        return .success(remote)
    }
    let pending = Task { await browser.send(.start) }
    try await eventually { await gate.entered }
    #expect(await browser.state.phase == .opening)
    #expect(await browser.state.backLeavesVisit)
    await browser.send(.back)
    await gate.release()
    _ = await pending.value
    #expect(await browser.state.phase == .closed)
    #expect(await remote.closes == 1)
    #expect(await remote.calls.isEmpty)
}

@Test(arguments: [VisitWait.approval, .vpn])
func cancelOpening(wait: VisitWait) async throws {
    let attempts = Attempts()
    let browser = Browser(machine: 7) { _, report in
        await report(wait)
        do { try await Task.sleep(for: .seconds(30)) }
        catch { await attempts.recordCancellation() }
        return .failure(.dropped)
    }
    let pending = Task { await browser.send(.start) }
    try await eventually { await browser.state.phase == .waiting(wait) }
    await browser.send(.cancelWait)
    _ = await pending.value
    #expect(await attempts.cancelled)
    #expect(await browser.state.phase == .closed)
}

@Test(arguments: [VisitWait.approval, .vpn])
func resumeTarget(wait: VisitWait) async throws {
    let old = MachineDouble([folder("d")])
    let new = MachineDouble()
    await new.populate(path("/h/d"), [])
    let gate = Gate()
    let attempts = Attempts()
    let browser = Browser(machine: 7) { _, report in
        if await attempts.next() == 1 { return .success(old) }
        #expect(await old.closes == 1)
        await report(wait)
        await gate.wait()
        return .success(new)
    }
    await browser.send(.start)
    await browser.send(.remember(path("/h"), index: 2, offset: 4))
    await old.fail(.list(path("/h/d")), .ended(.dropped))
    await browser.send(.open(folder("d"), in: path("/h")))
    #expect(await browser.state.canReconnect)
    await browser.send(.refresh)
    #expect(await attempts.count == 1)
    let retry = Task { await browser.send(.reconnect) }
    try await eventually { await gate.entered }
    #expect(await browser.state.phase == .waiting(wait))
    #expect(await browser.state.position?.offset == 4)
    await gate.release()
    _ = await retry.value
    #expect(await browser.state.folder == path("/h/d"))
    #expect(await new.calls.last == .list(path("/h/d")))
    #expect(await attempts.count == 2)
}

@Test func cancelReconnect() async throws {
    let old = MachineDouble([folder("d")])
    let late = MachineDouble()
    let gate = Gate()
    let attempts = Attempts()
    let browser = Browser(machine: 7) { _, report in
        if await attempts.next() == 1 { return .success(old) }
        await report(.approval)
        await gate.wait()
        return .success(late)
    }
    await browser.send(.start)
    await browser.send(.remember(path("/h"), index: 7, offset: 4))
    await old.finish(.dropped)
    try await eventually { await browser.state.canReconnect }
    let retry = Task { await browser.send(.reconnect) }
    try await eventually { await gate.entered }
    await browser.send(.back)
    await gate.release()
    _ = await retry.value
    #expect(await browser.state.canReconnect)
    #expect(await browser.state.position?.index == 7)
    #expect(await late.calls.isEmpty)
    #expect(await late.closes == 1)
}

@Test(arguments: [VisitEnd.dropped, .identityMismatch])
func idleEnd(reason: VisitEnd) async throws {
    let remote = MachineDouble([folder("d")])
    let browser = remote.browser()
    await browser.send(.start)
    await remote.finish(reason)
    try await eventually { await remote.closes == 1 }
    await browser.send(.start)
    await browser.send(.refresh)
    await browser.send(.retry)
    if reason == .identityMismatch {
        await browser.send(.open(folder("d"), in: path("/h")))
        await browser.send(.reconnect)
    }
    #expect(await browser.state.phase == .ended(reason))
    #expect(await browser.state.canReconnect == (reason == .dropped))
    #expect(await remote.calls.count == 2)
    await browser.send(.close)
    #expect(await remote.closes == 1)
}

@Test(arguments: [VisitEnd.identityMismatch, .dropped])
func endDuringReadLink(reason: VisitEnd) async {
    let remote = MachineDouble([link("l")])
    await remote.fail(.read(path("/h/l")), .ended(reason))
    let browser = remote.browser()
    await browser.send(.start)
    #expect(await browser.state.phase == .ended(reason))
    #expect(await browser.state.failure?.target == .folder(path("/h")))
    #expect(await remote.closes == 1)
    #expect(await remote.calls.last == .read(path("/h/l")))
}

@Test func mismatchDuringNavigation() async throws {
    let remote = MachineDouble([folder("d")])
    await remote.populate(path("/h/d"), [])
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.open(folder("d"), in: path("/h")))
    let gate = await remote.hold(.list(path("/h")))
    let back = Task { await browser.send(.back) }
    try await eventually { await gate.entered }
    await remote.finish(.identityMismatch)
    try await eventually { await remote.closes == 1 }
    await gate.release()
    _ = await back.value
    #expect(await !browser.state.backLeavesVisit)
    await browser.send(.back)
    await browser.send(.reconnect)
    #expect(await browser.state.phase == .ended(.identityMismatch))
    #expect(await browser.state.folder == path("/h/d"))
    #expect(await browser.state.failure?.target == .folder(path("/h")))
    #expect(await remote.closes == 1)
}

@Test(arguments: [VisitEnd.identityMismatch, .machineRemoved, .chooseMachine, .sftpUnavailable, .refused])
func failedOpening(reason: VisitEnd) async {
    let browser = Browser(machine: 7) { _, _ in .failure(reason) }
    await browser.send(.start)
    #expect(await browser.state.phase == .ended(reason))
    #expect(await browser.state.canReconnect == (reason == .refused))
}

/// The folder stays on the screen, and neither a tap nor Back dials again.
@Test func choosingTheMachineKeepsTheFolderAndDialsNothing() async throws {
    let remote = MachineDouble([folder("d")])
    await remote.populate(path("/h/d"), [file("a")])
    let opened = Counter()
    let browser = Browser(machine: 7) { _, _ in await opened.next() == 1 ? .success(remote) : .failure(.chooseMachine) }
    await browser.send(.start)
    await browser.send(.open(folder("d"), in: path("/h")))
    await browser.send(.editPath)
    await remote.finish(.dropped)
    try await eventually { await browser.state.phase == .ended(.dropped) }
    await browser.send(.reconnect)
    #expect(await browser.state.phase == .ended(.chooseMachine))
    await browser.send(.open(file("a"), in: path("/h/d")))
    await browser.send(.crumb(path("/h")))
    await browser.send(.reconnect)
    #expect(await opened.count == 2)
    let state = await browser.state
    #expect(state.folder == path("/h/d"))
    #expect(state.entries == [file("a")])
    #expect(state.field == nil)
    #expect(!state.canReconnect)
    #expect(state.backLeavesVisit)
    await browser.send(.back)
    #expect(await browser.state.phase == .closed)
    #expect(await opened.count == 2)
}

private actor Counter {
    private(set) var count = 0
    func next() -> Int { count += 1; return count }
}

@Test func supersededAndRefresh() async throws {
    let remote = MachineDouble([folder("a"), folder("b")])
    await remote.populate(path("/h/b"), [])
    let browser = remote.browser()
    await browser.send(.start)
    let gate = await remote.hold(.list(path("/h/a")))
    let old = Task { await browser.send(.open(folder("a"), in: path("/h"))) }
    try await eventually { await gate.entered }
    #expect(await browser.state.entries.count == 2)
    #expect(await browser.state.phase == .loading)
    let latest = Task { await browser.send(.open(folder("b"), in: path("/h"))) }
    try await eventually { await browser.state.pending == .folder(path("/h/b")) }
    #expect(await remote.calls.last == .list(path("/h/a")))
    await gate.release()
    _ = await (old.value, latest.value)
    #expect(await browser.state.failure == nil)
    #expect(await browser.state.folder == path("/h/b"))
    let refresh = await remote.hold(.list(path("/h/b")))
    let pending = Task { await browser.send(.refresh) }
    try await eventually { await refresh.entered }
    await remote.populate(path("/h/b"), [file("new")])
    await browser.send(.refresh)
    await refresh.release()
    _ = await pending.value
    #expect(await browser.state.entries == [file("new")])
    #expect(await remote.calls.filter { $0 == .list(path("/h/b")) }.count == 2)
    await browser.send(.back)
    #expect(await browser.state.backLeavesVisit)
}

@Test(arguments: [true, false])
func dismissPending(success: Bool) async throws {
    let remote = MachineDouble([folder("d")])
    if success { await remote.populate(path("/h/d"), []) }
    let gate = await remote.hold(.list(path("/h/d")))
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.editPath)
    let jump = Task { await browser.send(.jump("d")) }
    try await eventually { await gate.entered }
    await browser.send(.back)
    await gate.release()
    _ = await jump.value
    await browser.send(.retry)
    #expect(await browser.state.folder == path("/h"))
    #expect(await browser.state.field == nil)
    #expect(await browser.state.failure == nil)
    #expect(await browser.state.backLeavesVisit)
}

@Test func cancelledBack() async throws {
    let remote = MachineDouble([folder("d")])
    await remote.populate(path("/h/d"), [])
    let browser = remote.browser()
    await browser.send(.start)
    await browser.send(.open(folder("d"), in: path("/h")))
    let gate = await remote.hold(.list(path("/h")))
    let back = Task { await browser.send(.back) }
    try await eventually { await gate.entered }
    let reload = Task { await browser.send(.crumb(path("/h/d"))) }
    try await eventually { await browser.state.pending == .folder(path("/h/d")) }
    await gate.release()
    _ = await (back.value, reload.value)
    #expect(await browser.state.folder == path("/h/d"))
    #expect(await !browser.state.backLeavesVisit)
    await browser.send(.back)
    #expect(await browser.state.folder == path("/h"))
    #expect(await browser.state.backLeavesVisit)
}

@Test(arguments: [true, false])
func deniedJump(dismiss: Bool) async {
    let old = MachineDouble([folder("d")])
    let new = MachineDouble([folder("d")])
    await new.populate(path("/h/d"), [])
    let attempts = Attempts()
    let browser = Browser(machine: 7) { _, _ in
        switch await attempts.next() {
        case 1: .success(old)
        case 2: .failure(.approvalDenied)
        default: .success(new)
        }
    }
    await browser.send(.start)
    await old.fail(.list(path("/h/d")), .ended(.dropped))
    await browser.send(.editPath)
    await browser.send(.jump("d"))
    await browser.send(.reconnect)
    #expect(await browser.state.phase == .ended(.approvalDenied))
    if dismiss { await browser.send(.dismissPath) }
    await browser.send(.reconnect)
    #expect(await browser.state.folder == path(dismiss ? "/h" : "/h/d"))
    #expect(await browser.state.field == nil)
    #expect(await attempts.count == 3)
}

@Test func cancelledVisit() async throws {
    let remote = MachineDouble([folder("d")])
    await remote.populate(path("/h/d"), [])
    let browser = remote.browser()
    await browser.send(.start)
    let gate = await remote.hold(.list(path("/h/d")))
    let old = Task { await browser.send(.open(folder("d"), in: path("/h"))) }
    try await eventually { await gate.entered }
    await browser.send(.close)
    await gate.release()
    _ = await old.value
    #expect(await browser.state.phase == .closed)
    #expect(await browser.state.folder == nil)
    #expect(await remote.closes == 1)
}

@Test func backDuringOpening() async throws {
    let old = MachineDouble([folder("d")])
    await old.populate(path("/h/d"), [])
    let late = MachineDouble()
    let new = MachineDouble()
    let attempts = Attempts()
    let gate = Gate()
    let browser = Browser(machine: 7) { _, _ in
        switch await attempts.next() {
        case 1: return .success(old)
        case 2:
            await gate.wait()
            return .success(late)
        default: return .success(new)
        }
    }
    await browser.send(.start)
    await browser.send(.open(folder("d"), in: path("/h")))
    await old.finish(.dropped)
    try await eventually { await browser.state.canReconnect }
    let reconnect = Task { await browser.send(.reconnect) }
    try await eventually { await gate.entered }
    #expect(await !browser.state.backLeavesVisit)
    await browser.send(.back)
    #expect(await browser.state.phase == .ended(.cancelled))
    await gate.release()
    _ = await reconnect.value
    #expect(await late.calls.isEmpty)
    #expect(await late.closes == 1)
    #expect(await browser.state.folder == path("/h/d"))
    #expect(await !browser.state.backLeavesVisit)
    await browser.send(.back)
    #expect(await attempts.count == 3)
    #expect(await new.calls == [.list(path("/h"))])
    #expect(await browser.state.folder == path("/h"))
    #expect(await browser.state.backLeavesVisit)
}

@Test func cancelWithoutWaitNotice() async throws {
    let old = MachineDouble()
    let late = MachineDouble()
    let attempts = Attempts()
    let gate = Gate()
    let browser = Browser(machine: 7) { _, _ in
        if await attempts.next() == 1 { return .success(old) }
        await gate.wait()
        return .success(late)
    }
    await browser.send(.start)
    await old.finish(.dropped)
    try await eventually { await browser.state.canReconnect }
    let reconnect = Task { await browser.send(.reconnect) }
    try await eventually { await gate.entered }
    await browser.send(.cancelWait)
    await gate.release()
    _ = await reconnect.value
    #expect(await browser.state.phase == .ended(.cancelled))
    #expect(await browser.state.folder == path("/h"))
    #expect(await late.calls.isEmpty)
    #expect(await late.closes == 1)
}

@Test func drainBeforeOpening() async throws {
    let old = MachineDouble()
    let new = MachineDouble()
    let gate = await old.holdClose()
    let attempts = Attempts()
    let browser = Browser(machine: 7) { _, _ in
        if await attempts.next() == 1 { return .success(old) }
        #expect(await old.closed)
        return .success(new)
    }
    await browser.send(.start)
    await old.finish(.dropped)
    try await eventually { await gate.entered }
    let reconnect = Task { await browser.send(.reconnect) }
    try await eventually { await browser.state.phase == .opening }
    try await Task.sleep(for: .milliseconds(100))
    #expect(await attempts.count == 1)
    await gate.release()
    _ = await reconnect.value
    #expect(await attempts.count == 2)
    #expect(await browser.state.phase == .ready)
}

private actor WaitCallback {
    var callback: (@Sendable (VisitWait?) async -> Void)?
    func save(_ callback: @escaping @Sendable (VisitWait?) async -> Void) { self.callback = callback }
}

@Test func staleWaitNotice() async throws {
    let old = MachineDouble()
    let attempts = Attempts()
    let stale = WaitCallback()
    let gateForNew = Gate()
    let gate = Gate()
    let browser = Browser(machine: 7) { _, report in
        switch await attempts.next() {
        case 1: return .success(old)
        case 2:
            await stale.save(report)
            await report(.approval)
            await gate.wait()
            return .failure(.cancelled)
        default:
            await stale.callback?(.vpn)
            await gateForNew.wait()
            return .success(MachineDouble())
        }
    }
    await browser.send(.start)
    await old.finish(.dropped)
    try await eventually { await browser.state.canReconnect }
    let cancelled = Task { await browser.send(.reconnect) }
    try await eventually { await gate.entered }
    await browser.send(.cancelWait)
    await gate.release()
    _ = await cancelled.value
    let next = Task { await browser.send(.reconnect) }
    try await eventually { await gateForNew.entered }
    #expect(await browser.state.phase == .opening)
    await gateForNew.release()
    _ = await next.value
    #expect(await browser.state.phase == .ready)
}

@Test func backReconnectsToHistory() async throws {
    let old = MachineDouble([folder("d")])
    await old.populate(path("/h/d"), [])
    let new = MachineDouble()
    let attempts = Attempts()
    let browser = Browser(machine: 7) { _, _ in
        await attempts.next() == 1 ? .success(old) : .success(new)
    }
    await browser.send(.start)
    await browser.send(.open(folder("d"), in: path("/h")))
    await browser.send(.editPath)
    await old.finish(.dropped)
    try await eventually { await browser.state.canReconnect }
    #expect(await !browser.state.backLeavesVisit)
    await browser.send(.back)
    #expect(await browser.state.field == nil)
    #expect(await attempts.count == 1)
    #expect(await !browser.state.backLeavesVisit)
    await new.fail(.list(path("/h")), .permission)
    await browser.send(.back)
    #expect(await attempts.count == 2)
    #expect(await browser.state.failure?.target == .folder(path("/h")))
    #expect(await !browser.state.backLeavesVisit)
    await new.fail(.list(path("/h")), nil)
    await browser.send(.back)
    #expect(await browser.state.folder == path("/h"))
    #expect(await browser.state.backLeavesVisit)
    await browser.send(.back)
    #expect(await browser.state.phase == .closed)
}

@Test(arguments: [BrowserEvent.open(folder("d"), in: path("/h")), .crumb(path("/")), .jump("d")])
func reconnectByTap(event: BrowserEvent) async throws {
    let old = MachineDouble([folder("d")])
    let new = MachineDouble([folder("d")])
    await new.populate(path("/h/d"), [])
    let attempts = Attempts()
    let browser = Browser(machine: 7) { _, _ in
        await attempts.next() == 1 ? .success(old) : .success(new)
    }
    await browser.send(.start)
    await old.finish(.dropped)
    try await eventually { await browser.state.canReconnect }
    for disabled in [BrowserEvent.refresh, .retry, .toggleHidden] { await browser.send(disabled) }
    #expect(await attempts.count == 1)
    if case .jump = event { await browser.send(.editPath) }
    await browser.send(event)
    let target: RemotePath
    if case .crumb = event { target = path("/") } else { target = path("/h/d") }
    #expect(await browser.state.folder == target)
    #expect(await new.calls.last == .list(target))
    #expect(await attempts.count == 2)
}

@Test func reconnectHiddenToggle() async {
    let old = MachineDouble([file(".env")])
    let new = MachineDouble([file(".env")])
    let attempts = Attempts()
    let browser = Browser(machine: 7) { _, _ in
        await attempts.next() == 1 ? .success(old) : .success(new)
    }
    await browser.send(.start)
    await old.fail(.list(path("/h")), .ended(.dropped))
    await browser.send(.toggleHidden)
    #expect(await !browser.state.showHidden)
    #expect(await browser.state.hasOmittedHidden)
    await browser.send(.reconnect)
    #expect(await browser.state.showHidden)
    #expect(await browser.state.listedWithHidden)
    #expect(await browser.state.entries == [file(".env")])
}

@Test func lostFilesReopenTheSameFolder() async throws {
    let old = MachineDouble([folder("d")])
    await old.populate(path("/h/d"), [])
    let new = MachineDouble()
    await new.populate(path("/h/d"), [file("novo")])
    let attempts = Attempts()
    let browser = Browser(machine: 7) { _, _ in await attempts.next() == 1 ? .success(old) : .success(new) }
    await browser.send(.start)
    await browser.send(.open(folder("d"), in: path("/h")))
    await old.finish(.sftpLost)
    try await eventually { await browser.state.phase == .ended(.sftpLost) }
    #expect(await browser.state.canReconnect)
    #expect(await browser.state.failure?.target == .folder(path("/h/d")))
    // Back still goes to the previous folder.
    #expect(await !browser.state.backLeavesVisit)
    await browser.send(.reconnect)
    #expect(await browser.state.phase == .ready)
    #expect(await browser.state.folder == path("/h/d"))
    #expect(await browser.state.entries == [file("novo")])
}

@Test func unavailableWithHistory() async throws {
    let old = MachineDouble([folder("d")])
    await old.populate(path("/h/d"), [])
    let attempts = Attempts()
    let browser = Browser(machine: 7) { _, _ in
        await attempts.next() == 1 ? .success(old) : .failure(.sftpUnavailable)
    }
    await browser.send(.start)
    await browser.send(.open(folder("d"), in: path("/h")))
    await browser.send(.editPath)
    await old.finish(.dropped)
    try await eventually { await browser.state.canReconnect }
    await browser.send(.reconnect)
    #expect(await !browser.state.backLeavesVisit)
    await browser.send(.jump("/"))
    await browser.send(.crumb(path("/")))
    await browser.send(.back)
    #expect(await browser.state.field == nil)
    #expect(await browser.state.backLeavesVisit)
    await browser.send(.back)
    #expect(await browser.state.phase == .closed)
    #expect(await attempts.count == 2)
}

@Test(arguments: [VisitWait?.none, .approval, .vpn])
func cancelKeepsField(wait: VisitWait?) async throws {
    let old = MachineDouble([folder("d")])
    let late = MachineDouble()
    let attempts = Attempts()
    let gate = Gate()
    let browser = Browser(machine: 7) { _, report in
        if await attempts.next() == 1 { return .success(old) }
        if let wait { await report(wait) }
        await gate.wait()
        return .success(late)
    }
    await browser.send(.start)
    await browser.send(.remember(path("/h"), index: 4, offset: 9))
    await browser.send(.editPath)
    await old.finish(.dropped)
    try await eventually { await browser.state.canReconnect }
    let pending = Task { await browser.send(.jump("d")) }
    try await eventually { await gate.entered }
    #expect(await !browser.state.backLeavesVisit)
    await browser.send(.jump("elsewhere"))
    await browser.send(.crumb(path("/")))
    await browser.send(.back)
    await gate.release()
    _ = await pending.value
    #expect(await browser.state.phase == .ended(.cancelled))
    #expect(await browser.state.field?.text == "d")
    #expect(await browser.state.position?.offset == 9)
    #expect(await !browser.state.backLeavesVisit)
    await browser.send(.back)
    #expect(await browser.state.backLeavesVisit)
    await browser.send(.back)
    #expect(await browser.state.phase == .closed)
    #expect(await late.calls.isEmpty)
    #expect(await late.closes == 1)
}

@Test func cancelOpeningBeforeHome() async throws {
    let gate = Gate()
    let late = MachineDouble()
    let browser = Browser(machine: 7) { _, _ in
        await gate.wait()
        return .success(late)
    }
    let pending = Task { await browser.send(.start) }
    try await eventually { await gate.entered }
    #expect(await browser.state.backLeavesVisit)
    await browser.send(.cancelWait)
    await gate.release()
    _ = await pending.value
    #expect(await browser.state.phase == .closed)
    #expect(await late.calls.isEmpty)
    #expect(await late.closes == 1)
}

@Test func idleReconnectKeepsFilter() async throws {
    let old = MachineDouble([file(".env")])
    let new = MachineDouble([file(".env")])
    let attempts = Attempts()
    let browser = Browser(machine: 7) { _, _ in
        await attempts.next() == 1 ? .success(old) : .success(new)
    }
    await browser.send(.start)
    await browser.send(.toggleHidden)
    #expect(await browser.state.listedWithHidden)
    await old.finish(.dropped)
    try await eventually { await browser.state.canReconnect }
    await browser.send(.reconnect)
    #expect(await browser.state.showHidden)
    #expect(await browser.state.listedWithHidden)
    #expect(await browser.state.entries == [file(".env")])
}
