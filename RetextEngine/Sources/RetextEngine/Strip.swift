import Foundation

/// The sent-bubble gradient: one strip fixed to the screen. Sent bubbles are windows onto it,
/// so a bubble's color comes from where it sits, never from the bubble itself.
public struct Strip: Sendable {
    /// Display P3 values measured row by row from a full-height bubble on a 1320x2868 screenshot.
    static let table: [(Double, RGB)] = [
        (500, RGB(165, 61, 209)), (600, RGB(160, 60, 212)), (700, RGB(155, 60, 215)), (800, RGB(149, 59, 218)),
        (900, RGB(144, 59, 221)), (1000, RGB(139, 59, 224)), (1100, RGB(133, 58, 227)), (1200, RGB(128, 58, 230)),
        (1300, RGB(124, 59, 232)), (1400, RGB(119, 59, 234)), (1500, RGB(115, 60, 236)), (1600, RGB(110, 60, 239)),
        (1700, RGB(107, 61, 240)), (1800, RGB(105, 63, 240)), (1900, RGB(103, 65, 240)), (2000, RGB(101, 66, 240)),
        (2100, RGB(99, 68, 240)), (2200, RGB(96, 70, 240)), (2300, RGB(93, 73, 240)), (2400, RGB(90, 76, 240)),
        (2500, RGB(87, 80, 240)), (2600, RGB(84, 83, 239)),
    ]
    let k: Double

    public init(height: Int) { k = Double(height) / 2868 }

    public func color(_ y: Double) -> RGB {
        let t = Strip.table
        let yy = y / k
        if yy <= t[0].0 {
            // above the measured range the trend continues: R +5, B -3 per 100px going up
            let d = (t[0].0 - yy) / 100
            return RGB(t[0].1.r + 5 * d, t[0].1.g, t[0].1.b - 3 * d)
        }
        if yy >= t[t.count - 1].0 {
            let (y0, c0) = t[t.count - 2], (y1, c1) = t[t.count - 1]
            return c0.mix(c1, (yy - y0) / (y1 - y0))
        }
        let i = t.firstIndex { $0.0 > yy }!
        let (y0, c0) = t[i - 1], (y1, c1) = t[i]
        return c0.mix(c1, (yy - y0) / (y1 - y0))
    }
}
