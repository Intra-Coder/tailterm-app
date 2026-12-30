extension KeyStroke: CustomStringConvertible, CustomReflectable {
    public var description: String { "KeyStroke" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public struct Modifiers: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue & 7 }
        public static let shift = Self(rawValue: 1)
        public static let alt = Self(rawValue: 2)
        public static let control = Self(rawValue: 4)
    }

    public enum Key: Sendable, Equatable {
        case enter, tab, escape, backspace
        case up, down, left, right, home, end, insert, delete, pageUp, pageDown
        case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
        case pad(Pad)
    }

    public enum Pad: Int, CaseIterable, Sendable {
        case zero, one, two, three, four, five, six, seven, eight, nine
        case multiply, add, comma, subtract, decimal, divide, enter, equal
    }

    private static func sequence(_ suffix: String) -> Self {
        Self(bytes: [27] + suffix.utf8)
    }

    /// The layout already applied Shift. Only Shift-Space has a separate report.
    public static func character(_ value: Character, _ modifiers: Modifiers = []) -> Self? {
        guard let plain = text(String(value)) else { return nil }
        let mask = value == " " ? modifiers : modifiers.subtracting(.shift)
        if mask.contains(.shift) || mask.contains(.control) {
            if !mask.contains(.shift), let legacy = control(value) {
                return Self(bytes: (mask.contains(.alt) ? [27] : []) + legacy.bytes)
            }
            guard value.unicodeScalars.count == 1, let scalar = value.unicodeScalars.first else {
                return nil
            }
            return sequence("[\(scalar.value);\(mask.rawValue + 1)u")
        }
        return mask.contains(.alt) ? Self(bytes: [27] + plain.bytes) : plain
    }

    /// termlib 0.4.0, libvterm/src/keyboard.c. Modified SS3 keys also use CSI.
    public static func special(_ key: Key, _ modifiers: Modifiers = [], cursor: Bool = false,
                               keypad: Bool = false, newline: Bool = false) -> Self {
        let parameter = modifiers.rawValue + 1
        func final(_ letter: String, ss3: Bool) -> Self {
            if !modifiers.isEmpty { return sequence("[1;\(parameter)" + letter) }
            return sequence((ss3 ? "O" : "[") + letter)
        }
        func numbered(_ number: Int) -> Self {
            sequence(modifiers.isEmpty ? "[\(number)~" : "[\(number);\(parameter)~")
        }
        func literal(_ byte: UInt8) -> Self {
            if !modifiers.intersection([.shift, .control]).isEmpty {
                return sequence("[\(byte);\(parameter)u")
            }
            return Self(bytes: modifiers.contains(.alt) ? [27, byte] : [byte])
        }
        switch key {
        case .enter: return newline ? Self(bytes: [13, 10]) : literal(13)
        case .escape: return literal(27)
        case .backspace: return literal(127)
        case .tab:
            if modifiers == .shift { return sequence("[Z") }
            return modifiers.contains(.shift) ? final("Z", ss3: false) : literal(9)
        case .up: return final("A", ss3: cursor)
        case .down: return final("B", ss3: cursor)
        case .left: return final("D", ss3: cursor)
        case .right: return final("C", ss3: cursor)
        case .home: return final("H", ss3: cursor)
        case .end: return final("F", ss3: cursor)
        case .insert: return numbered(2)
        case .delete: return numbered(3)
        case .pageUp: return numbered(5)
        case .pageDown: return numbered(6)
        case .f1: return final("P", ss3: true)
        case .f2: return final("Q", ss3: true)
        case .f3: return final("R", ss3: true)
        case .f4: return final("S", ss3: true)
        case .f5: return numbered(15)
        case .f6: return numbered(17)
        case .f7: return numbered(18)
        case .f8: return numbered(19)
        case .f9: return numbered(20)
        case .f10: return numbered(21)
        case .f11: return numbered(23)
        case .f12: return numbered(24)
        case .pad(let pad):
            if keypad { return final(String(Array("pqrstuvwxyjklmnoMX")[pad.rawValue]), ss3: true) }
            return literal(Array("0123456789*+,-./\n=".utf8)[pad.rawValue])
        }
    }

    public enum WheelFormat: Sendable { case x10, utf8, sgr, rxvt }

    /// One notch at a zero-based cell. Coordinates cannot carry terminal commands.
    public static func wheel(up: Bool, column: Int, row: Int, format: WheelFormat) -> Self {
        let button = up ? 64 : 65
        let x = min(max(column, 0), 65502)
        let y = min(max(row, 0), 65502)
        switch format {
        case .sgr: return sequence("[<\(button);\(x + 1);\(y + 1)M")
        case .rxvt: return sequence("[\(button + 32);\(x + 1);\(y + 1)M")
        case .x10:
            return Self(bytes: [27, 91, 77, UInt8(button + 32), UInt8(clamping: x + 33), UInt8(clamping: y + 33)])
        case .utf8:
            let coordinates = String(decoding: [UInt16(x + 33), UInt16(y + 33)], as: UTF16.self)
            return Self(bytes: [27, 91, 77, UInt8(button + 32)] + coordinates.utf8)
        }
    }
}
