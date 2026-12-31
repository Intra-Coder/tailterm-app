import SwiftUI
import TerminalInput
import UIKit

/// The colours of the terminal, the same as on Android, in light and dark.
enum SessionScheme {
    static let background = color(0x0D1015)
    static let foreground = color(0xC4C9D2)
    static let bar = color(0x131820)
    static let barText = color(0xE6EBF2)
    static let muted = color(0x8A9199)
    static let key = color(0x1D2430)
    static let outline = color(0x2A3342)
    static let accent = color(0x7AD6A2)
    static let onAccent = color(0x072917)

    private static let named: [UInt32] = [
        0x0D1015, 0xE06C75, 0x98C379, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xABB2BF,
        0x828997, 0xE9989E, 0xB7D5A1, 0xEDD3A3, 0x90C7F4, 0xD7A0E7, 0x89CCD4, 0xC4C9D2,
    ]
    /// The 16 colours, then the cube of 216 and the 24 greys that every terminal shares.
    private static let palette: [UIColor] = named.map(color) + (0..<216).map { index in
        func level(_ step: Int) -> UInt32 { step == 0 ? 0 : UInt32(55 + 40 * step) }
        return color(level(index / 36) << 16 | level(index / 6 % 6) << 8 | level(index % 6))
    } + (0..<24).map { UInt32(8 + 10 * $0) }.map { color($0 << 16 | $0 << 8 | $0) }

    static func color(_ value: TextColor, standard: UIColor) -> UIColor {
        switch value {
        case .standard: standard
        case .palette(let index): palette[Int(index)]
        case .rgb(let red, let green, let blue): color(UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue))
        }
    }

    private static func color(_ rgb: UInt32) -> UIColor {
        UIColor(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}
