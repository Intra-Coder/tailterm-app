import Testing
@testable import Shell

@Test func specialKeyBytes() {
    let keys: [KeyStroke.Key] = [.up, .down, .left, .right, .home, .end, .insert, .delete,
        .pageUp, .pageDown, .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]
    let suffixes = ["[A", "[B", "[D", "[C", "[H", "[F", "[2~", "[3~", "[5~", "[6~",
                    "OP", "OQ", "OR", "OS", "[15~", "[17~", "[18~", "[19~", "[20~", "[21~", "[23~", "[24~"]
    for (key, suffix) in zip(keys, suffixes) {
        #expect(KeyStroke.special(key).bytes == esc + bytes(suffix))
        let application = suffix.hasSuffix("~") ? suffix : "O" + suffix.dropFirst()
        #expect(KeyStroke.special(key, cursor: true).bytes == esc + bytes(application))
        let modified = suffix.hasSuffix("~") ? String(suffix.dropLast()) + ";8~" : "[1;8" + String(suffix.dropFirst())
        #expect(KeyStroke.special(key, [.shift, .control, .alt], cursor: true).bytes == esc + bytes(String(modified)))
    }
    #expect(KeyStroke.special(.tab, .shift).bytes == esc + bytes("[Z"))
    #expect(KeyStroke.special(.tab, [.shift, .control]).bytes == esc + bytes("[1;6Z"))
    #expect(KeyStroke.special(.enter, .control).bytes == esc + bytes("[13;5u"))
    #expect(KeyStroke.special(.enter, newline: true).bytes == [13, 10])
    #expect(KeyStroke.special(.escape, .alt).bytes == [27, 27])
    #expect(KeyStroke.special(.backspace, .alt).bytes == [27, 127])
    for (index, key) in KeyStroke.Pad.allCases.enumerated() {
        let plain = Array("0123456789*+,-./\n=".utf8)[index]
        let app = Array("pqrstuvwxyjklmnoMX".utf8)[index]
        #expect(KeyStroke.special(.pad(key)).bytes == [plain])
        #expect(KeyStroke.special(.pad(key), keypad: true).bytes == [27, 79, app])
        #expect(KeyStroke.special(.pad(key), .alt, keypad: true).bytes == esc + bytes("[1;3") + [app])
    }
}

@Test func classicControls() {
    for ascii in Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz@[\\]^_ ?".utf8) {
        let character = Character(Unicode.Scalar(ascii))
        let control: UInt8 = ascii == 63 ? 127 : ascii & 31
        #expect(KeyStroke.character(character, .control)?.bytes == [control])
        #expect(KeyStroke.character(character, [.alt, .control])?.bytes == [27, control])
    }
    #expect(KeyStroke.character("1", .control)?.bytes == esc + bytes("[49;5u"))
    #expect(KeyStroke.character("ç", .alt)?.bytes == esc + bytes("ç"))
    #expect(KeyStroke.character(" ", .shift)?.bytes == esc + bytes("[32;2u"))
    #expect(KeyStroke.character("A", [.shift, .control])?.bytes == [1])
    for unsafe: Character in ["\r", "\n", "\u{1b}", "\u{9d}", "\u{2028}", "\0"] {
        #expect(KeyStroke.character(unsafe, .alt) == nil)
    }
    #expect(String(reflecting: KeyStroke.enter).contains("13") == false)
    #expect(String(describing: KeyStroke.text("abc")!).contains("97") == false)
}

@Test func boundedWheelReports() {
    #expect(KeyStroke.wheel(up: true, column: 300, row: -2, format: .x10).bytes == [27,91,77,96,255,33])
    #expect(KeyStroke.wheel(up: true, column: 199, row: 0, format: .utf8).bytes == esc + bytes("[M`è!"))
    #expect(KeyStroke.wheel(up: false, column: 4, row: 9, format: .sgr).bytes == esc + bytes("[<65;5;10M"))
    #expect(KeyStroke.wheel(up: true, column: 4, row: 9, format: .rxvt).bytes == esc + bytes("[96;5;10M"))
}
