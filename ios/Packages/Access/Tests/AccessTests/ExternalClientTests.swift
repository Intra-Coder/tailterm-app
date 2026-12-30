#if os(Linux)
import Foundation
import Testing

// Use SwiftPM's actual scratch directory. The offline CI checkout is read-only.
@Test(.timeLimit(.minutes(1))) func publicClient() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../..").standardizedFileURL
    let modules = URL(fileURLWithPath: CommandLine.arguments[0])
        .deletingLastPathComponent().appendingPathComponent("Modules")
    let client = Process()
    client.executableURL = URL(fileURLWithPath: "/bin/bash")
    client.currentDirectoryURL = root
    client.arguments = ["contracts/Access/check-client.sh", modules.path]
    try client.run()
    client.waitUntilExit()
    #expect(client.terminationStatus == 0)
}
#endif
