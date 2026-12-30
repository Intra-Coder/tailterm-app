#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Where a drag that scrolls the front form starts and ends: in the viewport and away from the controls in it.
/// nil when the viewport is too small to drag in.
func sheetDrag(in viewport: CGRect, avoiding controls: [CGRect], down: Bool) -> (start: CGPoint, end: CGPoint)? {
    let area = viewport.insetBy(dx: 8, dy: 8)
    guard area.height >= 80, area.width > 0 else { return nil }
    let obstacles = controls.map { $0.insetBy(dx: -5, dy: -5) }
    // The long drags first. Then every height from which a drag still moves something.
    let usual = [0.83, 0.70, 0.57, 0.44].map { area.minY + area.height * (down ? $0 : 1 - $0) }
    let others = stride(from: 0, through: area.height - 40, by: 4).map { down ? area.maxY - $0 : area.minY + $0 }
    let columns = [0.2, 0.5, 0.8].map { area.minX + area.width * $0 }
    let points = (usual + others).flatMap { y in columns.map { CGPoint(x: $0, y: y) } }
    // Where the controls leave no room, the margin beside them still belongs to the form.
    let start = points.first { point in !obstacles.contains { $0.contains(point) } }
        ?? CGPoint(x: viewport.minX + 4, y: usual[0])
    return (start, CGPoint(x: start.x, y: down ? area.minY : area.maxY))
}
