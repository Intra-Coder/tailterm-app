import Foundation
import Testing
import UIKit
@testable import Tailterm

/// What the app declares to the system, read from the bundle that hosts the tests.
struct PlatformBundleTests {
    private var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }

    @Test func noLinkOpensTheApp() {
        #expect(info["CFBundleURLTypes"] == nil)
    }

    @Test func runsFromIOS26OnIPhoneAndIPad() {
        #expect(info["MinimumOSVersion"] as? String == "26.0")
        #expect((info["UIDeviceFamily"] as? [Int])?.sorted() == [1, 2])
    }

    @Test func speaksOnlyPortuguese() {
        #expect(info["CFBundleLocalizations"] as? [String] == ["pt-BR"])
        #expect(info["CFBundleDevelopmentRegion"] as? String == "pt-BR")
    }

    @Test @MainActor func opensOnTheSurfaceWithTheMarkOfTheAppearance() throws {
        let screen = info["UILaunchScreen"] as? [String: Any]
        #expect(screen?["UIColorName"] as? String == "Surface")
        #expect(screen?["UIImageName"] as? String == "Mark")
        var marks: [Data] = []
        for (style, expected) in [(UIUserInterfaceStyle.light, [0xFA, 0xFA, 0xF7]), (.dark, [0x0D, 0x10, 0x15])] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let color = try #require(UIColor(named: "Surface", in: .main, compatibleWith: traits))
            var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            #expect(color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha))
            #expect([red, green, blue].map { Int(($0 * 255).rounded()) } == expected)
            let mark = try #require(UIImage(named: "Mark", in: .main, compatibleWith: traits))
            marks.append(UIGraphicsImageRenderer(size: mark.size).pngData { _ in mark.draw(at: .zero) })
        }
        #expect(marks.count == 2 && marks[0] != marks[1])
    }
}
