import Foundation
import Testing
@testable import RemoteScreen

func hex(_ text: String) -> [UInt8] {
    stride(from: 0, to: text.count, by: 2).map {
        UInt8(text.dropFirst($0).prefix(2), radix: 16)!
    }
}

@Test func challengeVectors() throws {
    // VncSessionTest and FakeVncServer, plus a surrogate pair and a non-Latin-1 unit.
    for (password, expected) in [
        ("", "491e890de9ace932838a49792f2213f3"),
        ("abc", "9c22b4f2088c3465a1562c4b9d6edb04"),
        ("123456789", "83dd2b4dbd04367f28578fdd5b142740"),
        ("páss", "5fb02f4e6ec9fda06c41df1f35015138"),
        ("a\0b", "3d2772a167f306f5a1c80e394b57d309"),
        ("password", "b866924125c8eebb9debc1db61c538e2"),
        ("Łbc", "a3882fe6d3dfdd904ab2e13b1ca0ee1a"),
        ("😀", "13c99b81358f83d9b78041d33ed8c9ec"),
    ] {
        var units = Array(password.utf16)
        let secret = SecretBuffer(&units)
        #expect(units.allSatisfy { $0 == 0 })
        let actual = try secret.response(to: Array(0...15))
        #expect(actual == hex(expected))
    }
}

@Test func publishedDESBlocks() throws {
    // Go crypto/des encryptDESTests, first two vectors, with a zero key.
    var units: [UInt16] = [0]
    let response = try SecretBuffer(&units).response(to: hex("0000000000000000ffffffffffffffff"))
    #expect(response == hex("8ca64de9c1b123a7355550b2150e2451"))
}

private final class Erasures: @unchecked Sendable {
    private let lock = NSLock()
    private var kinds: [Wipe] = []
    func observe(_ kind: Wipe, _ zeroed: Bool) {
        #expect(zeroed)
        lock.withLock { kinds.append(kind) }
    }
    var seen: [Wipe] { lock.withLock { kinds } }
}

@Test(.timeLimit(.minutes(1))) func authenticationWipesBeforeTransportReturns() async {
    for stalled in [false, true] {
        let audit = Erasures()
        await Wipe.$observer.withValue(audit.observe) {
            let peer = Peer(greeting)
            let screen = RemoteScreen(link: peer)
            let run = Task { await screen.start() }
            #expect(await screen.next() == .passwordRequired)
            await peer.gate(stalled)
            await peer.holdClose(stalled)
            await submit(screen)
            if stalled { await peer.waitForWrite() } else { await peer.waitForRead() }
            #expect(audit.seen.contains(.challenge))
            #expect(audit.seen.contains(.key))
            #expect(audit.seen.contains(.response) == !stalled)
            var output = ""
            dump(screen, to: &output)
            let safe = output == "- <redacted> #0\n"
            #expect(safe)
            #expect(Mirror(reflecting: screen).children.isEmpty)
            #expect(String(describing: screen) == "<redacted>")
            #expect(String(reflecting: screen) == "<redacted>")
            let closing = Task { await screen.close() }
            #expect(await screen.next() == .closed(.closedByOwner))
            #expect(audit.seen.contains(.response))
            await peer.holdClose(false)
            await closing.value
            await run.value
            #expect(audit.seen.count == 3)
        }
    }
}
