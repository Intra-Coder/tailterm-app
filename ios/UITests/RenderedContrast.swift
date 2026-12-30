import UIKit
import XCTest

extension MachineUITests {
    /// Keep Xcode's audit on the full list. When its estimate flags text, also
    /// check the ink and background inside that very label's rendered bounds.
    /// No exceptions by name, device or colour. Missing pixels fail the audit.
    @MainActor
    func auditList(_ app: XCUIApplication) throws {
        let window = app.windows.firstMatch
        let image = try XCTUnwrap(window.screenshot().image.cgImage)
        let bounds = window.frame
        let search = app.searchFields.firstMatch
        let searchFrame = search.exists ? search.frame : CGRect.null
        let scale = CGFloat(image.width) / bounds.width
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .contrast]) { issue in
            guard issue.auditType == .contrast, let text = issue.element, text.elementType == .staticText else {
                return false
            }
            // Never count the search field's ink as contrast for a row behind it.
            var frame = text.frame.intersection(bounds)
            if frame.intersects(searchFrame) {
                let above = frame.intersection(CGRect(x: bounds.minX, y: bounds.minY,
                    width: bounds.width, height: max(0, searchFrame.minY - bounds.minY - 1)))
                let below = frame.intersection(CGRect(x: bounds.minX, y: searchFrame.maxY + 1,
                    width: bounds.width, height: max(0, bounds.maxY - searchFrame.maxY - 1)))
                frame = above.height > below.height ? above : below
            }
            guard !frame.isEmpty, !frame.intersects(searchFrame) else { return false }
            let rect = frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
                .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
            guard let crop = image.cropping(to: rect), let ratio = Self.contrast(crop) else {
                print("Contrast sample unavailable, frame=\(frame) window=\(bounds)")
                return false
            }
            print("Contrast sample frame=\(frame) window=\(bounds) ratio=\(ratio)")
            return ratio >= 4.5
        }
    }

    /// WCAG relative luminance in linear sRGB. Require at least one percent
    /// of the pixels at each end so a single outlier cannot satisfy the test.
    private static func contrast(_ image: CGImage) -> Double? {
        let width = image.width
        let height = image.height
        guard width >= 8, height >= 8, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { raw -> Double? in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            func linear(_ byte: UInt8) -> Double {
                let v = Double(byte) / 255
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            var values: [Double] = []
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in stride(from: 0, to: bytes.count, by: 4) {
                let red = 0.2126 * linear(bytes[i])
                let green = 0.7152 * linear(bytes[i + 1])
                let blue = 0.0722 * linear(bytes[i + 2])
                values.append(red + green + blue)
            }
            values.sort()
            let trim = values.count / 100
            return (values[values.count - 1 - trim] + 0.05) / (values[trim] + 0.05)
        }
    }
}
