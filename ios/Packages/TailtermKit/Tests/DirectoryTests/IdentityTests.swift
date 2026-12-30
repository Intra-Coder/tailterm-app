import Directory
import Testing

private func entry(_ dns: String, keys: String = #"["k"]"#, _ more: String = "") -> String {
    #"{"OS":"linux","DNSName":"\#(dns)","sshHostKeys":\#(keys)\#(more)}"#
}

private func answer(self seed: String = #"{"OS":"linux","DNSName":"seed.lab.ts.net."}"#, _ peers: [String],
                    _ more: String = "") throws -> StatusAnswer {
    let list = peers.enumerated().map { #""p\#($0.offset)":\#($0.element)"# }.joined(separator: ",")
    return try #require(StatusAnswer(#"{"Self":\#(seed),"Peer":{\#(list)}\#(more)}"#))
}

struct IdentityTests {
    @Test func oneCanonicalFormForEveryOrigin() throws {
        for raw in ["desk.lab.ts.net", "DESK.Lab.TS.net", "desk.lab.ts.net.", "Desk.LAB.ts.NET."] {
            let name = try CanonicalName(raw)
            #expect(name.text == "desk.lab.ts.net" && name.kind == .full && name.label == "desk")
        }
        #expect(try CanonicalName("Desk").kind == .short)
        #expect(try CanonicalName("100.64.0.5").kind == .address)
        #expect(try CanonicalName("2024.lab.ts.net").kind == .full)
        #expect(try CanonicalName("desk") != CanonicalName("desk.lab.ts.net"))
        // The Kelvin sign and a dotted capital I would become ASCII letters in a Unicode lower case.
        for raw in ["des\u{212A}.lab.ts.net", "\u{130}.lab.ts.net", "a..ts.net", "desk.lab.ts.net..", " desk", "a_b.ts.net",
                    String(repeating: "a", count: 64) + ".ts.net", String(repeating: "a.", count: 124) + "ts.net"] {
            #expect(throws: CanonicalName.Failure.invalidLabel) { try CanonicalName(raw) }
        }
        #expect(throws: CanonicalName.Failure.outsideMagicDNS) { try CanonicalName("desk.example.com") }
        #expect(throws: CanonicalName.Failure.empty) { try CanonicalName(".") }
    }

    @Test func repetitionIsFoundAfterTheCanonicalForm() throws {
        let status = try answer([entry("desk.lab.ts.net"), entry("DESK.lab.ts.net."), entry("desk.other.ts.net")])
        #expect(status.machines.map(\.magicDNSName) == ["seed.lab.ts.net", "desk.lab.ts.net", "desk.other.ts.net"])
        #expect(status.machines.map(\.problem) == [nil, .repeated, nil])
        #expect(status.machines[1].hostKeyLines.isEmpty && status.machines[1].node == nil)
        // Self counts, and so does an entry that is not listed.
        let hidden = try answer([entry("Seed.lab.ts.net"), entry("tv.lab.ts.net"), entry("TV.lab.ts.net", keys: "[]")])
        #expect(hidden.machines.map(\.problem) == [.repeated, .repeated])
        #expect(hidden.reported.map(\.text).sorted() == ["seed.lab.ts.net", "tv.lab.ts.net"])
    }

    @Test func invalidNamesAreShownCleanOrCounted() throws {
        let status = try answer([entry("bad_name.lab.ts.net."), entry(#"a\u202eb\n\u0000 c.lab.ts.net"#), entry("desk.example.com"),
                                 entry(#" \u200b\n"#), entry(""), #"{"OS":"linux","sshHostKeys":["k"]}"#,
                                 entry("", keys: "[]")])
        let invalid = status.machines.filter { $0.problem != nil }
        #expect(invalid.map(\.magicDNSName) == ["ab c.lab.ts.net", "bad_name.lab.ts.net", "desk.example.com"])
        #expect(invalid.allSatisfy { $0.problem == .invalidName && $0.hostKeyLines.isEmpty })
        #expect(status.nameless == 3)
        #expect(status.reported.map(\.text) == ["seed.lab.ts.net"])
    }

    @Test func identifierOnlyWhenItNamesOneMachine() throws {
        let status = try answer([entry("a.lab.ts.net", #","ID":"n1CNTRL""#), entry("b.lab.ts.net", #","ID":"n2""#),
                                 entry("c.lab.ts.net", #","ID":"n2""#), entry("d.lab.ts.net", #","ID":"n 4""#),
                                 entry("e.lab.ts.net", #","ID":5"#)])
        #expect(status.machines.filter { !$0.isSelf }.map { $0.node ?? "" }.sorted() == ["", "", "", "", "n1CNTRL"])
        #expect(status.machines.first { $0.name == "a" }?.node == "n1CNTRL")
    }

    @Test func absenceNeedsARunningDaemon() throws {
        #expect(try answer([]).complete)
        #expect(try answer([], #","BackendState":"Running""#).complete)
        #expect(try !answer([], #","BackendState":"Starting""#).complete)
        // Reported even when the list leaves it out.
        #expect(try answer([entry("phone.lab.ts.net", keys: "null")]).reported.contains(CanonicalName("phone.lab.ts.net")))
        // Peers that cannot be read are not peers that are missing.
        for (peers, complete) in [("null", true), ("{}", true), ("[]", false), (#""x""#, false), (#"{"a":{},"b":7}"#, false)] {
            let status = try #require(StatusAnswer(#"{"Self":{"DNSName":"seed.lab.ts.net."},"Peer":\#(peers)}"#))
            #expect(status.complete == complete, "\(peers)")
        }
        #expect(StatusAnswer(#"{"Self":{}}"#)?.complete == true)
        // A state that is not a text says nothing about running.
        for state in ["null", "5", "true"] { #expect(try !answer([], #","BackendState":\#(state)"#).complete, "\(state)") }
        // One without a name that can be read may be any of them, listed or not.
        for name in ["", ".", " ", "\\u200b"] {
            for keys in [#"["ssh-ed25519 k"]"#, "null"] {
                #expect(try !answer([entry("a.lab.ts.net"), entry(name, keys: keys)]).complete, "\(name) \(keys)")
            }
        }
        #expect(try !answer([#"{"OS":"linux"}"#]).complete)
        #expect(try answer([entry("bad_name.lab.ts.net")]).complete)
    }

    /// With an SSH key it says who the Machine is, whatever its row. Named without one, it does not.
    @Test func onlyAKeyOrAListedRowInforms() throws {
        let status = try answer(self: #"{"OS":"linux","DNSName":"seed.lab.ts.net."}"#, [
            entry("key.lab.ts.net"), entry("twice.lab.ts.net"), entry("twice.lab.ts.net", keys: "[]"),
            entry("space.lab.ts.net "), #"{"DNSName":"noos.lab.ts.net","sshHostKeys":["k"]}"#,
            entry("strange.lab.ts.net", keys: "7"), entry("number.lab.ts.net", keys: "[7]"),
            entry("bare.lab.ts.net", keys: "[]"), entry("blank.lab.ts.net", keys: #"[" "]"#), entry("null.lab.ts.net", keys: "null"),
        ])
        #expect(status.informed.map(\.label).sorted() == ["key", "noos", "number", "space", "strange", "twice"])
        #expect(status.reported.map(\.label).sorted()
            == ["bare", "blank", "key", "noos", "null", "number", "seed", "space", "strange", "twice"])
        // Self is listed without a key. Repeated, its row cannot connect and is still there.
        let own = try answer([entry("seed.lab.ts.net", keys: "[]")])
        #expect(own.informed.map(\.label) == ["seed"] && own.machines.map(\.problem) == [.repeated])
    }

    /// A space at the end is not another name, and it hides nothing.
    @Test func anInvalidEndDoesNotHideARepetition() throws {
        for rows in [["desk.lab.ts.net", "desk.lab.ts.net "], ["DESK.lab.ts.net ", "desk.lab.ts.net"],
                     ["desk.lab.ts.net", "desk.lab.ts.net.", #"\u200bdesk.lab.ts.net"#]] {
            let listed = try answer(rows.map { entry($0) }).machines.filter { !$0.isSelf }
            #expect(listed.map(\.problem) == [.repeated] && listed.map(\.magicDNSName) == ["desk.lab.ts.net"])
        }
        let alone = try answer([entry("desk.lab.ts.net ")]).machines.filter { !$0.isSelf }
        #expect(alone.map(\.problem) == [.invalidName] && alone[0].hostKeyLines.isEmpty)
    }
}
