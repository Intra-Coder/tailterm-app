import Access
import Foundation
import Testing
@testable import TransportBridge

struct ValuesTests {
    /// The strings of the header, as Go declares them, against the ones used here.
    @Test func everyTextOfTheTransportHasItsValue() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../Transport").standardizedFileURL
        let source = try ["codes.go", "connection.go", "files.go"].map {
            try String(contentsOf: folder.appending(path: $0), encoding: .utf8)
        }.joined()
        var texts: [Substring: Set<String>] = [:]
        for match in source.matches(of: /(?m)^\t(Code|End|Event|Kind)\w+ += "(\w+)"/) {
            texts[match.1, default: []].insert(String(match.2))
        }
        // A write after the end of the shell fails with that end, which Access may name too.
        #expect(texts["Code"] == Set(SSHCode.allCases.map(\.rawValue)).subtracting(["eof"]))
        let events = try #require(texts["Event"])
        for kind in events where kind != "ended" {
            #expect(event(kind, code: "dropped") != .ended(.internal))
        }
        #expect(events.contains("ended"))
        #expect(texts["End"] == ["exited", "signal", "eof"])
        #expect(texts["Kind"] == ["file", "folder", "link", "other"])
    }

    private func event(_ kind: String, code: String = "") -> SSHEvent {
        SSHEvent(kind: kind, data: Data([7, 0, 255]), question: 3, rekey: true, code: code)
    }

    @Test func eventsKeepTheirBytesAndTheirCause() {
        #expect(event("hostKey") == .hostKey([7, 0, 255], question: 3, rekey: true))
        #expect(event("banner") == .banner([7, 0, 255]))
        #expect(event("loggedIn") == .loggedIn)
        #expect(event("ended", code: "loginRefused") == .ended(.loginRefused))
        #expect(event("ended", code: "new code") == .ended(.internal))
        #expect(event("new kind") == .ended(.internal))
    }

    @Test func outputTellsBytesFromEachEnd() {
        func output(_ end: String) -> SSHOutput {
            SSHOutput(data: nil, isError: false, ended: true, end: end, status: 40)
        }
        #expect(SSHOutput(data: Data([1]), isError: true, ended: false, end: "", status: 0) == .data([1], isError: true))
        #expect(output("exited") == .exited(40))
        #expect(output("signal") == .signal)
        #expect(output("eof") == .eof)
        #expect(output("dropped") == .ended(.dropped))
        #expect(output("") == .ended(.internal))
    }

    @Test func errorsCarryOnlyACode() {
        func error(_ text: String) -> NSError {
            NSError(domain: "go", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
        }
        #expect(SSHCode(error("permission")) == .permission)
        #expect(SSHCode(error("text from elsewhere")) == .internal)
    }

    @Test func absentAttributesStayAbsent() {
        let bare = RemoteAttributes(kind: "file", mode: nil, size: nil, owner: nil, modified: nil)
        #expect(bare == RemoteAttributes(kind: .file))
        let full = RemoteAttributes(kind: "folder", mode: 0, size: 0, owner: (0, 0), modified: 0)
        #expect(full == RemoteAttributes(kind: .folder, mode: 0, size: 0, user: 0, group: 0, modified: 0))
        #expect(RemoteAttributes(kind: "socket", mode: nil, size: nil, owner: nil, modified: nil) == nil)
    }

    /// Only a thread that belongs to nobody else may wait for the network.
    @Test func blockingIsForAThreadOfItsOwn() async {
        #expect(!Blocking.allowed)
        #expect(await MainActor.run { !Blocking.allowed })
        let alone = await withCheckedContinuation { continuation in
            DispatchQueue(label: "test").async { continuation.resume(returning: Blocking.allowed) }
        }
        #expect(alone)
    }

    /// Access looks for the end of the connection from its own tasks until it accepts the key.
    @Test func aProbeNeedsAThreadOfItsOwnOnlyAfterTheYes() async {
        let rule = ProbeRule()
        #expect(rule.allowed)
        #expect(await MainActor.run { rule.allowed })
        rule.answer(false)
        #expect(rule.allowed)
        rule.answer(true)
        #expect(!rule.allowed)
        #expect(await MainActor.run { !rule.allowed })
        let alone = await withCheckedContinuation { continuation in
            DispatchQueue(label: "test").async { continuation.resume(returning: rule.allowed) }
        }
        #expect(alone)
    }
}
