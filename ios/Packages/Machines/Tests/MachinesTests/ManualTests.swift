import Machines
import Testing

struct ManualTests {
    @Test func acceptsAndroidNamesAndAddresses() throws {
        let longest = String(repeating: "a", count: 63)
        for (input, expected) in [
            ("  HomeLab. ", "homelab"), ("A", "a"), ("0-a", "0-a"), ("a--z", "a--z"),
            ("Box.example.ts.net.", "box.example.ts.net"), ("X.TS.NET", "x.ts.net"),
            ("box.123.ts.net", "box.123.ts.net"), ("123.ts.net", "123.ts.net"), (longest, longest),
            ("100.64.0.0.", "100.64.0.0"), ("100.127.255.255", "100.127.255.255"),
        ] {
            #expect(try ManualAddress(input).name == expected)
        }
    }

    @Test func rejectsInvalidInputWithReason() {
        for (reason, inputs) in [
            (ManualAddress.Failure.empty, ["", "   "]),
            (.invalidLabel, ["desk:22", "ssh://desk", "-bad", "bad-", "a..ts.net", "two words", "user@host", "a_b",
                             "á", "box..", String(repeating: "a", count: 64)]),
            (.numericName, ["100", "123."]),
            (.outsideMagicDNS, ["example.com", "ts.net", "x.ts.net.example"]),
            (.invalidIPv4, ["100.64.0", "100.64.0.256", "100.064.1.1", "100.64.00.1", "100.64.1.01"]),
            (.outsideTailnet, ["192.168.0.1", "100.63.255.255", "100.128.0.0", "198.51.100.3"]),
            (.ipv6, ["fd7a:115c:a1e0::1", "::1"]),
        ] {
            for input in inputs {
                #expect(throws: reason) { try ManualAddress(input) }
            }
        }
    }
}
