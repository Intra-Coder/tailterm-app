import Foundation

public enum SelectionEnd: Sendable { case start, end }

/// Where a finger takes an end of the selection. The knobs are small; what answers the finger is not,
/// and it stays inside the terminal, or no touch would arrive.
public enum SelectionHandles {
    public static let side = 44.0

    public static func target(_ knob: CGPoint, in bounds: CGRect) -> CGRect {
        CGRect(x: max(bounds.minX, min(bounds.maxX - side, knob.x - side / 2)),
               y: max(bounds.minY, min(bounds.maxY - side, knob.y - side / 2)), width: side, height: side)
    }

    /// The nearer knob, where the two targets overlap.
    public static func hit(_ point: CGPoint, start: CGPoint?, end: CGPoint?, in bounds: CGRect) -> SelectionEnd? {
        func distance(_ knob: CGPoint?) -> Double {
            guard let knob, target(knob, in: bounds).contains(point) else { return .infinity }
            return hypot(knob.x - point.x, knob.y - point.y)
        }
        let (one, other) = (distance(start), distance(end))
        guard min(one, other).isFinite else { return nil }
        return one < other ? .start : .end
    }
}
