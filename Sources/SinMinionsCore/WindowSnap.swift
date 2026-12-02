import Foundation

/// Магнит для окон: подтягивает рамку к краям и центрам соседних окон,
/// когда до выравнивания остаётся меньше порога. Наложение разрешено —
/// журнал можно прижать к терминалу или монитору вплотную.
public enum WindowSnap {
    public static let threshold: CGFloat = 12

    public static func snap(_ frame: CGRect, to targets: [CGRect], threshold: CGFloat = threshold) -> CGRect {
        guard !targets.isEmpty else { return frame }
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        var bestX = threshold + 1
        var bestY = threshold + 1
        for target in targets {
            for candidate in [
                target.minX - frame.minX,
                target.maxX - frame.maxX,
                target.minX - frame.maxX,
                target.maxX - frame.minX,
                target.midX - frame.midX,
            ] where abs(candidate) < bestX {
                bestX = abs(candidate)
                dx = candidate
            }
            for candidate in [
                target.minY - frame.minY,
                target.maxY - frame.maxY,
                target.minY - frame.maxY,
                target.maxY - frame.minY,
                target.midY - frame.midY,
            ] where abs(candidate) < bestY {
                bestY = abs(candidate)
                dy = candidate
            }
        }
        let snappedX = bestX <= threshold ? dx : 0
        let snappedY = bestY <= threshold ? dy : 0
        return frame.offsetBy(dx: snappedX, dy: snappedY)
    }
}
