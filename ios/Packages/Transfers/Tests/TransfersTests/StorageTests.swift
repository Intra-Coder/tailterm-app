import Preview
import FileBrowser
import FileListing
import Foundation
import Synchronization
import Testing
@testable import Transfers
#if os(Linux)
import Glibc
#endif

private func permissions(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return try #require(attributes[.posixPermissions] as? Int)
}

@Test func privatePublication() async throws {
    let disk = try Disk()
    let privacy = Privacy()
    let stages = Mutex<[TransferCache.Stage]>([])
    let cache = await TransferCache(in: disk.base, privacy: privacy) { stage in stages.withLock { $0.append(stage) } }
    let visit = Transfers(cache: cache, source: { _ in Source() })
    let name = String(repeating: "..\\", count: 300) + ".PNG"
    let file = try await intent(name, prefix: [255])
    await visit.send(.open(file))
    let url = try #require(await visit.takeOpening()?.url)
    #expect(await visit.state.name == "�" + name)
    #expect(url.pathExtension == "png")
    #expect(UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil)
    #expect(try permissions(url) == 0o600)
    #expect(try permissions(disk.folder) == 0o700)
    #expect(stages.withLock { $0 } == [.created, .written, .synced, .renamed])
    #expect(privacy.calls.withLock { $0 } == ["protect ", "exclude ", "protect part", "exclude part"])
    await visit.send(.close)
}

@Test func failClosed() async throws {
    let disk = try Disk()
    let file = try await intent()
    for failure in ["protect", "exclude", "space"] {
        let cache = await TransferCache(in: disk.base, privacy: Privacy(fail: failure))
        let visit = Transfers(cache: cache, source: { _ in Source() })
        await visit.send(.open(file))
        #expect(await visit.state.phase == .failed(failure == "space" ? .noSpace : .download))
        #expect(await visit.takeOpening() == nil)
        #expect(disk.files.isEmpty)
    }
}

@Test func cleanOnlyOwnedDirectory() async throws {
    let disk = try Disk()
    let fm = FileManager.default
    let outsider = disk.base.appendingPathComponent("outside")
    let marker = outsider.appendingPathComponent("marker")
    try fm.createDirectory(at: outsider, withIntermediateDirectories: false)
    try Data([42]).write(to: marker)
    let nested = disk.folder.appendingPathComponent("old")
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: nested.appendingPathComponent("link"), withDestinationURL: outsider)
    try Data([1]).write(to: nested.appendingPathComponent("stale.part"))
    let visit = Transfers(cache: await disk.cache(), source: { _ in Source() })
    #expect(disk.files.isEmpty)
    #expect(try Data(contentsOf: marker) == Data([42]))
    await visit.send(.close)
    try fm.removeItem(at: disk.folder)
    try fm.createSymbolicLink(at: disk.folder, withDestinationURL: outsider)
    let unsafe = await disk.cache()
    let blocked = Transfers(cache: unsafe, source: { _ in Source() })
    await blocked.send(.open(try await intent()))
    #expect(unsafe.cleanupWarning)
    #expect(await blocked.takeOpening() == nil)
    #expect(try fm.contentsOfDirectory(atPath: outsider.path) == ["marker"])
    try fm.removeItem(at: disk.folder)
    await unsafe.retryCleanup()
    #expect(!unsafe.cleanupWarning)
    await blocked.send(.retry)
    #expect(await blocked.takeOpening() != nil)
    await blocked.send(.close)
    #expect(try Data(contentsOf: marker) == Data([42]))
}

#if os(Linux)
// Re-exec this test in a fresh process. Only the child has the checkpoint
// variable, and the parent checks the signal and the actual debris on disk.
@Test func killedProcess() async throws {
    let env = ProcessInfo.processInfo.environment
    if let stage = env["TRANSFER_KILL"], let parent = env["TRANSFER_PARENT"] {
        let cache = await TransferCache(in: URL(fileURLWithPath: parent), privacy: Privacy()) { step in
            if step.rawValue == stage { kill(getpid(), SIGKILL) }
        }
        let visit = Transfers(cache: cache, source: { _ in Source() })
        await visit.send(.open(try await intent()))
        Issue.record("Did not reach checkpoint")
        return
    }
    for stage in ["created", "written", "synced", "renamed"] {
        let disk = try Disk()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--testing-library", "swift-testing", "--filter", "killedProcess"]
        child.environment = env.merging(["TRANSFER_PARENT": disk.base.path, "TRANSFER_KILL": stage]) { _, b in b }
        let output = Pipe()
        child.standardOutput = output
        child.standardError = output
        try child.run()
        child.waitUntilExit()
        #expect(child.terminationReason == .uncaughtSignal)
        #expect(child.terminationStatus == SIGKILL)
        #expect(disk.files.count == 1)
        #expect(disk.files.first?.hasSuffix(stage == "renamed" ? ".png" : ".part") == true)
        let cache = await disk.cache()
        #expect(disk.files.isEmpty)
        let visit = Transfers(cache: cache, source: { _ in Source() })
        await visit.send(.open(try await intent()))
        #expect(await visit.takeOpening() != nil)
        await visit.send(.close)
        #expect(disk.files.isEmpty)
    }
}
#endif

#if os(Linux)
@Test func noPrivateOutput() async throws {
    let env = ProcessInfo.processInfo.environment
    let name = "private-marker-71829.png"
    let bytes = "private-content-72816"
    if env["TRANSFER_OUTPUT"] != nil {
        try await checkSFTPOutput(name, bytes)
        let disk = try Disk()
        let visit = Transfers(cache: await disk.cache(), source: { _ in
            Source([Data(bytes.utf8)], error: .permission)
        })
        await visit.send(.open(try await intent(name)))
        #expect(await visit.state.phase == .failed(.permission))
        await #expect(throws: ImageFailure.refused) {
            try await adapter(visit).preview(path("/" + name), limit: 64) { _ in true }
        }
        await visit.send(.close)
        return
    }
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--testing-library", "swift-testing", "--filter", "noPrivateOutput"]
    child.environment = env.merging(["TRANSFER_OUTPUT": "1"]) { _, b in b }
    let output = Pipe()
    child.standardOutput = output
    child.standardError = output
    try child.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    child.waitUntilExit()
    #expect(child.terminationStatus == 0)
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.contains("noPrivateOutput() passed"))
    for value in [name, bytes, "/remote-files/"] {
        let leaked = text.contains(value)
        #expect(!leaked)
    }
}
#endif
