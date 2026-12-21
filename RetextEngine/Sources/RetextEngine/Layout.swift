import Foundation

public enum BlockKind: String, Codable, Sendable { case sent, received, label, other }

/// A horizontal band of chat content between the header and footer.
public struct Block: Hashable, Identifiable, Sendable {
    public var id: Int { top }
    public var top: Int, bottom: Int          // visual rows [top, bottom), including a reaction pill
    public var left: Int, right: Int          // bubble x extent [left, right) (or content extent)
    public var kind: BlockKind
    public var bubbleBottom: Int              // == bottom unless a reaction pill hangs below
    public var fill: RGB                      // bubble fill at the bubble's mid row
    public var isTimestamp = false
    public var isNewMessages = false
    public var hasReaction: Bool { bubbleBottom < bottom }
    public var isBubble: Bool { kind == .sent || kind == .received }
}

public struct Layout: Sendable {
    public let width: Int, height: Int
    public let s: Double                      // scale relative to a 1320px-wide screenshot
    public let bg: RGB
    public let headerEnd: Int
    public let footerTop: Int
    public let blocks: [Block]
    /// Visibility of content behind the header per row (0 = hidden, 1 = fully visible).
    public let headerWeight: [Double]

    public func px(_ v: Double) -> Int { Int((v * s).rounded()) }
    public var navBottom: Int { px(340) }

    public func index(of top: Int) -> Int? { blocks.firstIndex { $0.top == top } }
    public func block(at y: Int) -> Block? { blocks.first { y >= $0.top && y < $0.bottom } }

    /// Same-side bubbles separated by a group-sized gap.
    public func grouped(_ a: Block, _ b: Block) -> Bool {
        a.isBubble && a.kind == b.kind && abs(b.top - a.bottom) <= px(14)
    }

    public static func detect(_ img: Bitmap) -> Layout {
        let W = img.width, H = img.height
        let s = Double(W) / 1320
        func px(_ v: Double) -> Int { Int((v * s).rounded()) }

        // Background: median of the left-edge column over the middle of the screen.
        var rs: [Double] = [], gs: [Double] = [], bs: [Double] = []
        for y in H / 3..<2 * H / 3 { let c = img.rgb(2, y); rs.append(c.r); gs.append(c.g); bs.append(c.b) }
        func median(_ a: [Double]) -> Double { a.sorted()[a.count / 2] }
        let bg = RGB(median(rs), median(gs), median(bs))

        // Header ends where the left column stops fading into the background.
        var headerEnd = px(420)
        var run = 0
        for y in 0..<H * 3 / 10 {
            run = img.rgb(2, y).maxDiff(bg) < 1 ? run + 1 : 0
            if run == 8 { headerEnd = y - 7; break }
        }
        let bgDot = max(bg.dot(bg), 1)
        let headerWeight = (0..<H).map { y -> Double in
            y >= headerEnd ? 1 : min(1, max(0, img.rgb(2, y).dot(bg) / bgDot))
        }

        // Row runs that differ from the background (ignore the scroll indicator on the right).
        let xr = W - Int((Double(W) * 0.017).rounded(.up))
        var rowHit = [Bool](repeating: false, count: H)
        var rowMin = [Int](repeating: W, count: H), rowMax = [Int](repeating: -1, count: H)
        for y in 0..<H {
            for x in 0..<xr where img.rgb(x, y).maxDiff(bg) > 12 {
                rowHit[y] = true
                if x < rowMin[y] { rowMin[y] = x }
                rowMax[y] = max(rowMax[y], x)
            }
        }
        var runs: [Block] = []
        var y = 0
        while y < H {
            guard rowHit[y] else { y += 1; continue }
            var e = y
            var l = W, r = -1
            while e < H && rowHit[e] { l = min(l, rowMin[e]); r = max(r, rowMax[e]); e += 1 }
            runs.append(classify(img, top: y, bottom: e, left: l, right: r + 1, bg: bg, s: s))
            y = e
        }

        // Footer: first full-width element with no bubble below it.
        var footerTop = H
        for (i, b) in runs.enumerated() where b.top > headerEnd
            && Double(b.right - b.left) >= 0.85 * Double(W)
            && !runs[(i + 1)...].contains(where: { $0.isBubble }) {
            footerTop = b.top; break
        }
        // Anything reaching under the header (nav buttons, profile photo) is not a message.
        let blocks = runs.filter { $0.bottom > headerEnd && $0.top < footerTop }.map { b -> Block in
            guard b.top < headerEnd else { return b }
            var o = b; o.kind = .other; o.bubbleBottom = o.bottom; return o
        }
        return Layout(width: W, height: H, s: s, bg: bg, headerEnd: headerEnd, footerTop: footerTop,
                      blocks: blocks, headerWeight: headerWeight)
    }

    static func isFill(_ c: RGB, _ kind: BlockKind) -> Bool {
        switch kind {
        case .sent: return c.b > c.r + 40 && c.b > c.g + 80
        case .received: return abs(c.r - c.g) < 10 && abs(c.g - c.b) < 12 && c.g > 25 && c.g < 70
        default: return false
        }
    }

    static func classify(_ img: Bitmap, top: Int, bottom: Int, left: Int, right: Int, bg: RGB, s: Double) -> Block {
        let W = img.width
        var b = Block(top: top, bottom: bottom, left: left, right: right, kind: .other, bubbleBottom: bottom, fill: bg)
        let h = bottom - top
        if Double(h) < 0.04 * Double(W) {
            b.kind = .label
            let center = Double(left + right) / 2
            let centered = abs(center - Double(W) / 2) < 0.03 * Double(W)
            b.isNewMessages = centered && Double(right - left) > 0.8 * Double(W)
            b.isTimestamp = centered && Double(right - left) < 0.6 * Double(W)
            return b
        }
        // Buttons (View profile, Unblock) are ~96px tall; bubbles are at least 120px.
        guard Double(h) > 0.085 * Double(W) else { return b }
        // Probe the first text line's middle row; a single-line bubble is 120px tall at 1320w.
        let my = top + min(Int(60 * s), h / 2)
        for kind in [BlockKind.sent, .received] {
            // first run of >=16 fill pixels from the left, and the last one from the right
            var l: Int?, r: Int?, streak = 0
            for x in left..<right {
                streak = isFill(img.rgb(x, my), kind) ? streak + 1 : 0
                if streak == 16 { l = x - 15; break }
            }
            streak = 0
            for x in stride(from: right - 1, through: left, by: -1) {
                streak = isFill(img.rgb(x, my), kind) ? streak + 1 : 0
                if streak == 16 { r = x + 16; break }
            }
            guard let l, let r, r - l > Int(100 * s) else { continue }
            if kind == .sent && Double(r) < 0.95 * Double(W) { continue }
            if kind == .received && Double(l) > 0.2 * Double(W) { continue }
            b.kind = kind; b.left = l; b.right = r
            b.fill = img.rgb(l + Int(24 * s), my)
            // The bubble's own bottom, probed at the start of the right corner arc (clear of a reaction pill).
            let probeX = r - Int(60 * s)
            var yb = my
            while yb < bottom && img.rgb(probeX, yb).maxDiff(bg) > 12 { yb += 1 }
            if kind == .received && bottom - yb > Int(20 * s) { b.bubbleBottom = yb }
            return b
        }
        return b
    }
}
