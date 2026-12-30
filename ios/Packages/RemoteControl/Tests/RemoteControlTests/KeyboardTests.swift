import RemoteControl
import RemoteScreen
import Testing

private let bs: UInt32 = 0xff08, del: UInt32 = 0xffff, enter: UInt32 = 0xff0d
private let smile: UInt32 = 0x0101f600

private func taps(_ codes: [UInt32]) -> [RemoteInput] {
    codes.flatMap { [.key(keysym: $0, pressed: true), .key(keysym: $0, pressed: false)] }
}

private func check(_ edits: [Edit], _ codes: [UInt32], at location: SourceLocation = #_sourceLocation) {
    let c = RemoteControl(viewport: fitted())
    let events = edits.flatMap { c.handle(.edit($0)).inputs }
    #expect(events == taps(codes), sourceLocation: location)
}

@Test func unicodeAndControls() {
    check([.commit("aZ5 éçÿ€😀က")], [97, 90, 53, 32, 233, 231, 255, 0x010020ac, smile, 0x01001000])
    check([.commit("\n\r\t\u{8}\u{7f}\u{1b}")], [enter, enter, 0xff09, bs, del, 0xff1b])
    let c = RemoteControl(viewport: fitted())
    let result = c.handle(.edit(.commit("Aé😀\n\0z\u{1}\u{85}")))
    #expect(result.unsupportedCount == 3)
    #expect(result.inputs == taps([65, 233, smile, enter, 122]))
    check([.commit("e\u{301}𐐷")], [101, 0x01000301, 0x01010437])
}

@Test func specialKeys() {
    let keys: [SpecialKey] = [.backspace, .enter, .tab, .escape, .delete, .left, .up, .right, .down]
    check(keys.map(Edit.control), [bs, enter, 0xff09, 0xff1b, del, 0xff51, 0xff52, 0xff53, 0xff54])
    check([.keyDown(.enter), .keyUp(.enter), .keyDown(.backspace), .keyUp(.backspace),
           .keyDown(.delete), .keyUp(.delete)], [enter, bs, del])
}

@Test func lineBreaks() {
    check([.commit("a\r\nb\rc\nd"), .commit("\r\n")], [97, enter, 98, enter, 99, enter, 100, enter])
    check([.compose("x\r\ny"), .finish], [120, enter, 121])
}

@Test func composingAndCommit() {
    let c = RemoteControl(viewport: fitted())
    #expect(c.run(.edit(.compose("se")), .edit(.compose("seg"))).isEmpty)
    #expect(c.run(.edit(.commit("seg")), .edit(.finish)) == taps([115, 101, 103]))
    check([.compose("é"), .finish, .finish], [233])
    check([.compose("a"), .delete(before: 1, after: 0), .commit("á")], [225])
    check([.compose("a"), .compose("ab"), .delete(before: 1, after: 0), .commit("ac"), .finish], [97, 99])
    check([.compose("ab"), .delete(before: 1, after: 0), .finish, .delete(before: 1, after: 0)], [97, bs])
    check([.compose("ab"), .clear, .finish], [])
}

@Test func autocorrectionAndRegions() {
    check([.compose("abc"), .mark(0, 3), .finish], [97, 98, 99])
    check([.commit("abc"), .mark(0, 3), .compose("xy"), .commit("xyz")],
          [97, 98, 99, bs, bs, bs, 120, 121, 122])
    check([.commit("abc"), .replace(3, 0, "xy")], [97, 98, 99, bs, bs, bs, 120, 121])
    check([.compose("ab"), .replace(0, 2, "xy"), .finish], [97, 98, bs, bs, 120, 121])
    check([.mark(0, 3), .keyDown(.backspace), .commit("é")], [bs, bs, bs, 233])
    check([.mark(0, 2), .compose(""), .delete(before: 1, after: 0), .finish], [bs, bs])
}

@Test func localDeleteAndSurrogates() {
    let back = Edit.delete(before: 1, after: 0)
    check([.compose("😀a"), .delete(before: 1, after: 0, unit: .scalar), .finish], [smile])
    check([.compose("😀a"), .delete(before: 2, after: 0, unit: .scalar), .finish], [])
    check([.compose("😀a"), back, back, back, .finish], [bs])
    check([.compose("😀"), .keyDown(.backspace), .keyDown(.backspace), .finish], [bs])
    check([.compose("ab")] + Array(repeating: .keyDown(.backspace), count: 3), [bs])
    check([.compose("e\u{301}"), back, .finish], [101])
    check([.compose("😀"), .delete(before: 3, after: 1), .finish], [bs, del])
    check([back, .delete(before: 2, after: 0)], [bs, bs, bs])
    check([.delete(before: -1, after: 2), .delete(before: 0, after: 1)], [del, del, del])
}

