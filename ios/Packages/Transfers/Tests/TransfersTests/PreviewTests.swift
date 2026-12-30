import FileBrowser
import FileListing
import Foundation
import Synchronization
import Testing
import Transfers

@Test func previewLimit() async throws {
    let disk = try Disk()
    let mib = Data(repeating: 3, count: 1024 * 1024)
    let blocks = Array(repeating: mib, count: 64)
    let visit = Transfers(cache: await disk.cache(), source: { target in
        Source(target == path("/exact.png") ? blocks : blocks + [Data([1])])
    })
    let exact = try await visit.preview(path("/exact.png"))
    #expect(try exact.resourceValues(forKeys: [.fileSizeKey]).fileSize == 64 * 1024 * 1024)
    await #expect(throws: TransferFailure.tooLarge) { try await visit.preview(path("/extra.png")) }
    #expect(disk.files.count == 1)
    await visit.cancelPreviews()
    #expect(disk.files.isEmpty)
    await visit.send(.open(try await intent(size: 1)))
    let url = try #require(await visit.takeOpening()?.url)
    #expect(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == 64 * 1024 * 1024 + 1)
    await visit.send(.close)
}

@Test func previewPool() async throws {
    try await previewAfterBrowserReconnect()
    try await stalePreviewFailure()
    let disk = try Disk()
    let gate = Gate()
    let calls = Mutex<[RemotePath]>([])
    let visit = Transfers(cache: await disk.cache(), source: { target in
        calls.withLock { $0.append(target) }
        return Source(last: target == path("/foto.png") ? nil : gate)
    })
    let requests = [0, 0, 1, 2, 3, 4].map { n in
        Task { try await visit.preview(path("/\(n).png")) }
    }
    try await eventually { await gate.count >= 4 }
    await visit.send(.open(try await intent()))
    #expect(await visit.takeOpening() != nil)
    #expect(await gate.count == 4)
    #expect(calls.withLock { $0.count } == 5)
    await gate.release()
    var urls: [URL] = []
    for request in requests { urls.append(try await request.value) }
    #expect(urls[0] == urls[1])
    #expect(Set(urls).count == 5)
    #expect(calls.withLock { $0.count } == 6)
    await visit.cancelPreviews()
    #expect(disk.files.count == 1)
    await visit.send(.close)
    #expect(disk.files.isEmpty)
}

@Test func cancelBatch() async throws {
    try await previewEndMatrix()
    try await previewAcrossCleanup()
    try await grantAcrossBatches()
    try await previewIdentityAfterClose()
    try await previewMainDrop()
    try await vpnAndFileErrors()
    let disk = try Disk()
    let gate = Gate()
    let visit = Transfers(cache: await disk.cache(), source: { _ in Source(last: gate) })
    let requests = (0..<4).map { n in Task { try await visit.preview(path("/\(n).png")) } }
    try await eventually { await gate.count == 4 }
    await visit.cancelPreviews()
    for request in requests { await #expect(throws: TransferFailure.cancelled) { try await request.value } }
    #expect(disk.files.isEmpty)
}
