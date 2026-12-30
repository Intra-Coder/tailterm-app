import Access
import AccessTesting
import Machines
import Testing

// What Shell and FileBrowser may rely on, through the public interface and the test Access only.

let desk = Target(machine: MachineID("desk")!, loginUser: "demo", mark: nil)

@Test func terminalOrderGridInputAndEnd() async throws {
    var script = FakeTransport.Script()
    script.terminal = { channel in
        channel.send("one")
        channel.send([2], isError: true)
    }
    let access = TestAccess(FakeTransport(script))
    let link = try await access.connect(desk, purpose: .session, ui: TestUI())
    #expect(link.machine == desk.machine && link.key == FakeKey.a)
    let pty = try await link.openPTY(command: Array("tmux".utf8))
    try await pty.resize(columns: 100, rows: 40)
    let connection = try #require(access.transport.connections.first)
    connection.channels[0].finish(.exited(3))
    #expect(await pty.read() == .stdout(Array("one".utf8)))
    #expect(await pty.read() == .stderr([2]))
    #expect(await pty.read() == .ended(.exited(3)))
    #expect(await pty.read() == .ended(.exited(3)))
    #expect(connection.loginUsers == ["demo"])
    #expect(connection.channels[0].sizes == [[80, 24], [100, 40]])
    #expect(connection.channels[0].kind == .terminal(command: Array("tmux".utf8)))
    await link.close()
    #expect(await link.end() == .closed)
    #expect(connection.blockedCalls == 0)
}

@Test func aCancelledReadingLosesNothing() async throws {
    let access = TestAccess()
    let link = try await access.connect(desk, purpose: .session, ui: TestUI())
    let pty = try await link.openPTY()
    let first = Task { await pty.read() }
    while access.transport.connections[0].blockedCalls < 2 { await Task.yield() }
    first.cancel()
    #expect(await first.value == nil)
    access.transport.connections[0].channels[0].send("late")
    #expect(await pty.read() == .stdout(Array("late".utf8)))
    await link.close()
}

@Test func filesAndCommandShareOneConnection() async throws {
    let access = TestAccess()
    let tree = access.transport.script.files
    tree["/home/alex/a.txt"] = .file(Array("text".utf8))
    tree["/home/alex/to"] = .link(Array("a.txt".utf8))
    let link = try await access.connect(desk, purpose: .files, ui: TestUI())
    let files = try await link.openFiles()
    let home = try await files.realPath(Array(".".utf8))
    #expect(try await files.list(home).map(\.name) == [Array("a.txt".utf8), Array("to".utf8)])
    let path = home + Array("/to".utf8)
    #expect(try await files.attributes(path, followingLinks: false).kind == .link)
    #expect(try await files.attributes(path, followingLinks: true).size == 4)
    #expect(try await files.openDownload(path).next() == (Array("text".utf8), true))
    await #expect(throws: FileChannelError.missing) { _ = try await files.list(Array("/no".utf8)) }
    #expect(try await files.run(Array("true".utf8)).read() == .ended(.exited(0)))
    #expect(access.transport.connections.count == 1)
    access.transport.connections[0].end(.dropped)
    #expect(await files.end() == .failed(.dropped))
    await #expect(throws: FileChannelError.access(.dropped)) { _ = try await files.list(home) }
}

@Test func aLinkOpensOnlyWhatItWasFor() async throws {
    let access = TestAccess()
    let session = try await access.connect(desk, purpose: .session, ui: TestUI())
    await #expect(throws: AccessError.wrongPurpose) { _ = try await session.openFiles() }
    await #expect(throws: ForwardError.access(.wrongPurpose)) { _ = try await session.openLoopback() }
    #expect(access.transport.connections[0].openCalls == 0)
    let screen = try await access.connect(desk, purpose: .remoteScreen(port: LoopbackPort(5900)!), ui: TestUI())
    #expect(access.transport.connections[1].forwardPort == 5900)
    await #expect(throws: AccessError.wrongPurpose) { _ = try await screen.openPTY() }
    _ = try await screen.openLoopback()
    await #expect(throws: ForwardError.access(.wrongPurpose)) { _ = try await screen.openLoopback() }
    #expect(access.transport.connections[1].channels.map(\.kind) == [.loopback])
    #expect(access.transport.connections[1].openCalls == 1)
    await session.close()
    await screen.close()
}