@Test func boundedDeletions() {
    let all = Array(repeating: bs, count: 64)
    check([.delete(before: .max, after: 0)], all)
    check([.delete(before: .max, after: 0, unit: .scalar)], all)
    check([.delete(before: 10, after: 100)], Array(all.prefix(10)) + Array(repeating: del, count: 54))
    check([.delete(before: 0, after: .max)], Array(repeating: del, count: 64))
    check([.replace(.min, .max, "x")], all + [120])
    check([.mark(.max, .min), .commit("x")], all + [120])
    check([.mark(0, 40), .compose("x"), .replace(0, 50, "y")],
          Array(all.prefix(40)) + [120] + Array(all.prefix(24)) + [121])
}

@Test func visibleControlsAndEnter() {
    check([.action], [enter])
    for key in [Edit.action, .keyDown(.enter), .control(.enter)] {
        check([.compose("ab"), key, .finish], [97, 98, enter])
    }
    check([.compose("😀a"), .control(.backspace), .control(.delete), .keyDown(.delete),
           .control(.enter), .control(.backspace)], [smile, enter, bs])
}

@Test func duplicateWindowAndRepeats() {
    let c = RemoteControl(viewport: fitted())
    #expect(c.run(.edit(.action, at: 1000)) == taps([enter]))
    #expect(c.run(.edit(.keyDown(.enter), at: 1010)).isEmpty)
    #expect(c.run(.edit(.commit("\n"), at: 1050)).isEmpty)
    #expect(c.run(.edit(.keyDown(.enter), at: 1051)) == taps([enter]))
    #expect(c.run(.edit(.delete(before: 1, after: 0), at: 1100), .edit(.keyDown(.backspace), at: 1105),
                  .edit(.delete(before: 1, after: 0), at: 1110)) == taps([bs, bs]))
    check(Array(repeating: .delete(before: 1, after: 0), count: 4), [bs, bs, bs, bs])
    check(Array(repeating: .keyDown(.backspace), count: 3), [bs, bs, bs])
    check([.action, .control(.enter), .action], [enter, enter, enter])
    check([.keyDown(.backspace), .delete(before: 3, after: 0)], [bs, bs, bs])
    check([.compose("ab"), .keyDown(.backspace), .delete(before: 1, after: 0), .finish], [97])
    check([.keyDown(.delete), .delete(before: 0, after: 1)], [del])
}

@Test func rotationFocusAndRetry() {
    let old = RemoteControl(viewport: fitted())
    #expect(old.run(.edit(.compose("a")), .resize(width: 800, height: 400), .edit(.finish)) == taps([97]))
    #expect(old.run(.edit(.compose("b")), .focusLost, .edit(.finish)).isEmpty)
    #expect(old.run(.edit(.action), .edit(.compose("c")), .closed) == taps([enter]))
    let fresh = RemoteControl(viewport: fitted())
    #expect(old.run(.edit(.commit("d")), .edit(.keyDown(.enter)), .edit(.delete(before: 1, after: 0)),
                    .edit(.action), .edit(.control(.backspace)), .active, .edit(.finish)).isEmpty)
    #expect(fresh.run(.edit(.finish), .edit(.keyDown(.enter))) == taps([enter]))
}

@Test func redactedDiagnostics() {
    let sentinel = "never-echo-793"
    let c = RemoteControl(viewport: fitted())
    for edit in [Edit.compose(sentinel), .commit(sentinel + "\0"), .replace(0, 1, sentinel)] {
        let event = ControlEvent.edit(edit)
        let result = c.handle(event)
        for value: Any in [edit, event, result, c] {
            var output = ""
            dump(value, to: &output)
            #expect(!output.contains(sentinel))
            #expect(!String(describing: value).contains(sentinel))
            #expect(!String(reflecting: value).contains(sentinel))
        }
    }
}

@Test func duplicateDoesNotConsumeNextRepeat() {
    check([.action, .keyDown(.enter), .keyDown(.enter)], [enter, enter])
    check([.commit("\n"), .action, .commit("\n")], [enter, enter])
    let c = RemoteControl(viewport: fitted())
    #expect(c.run(.edit(.action, at: 200), .edit(.keyDown(.enter), at: 100)) == taps([enter, enter]))
}

@Test func clearKeepsEnterEchoWindow() {
    for reset in [ControlEvent.edit(.clear, at: 5), .focusLost] {
        let c = RemoteControl(viewport: fitted())
        #expect(c.run(.edit(.action, at: 0), .edit(.compose("x"), at: 2), reset,
                      .edit(.keyDown(.enter), at: 10)) == taps([enter]))
        #expect(c.run(.edit(.keyDown(.enter), at: 11)) == taps([enter]))
    }
}
