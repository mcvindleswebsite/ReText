import CoreText
import Foundation

public enum Edit: Codable, Hashable, Sendable {
    /// Blocks are addressed by their top row in the image the edit is applied to.
    case delete(top: Int)
    case retype(top: Int, text: String)
    case newMessages(aboveTop: Int)
    case reaction(top: Int, emoji: String?)
    case statusBar(StatusBar)
    /// New profile photo (PNG/JPEG data) for the nav avatar, the big profile avatar and their chat avatars.
    case profilePhoto(Data)
    /// New username for the nav title and the big profile name.
    case username(String)
}

public enum EngineError: Error, LocalizedError {
    case noBlock, notABubble, notReceived, badImage
    public var errorDescription: String? {
        switch self {
        case .badImage: return "Couldn't read that photo."

        case .noBlock: return "That block is gone. Pick it again."
        case .notABubble: return "Pick a message bubble."
        case .notReceived: return "Reactions go on the other person's messages."
        }
    }
}

/// Sent-bubble fill as a function of screen Y: a reference curve corrected by what the screenshot shows.
struct Gradient {
    let refPoints: [(Double, RGB)]
    var residuals: [(Double, RGB)] = []

    init(_ img: Bitmap, _ L: Layout) {
        let k = Double(L.height) / 2868
        refPoints = [(1044, 0x893BE1), (1559, 0x713CEE), (2150, 0x6244F0), (2300, 0x5D49F0)]
            .map { ($0.0 * k, RGB(hex: $0.1)) }
        for b in L.blocks where b.kind == .sent {
            var sum = RGB(0, 0, 0), n = 0.0
            let x = b.left + L.px(24)
            for y in stride(from: b.top + L.px(30), to: b.bubbleBottom - L.px(30), by: 2) {
                let c = img.rgb(x, y)
                if Layout.isFill(c, .sent) { sum = sum + c; n += 1 }
            }
            guard n > 0 else { continue }
            let mid = Double(b.top + b.bubbleBottom) / 2
            residuals.append((mid, sum * (1 / n) - Self.interp(refPoints, mid, extrapolate: true)))
        }
        residuals.sort { $0.0 < $1.0 }
    }

    static func interp(_ pts: [(Double, RGB)], _ y: Double, extrapolate: Bool) -> RGB {
        guard let first = pts.first, let last = pts.last else { return RGB(0, 0, 0) }
        if pts.count == 1 { return first.1 }
        // extrapolate the end segments a little (the curve is only known near its samples), else clamp
        let yc = extrapolate ? min(max(y, first.0 - 600), last.0 + 600) : min(max(y, first.0), last.0)
        let i = max(1, min(pts.count - 1, pts.firstIndex { $0.0 > yc } ?? pts.count - 1))
        let (y0, c0) = pts[i - 1], (y1, c1) = pts[i]
        return y1 == y0 ? c0 : c0.mix(c1, (yc - y0) / (y1 - y0))
    }

    func at(_ y: Double) -> RGB {
        Self.interp(refPoints, y, extrapolate: true) + (residuals.isEmpty ? RGB(0, 0, 0) : Self.interp(residuals, y, extrapolate: false))
    }
}

public struct Engine: Sendable {
    public internal(set) var image: Bitmap
    public let fillTop: Bitmap?

    public init(image: Bitmap, fillTop: Bitmap? = nil) {
        self.image = Self.removingScrollIndicator(image)
        self.fillTop = fillTop.map(Self.removingScrollIndicator)
    }

    /// The thin gray scroll indicator at ~98.6% width would split when content moves: paint it out first.
    static func removingScrollIndicator(_ src: Bitmap) -> Bitmap {
        var img = src
        let W = img.width, H = img.height
        let x0 = Int(Double(W) * 0.984), x1 = min(W, Int(Double(W) * 0.996) + 1)
        for x in x0..<x1 {
            var y = 0
            while y < H {
                func isLine(_ y: Int) -> Bool {
                    let c = img.rgb(x, y), b = img.rgb(2, y)
                    return c.maxDiff(b) > 6 && abs(c.r - c.g) < 16 && abs(c.g - c.b) < 16
                }
                guard isLine(y) else { y += 1; continue }
                var e = y
                while e < H && isLine(e) { e += 1 }
                if e - y >= H / 25 { for yy in y..<e { img.set(x, yy, img.rgb(2, yy)) } }
                y = e
            }
        }
        return img
    }

    /// Scrolls the chat content by `delta` rows under the fixed header and footer (test helper).
    public mutating func scroll(by delta: Int) {
        let L = layout
        // content never moves over the footer: scrolling down drops what would pass it
        if delta < 0 { shift(L.footerTop, by: delta, clear: rng(L.footerTop + delta, L.footerTop), L) }
        else { shift(L.footerTop - delta, by: delta, clear: nil, L) }
    }

    public var layout: Layout { Layout.detect(image) }

    /// Replays edits on the original screenshot.
    public static func render(_ original: Bitmap, fillTop: Bitmap? = nil, edits: [Edit]) throws -> Bitmap {
        var e = Engine(image: original, fillTop: fillTop)
        for edit in edits { try e.apply(edit) }
        return e.image
    }

    public mutating func apply(_ edit: Edit) throws {
        let L = layout
        switch edit {
        case .delete(let top): try delete(top, L)
        case .retype(let top, let text): try retype(top, text, L)
        case .newMessages(let top): try insertNewMessages(above: top, L)
        case .reaction(let top, let emoji): try setReaction(top, emoji, L)
        case .statusBar(let sb): sb.draw(into: &image, L)
        case .profilePhoto(let data): try setProfilePhoto(data, L)
        case .username(let name): rename(name, L)
        }
    }

    // MARK: - Layout shift

    /// Moves content rows [0, y) by `delta` (positive = down), sets `clear` rows to background,
    /// recolors moved sent bubbles for their new Y, and re-blends the header so no ghost stays behind.
    mutating func shift(_ y: Int, by delta: Int, clear: Range<Int>?, _ L: Layout) {
        guard delta != 0 || clear != nil else { return }
        let W = L.width, H = L.height
        let old = image
        let grad = Gradient(old, L)
        let nav = L.navBottom
        let zoneEnd = L.zoneEnd

        // What is (or was) under the header comes from the earlier screenshot, taken only from rows below
        // ITS header fade so no blur or fade is copied. Without one: un-fade the fade zone, background above.
        var ftOffset: Int?
        var ftLayout: Layout?
        if let ft = fillTop {
            let fl = Layout.detect(ft)
            ftLayout = fl
            ftOffset = Self.align(old, L, ft, fl)
        }
        func contentRow(_ v: Int, into dst: inout Bitmap, at dy: Int) {
            if v >= zoneEnd && v < H { dst.copyRows(from: old, v, count: 1, to: dy); return }
            if let ft = fillTop, let o = ftOffset, let fl = ftLayout, v + o >= fl.zoneEnd, v + o < fl.footerTop {
                dst.copyRows(from: ft, v + o, count: 1, to: dy); return
            }
            if v >= nav && v < zoneEnd {
                // Under the header fade the screen shows w*content over black: divide the fade back out.
                let w = max(0.3, L.headerWeight[v])
                for x in 0..<W { dst.set(x, dy, old.rgb(x, v) * (1 / w)) }
                return
            }
            dst.fillRow(dy, L.bg)
        }

        var C = old
        for dy in rng(0, min(y + delta, H)) { contentRow(dy - delta, into: &C, at: dy) }
        if let clear { for dy in rng(max(0, clear.lowerBound), min(H, clear.upperBound)) { C.fillRow(dy, L.bg) } }

        // Recolor moved sent bubbles: p = bg + u*(f-bg) + v*(white-f)  =>  p' = p + (u-v)*(f'-f).
        if delta != 0 {
            for b in L.blocks where b.kind == .sent && b.bottom <= y {
                for ny in rng(max(0, b.top + delta), min(H, b.bottom + delta)) {
                    let f0 = grad.at(Double(ny - delta)), f1 = grad.at(Double(ny))
                    let a = f0 - L.bg, c = RGB.white - f0
                    let aa = a.dot(a), ac = a.dot(c), cc = c.dot(c)
                    let det = aa * cc - ac * ac
                    guard abs(det) > 1e-6 else { continue }
                    for x in rng(max(0, b.left - 2), min(W, b.right + 2)) {
                        let p = C.rgb(x, ny) - L.bg
                        let pa = p.dot(a), pc = p.dot(c)
                        let u = (pa * cc - pc * ac) / det, v = (pc * aa - pa * ac) / det
                        C.set(x, ny, C.rgb(x, ny) + (f1 - f0) * (u - v))
                    }
                }
            }
        }

        // Header: out = old + w * blur(C - Cold), blur radius ~20px near the status bar easing to 0 below the nav.
        var Cold = old
        for dy in rng(0, min(zoneEnd, H)) { contentRow(dy, into: &Cold, at: dy) }
        let rMax = L.px(20)
        let statusBottom = Double(L.px(150))
        func radius(_ row: Int) -> Int {
            let t = (Double(nav) - Double(row)) / (Double(nav) - statusBottom)   // blur is gone by the nav bottom
            return Int((Double(rMax) * min(1, max(0, t))).rounded())
        }
        let dRows = min(H, zoneEnd + rMax + 1)
        var D = [Float](repeating: 0, count: dRows * W * 3)
        for row in 0..<dRows {
            for x in 0..<W {
                let d = C.rgb(x, row) - Cold.rgb(x, row)
                let i = (row * W + x) * 3
                D[i] = Float(d.r); D[i + 1] = Float(d.g); D[i + 2] = Float(d.b)
            }
        }
        var out = C
        var V = [Float](repeating: 0, count: W * 3)
        var prefix = [Float](repeating: 0, count: (W + 1) * 3)
        for row in rng(0, min(zoneEnd, H)) {
            let r = radius(row)
            let w = L.headerWeight[row]
            // vertical box
            let r0 = max(0, row - r), r1 = min(dRows - 1, row + r)
            for k in 0..<(W * 3) {
                var s: Float = 0
                for rr in r0...r1 { s += D[rr * W * 3 + k] }
                V[k] = s / Float(r1 - r0 + 1)
            }
            // horizontal box via prefix sums
            for x in 0..<W { for ch in 0..<3 { prefix[(x + 1) * 3 + ch] = prefix[x * 3 + ch] + V[x * 3 + ch] } }
            for x in 0..<W {
                let x0 = max(0, x - r), x1 = min(W - 1, x + r)
                let n = Float(x1 - x0 + 1)
                var acc = [0.0, 0.0, 0.0]
                for ch in 0..<3 { acc[ch] = Double((prefix[(x1 + 1) * 3 + ch] - prefix[x0 * 3 + ch]) / n) }
                out.set(x, row, old.rgb(x, row) + RGB(acc[0], acc[1], acc[2]) * w)
            }
        }
        image = out
    }

    /// Offset o such that row y of `cur` shows the same content as row y+o of `ft`.
    /// Matched on per-row signatures (8 column bands), then verified pixel by pixel.
    static func align(_ cur: Bitmap, _ cl: Layout, _ ft: Bitmap, _ fl: Layout) -> Int? {
        let bands = 8
        func sigs(_ img: Bitmap) -> [[Double]] {
            let xr = img.width * 98 / 100, bw = xr / bands
            return (0..<img.height).map { y in
                (0..<bands).map { k in
                    var s = 0.0
                    for x in stride(from: k * bw, to: (k + 1) * bw, by: 2) { let c = img.rgb(x, y); s += c.r + c.g + c.b }
                    return s / Double(bw / 2 * 3)
                }
            }
        }
        let a = sigs(cur), b = sigs(ft)
        let bgA = (cl.bg.r + cl.bg.g + cl.bg.b) / 3, bgB = (fl.bg.r + fl.bg.g + fl.bg.b) / 3
        func busy(_ s: [Double], _ bg: Double) -> Bool { s.contains { abs($0 - bg) > 1 } }
        var best: (o: Int, e: Double, rows: [Int])?
        for o in 1..<ft.height {
            var err = 0.0, rows: [Int] = [], n = 0
            for y in cl.zoneEnd..<cl.footerTop {
                let fy = y + o
                guard fy >= fl.zoneEnd && fy < fl.footerTop else { continue }
                n += 1
                guard busy(a[y], bgA) || busy(b[fy], bgB) else { continue }
                rows.append(y)
                err += zip(a[y], b[fy]).map { abs($0 - $1) }.reduce(0, +) / Double(bands)
            }
            guard n >= 150, rows.count >= 60 else { continue }
            let e = err / Double(rows.count)
            if best == nil || e < best!.e { best = (o, e, rows) }
        }
        guard let best, best.e < 3 else { return nil }
        // Verify: the overlapping rows must match pixel for pixel (e.g. "View profile" lands exactly on itself).
        let sample = stride(from: 0, to: best.rows.count, by: max(1, best.rows.count / 40)).map { best.rows[$0] }
        let diffs = sample.map { y -> Double in
            var d = 0.0
            for x in stride(from: 0, to: cur.width * 98 / 100, by: 3) { d += cur.rgb(x, y).maxDiff(ft.rgb(x, y + best.o)) }
            return d / Double(cur.width * 98 / 300)
        }.sorted()
        return diffs[diffs.count / 2] < 4 ? best.o : nil
    }

    // MARK: - Corners

    func corners(_ b: Block, _ L: Layout) -> Corners {
        let R = Double(L.px(60)), r = Double(L.px(12))
        guard let i = L.index(of: b.top) else { return Corners(tl: R, tr: R, br: R, bl: R) }
        let above = i > 0 && L.grouped(L.blocks[i - 1], b)
        let below = i + 1 < L.blocks.count && L.grouped(b, L.blocks[i + 1])
        var c = Corners(tl: R, tr: R, br: R, bl: R)
        if b.kind == .sent { if above { c.tr = r }; if below { c.br = r } } else { if above { c.tl = r }; if below { c.bl = r } }
        return c
    }

    /// Repaints the aligned-side corner (right for sent, left for received) outside the big-radius circle.
    mutating func setCorner(_ b: Block, top: Bool, small: Bool, _ L: Layout, _ grad: Gradient) {
        let R = Double(L.px(60)), r = Double(L.px(12))
        let rad = small ? r : R
        let l = Double(b.left), t = Double(b.top), rr = Double(b.right), bb = Double(b.bubbleBottom)
        let right = b.kind == .sent
        let target = Corners(tl: !right && top ? rad : R, tr: right && top ? rad : R,
                             br: right && !top ? rad : R, bl: !right && !top ? rad : R)
        let big = Corners(tl: R, tr: R, br: R, bl: R)
        let xs = right ? (b.right - Int(R))..<b.right : b.left..<(b.left + Int(R))
        let ys = top ? b.top..<(b.top + Int(R)) : (b.bubbleBottom - Int(R))..<b.bubbleBottom
        for y in ys where y >= 0 && y < L.height {
            let fill = b.kind == .sent ? grad.at(Double(y)) : b.fill
            for x in xs where x >= 0 && x < L.width {
                guard coverage(x, y, l: l, t: t, r: rr, b: bb, big) < 1 else { continue }
                image.set(x, y, L.bg.mix(fill, coverage(x, y, l: l, t: t, r: rr, b: bb, target)))
            }
        }
    }

    // MARK: - Delete

    mutating func delete(_ top: Int, _ L: Layout) throws {
        guard let i = L.index(of: top) else { throw EngineError.noBlock }
        let b = L.blocks[i]
        let p = i > 0 ? L.blocks[i - 1] : nil
        let n = i + 1 < L.blocks.count ? L.blocks[i + 1] : nil
        guard let p else {
            shift(b.top, by: b.bottom - b.top, clear: nil, L)
            return
        }
        let gap: Int
        if let n, p.isBubble, p.kind == n.kind { gap = L.px(6) }
        else if let n, p.isTimestamp, n.isBubble { gap = L.px(55) }
        else { gap = b.top - p.bottom }
        let newPBottom = n.map { $0.top - gap } ?? b.bottom
        let delta = newPBottom - p.bottom
        shift(p.bottom, by: delta, clear: rng(newPBottom, n?.top ?? b.bottom), L)

        // Fix corners of the neighbors whose grouping changed.
        guard p.isBubble || n?.isBubble == true else { return }
        let NL = layout
        let grad = Gradient(image, NL)
        let wasPG = L.grouped(p, b), wasNG = n.map { L.grouped(b, $0) } ?? false
        let nowG = n.map { p.isBubble && p.kind == $0.kind } ?? false
        var p2 = p; p2.top += delta; p2.bottom += delta; p2.bubbleBottom += delta
        if p.isBubble && wasPG != nowG { setCorner(p2, top: false, small: nowG, NL, grad) }
        if let n, n.isBubble, wasNG != nowG { setCorner(n, top: true, small: nowG, NL, grad) }
    }

    // MARK: - Retype

    func xHeight(_ b: Block, _ L: Layout) -> Double? {
        let x0 = b.left + L.px(20), x1 = b.right - L.px(20)
        let rows = (b.top..<min(b.bubbleBottom, b.top + L.px(120))).map { y in
            (x0..<x1).reduce(0) { n, x in let c = image.rgb(x, y); return n + (min(c.r, c.g, c.b) > 200 ? 1 : 0) }
        }
        guard let mx = rows.max(), mx > 0, let mi = rows.firstIndex(of: mx) else { return nil }
        let th = Int(Double(mx) * 0.35)
        var a = mi, z = mi
        while a > 0 && rows[a - 1] >= th { a -= 1 }
        while z + 1 < rows.count && rows[z + 1] >= th { z += 1 }
        let h = Double(z - a + 1)
        return h >= 15 * L.s && h <= 40 * L.s ? h : nil
    }

    mutating func retype(_ top: Int, _ text: String, _ L: Layout) throws {
        guard let i = L.index(of: top) else { throw EngineError.noBlock }
        let b = L.blocks[i]
        guard b.isBubble else { throw EngineError.notABubble }
        let xh = xHeight(b, L) ?? 25 * L.s
        let unit = sfFont(100)
        let font = sfFont(CGFloat(xh / Double(CTFontGetXHeight(unit)) * 100))
        let size = Double(CTFontGetSize(font))
        let pad = Double(L.px(36))
        let lines = wrap(text, font, maxWidth: 0.66 * Double(L.width) - 2 * pad)
        let lineH = (1.27 * size).rounded()
        let newH = L.px(120) + Int(lineH) * (lines.count - 1)
        let textW = lines.map { lineWidth(ctLine($0, font, .white)) }.max() ?? 0
        let bw = Int((textW + 2 * pad).rounded(.up))
        let (nl, nr) = b.kind == .sent ? (b.right - bw, b.right) : (b.left, b.left + bw)

        let grad = Gradient(image, L)   // sampled before the old bubble is cleared
        let newTop = b.bubbleBottom - newH
        let delta = newTop - b.top
        shift(b.top, by: delta, clear: nil, L)
        for y in rng(max(0, newTop), b.bubbleBottom) {
            image.fillRow(y, x0: min(b.left, nl) - 2, x1: max(b.right, nr) + 2, L.bg)
        }
        let c = corners(b, L)
        for y in rng(max(0, newTop), b.bubbleBottom) {
            let fill = b.kind == .sent ? grad.at(Double(y)) : b.fill
            for x in rng(max(0, nl), min(L.width, nr)) {
                let cov = coverage(x, y, l: Double(nl), t: Double(newTop), r: Double(nr), b: Double(b.bubbleBottom), c)
                if cov > 0 { image.set(x, y, image.rgb(x, y).mix(fill, cov)) }
            }
        }
        for (k, line) in lines.enumerated() {
            image.draw(ctLine(line, font, .white), x: Double(nl) + pad, baseline: Double(newTop + L.px(74)) + lineH * Double(k))
        }
    }

    // MARK: - New messages divider

    static let dividerGray = RGB(162, 169, 180)

    mutating func insertNewMessages(above top: Int, _ L: Layout) throws {
        guard let i = L.index(of: top) else { throw EngineError.noBlock }
        let m = L.blocks[i]
        let p = i > 0 ? L.blocks[i - 1] : nil
        let divH = L.px(33), gapAbove = L.px(39), gapBelow = L.px(51)
        let divTop = m.top - gapBelow - divH
        let newPBottom = divTop - gapAbove
        let pBottom = p?.bottom ?? m.top
        let delta = newPBottom - pBottom
        // label gray comes from a timestamp, sampled before the shift moves it
        let gray = L.blocks.first { $0.isTimestamp }.map { lb -> RGB in
            var best = L.bg
            for y in lb.top..<lb.bottom { for x in lb.left..<lb.right { let c = image.rgb(x, y); if c.r + c.g + c.b > best.r + best.g + best.b { best = c } } }
            return best
        } ?? Self.dividerGray
        shift(pBottom, by: delta, clear: rng(pBottom + delta, m.top), L)

        let unit = sfFont(100)
        let font = sfFont(CGFloat(26 * L.s / Double(CTFontGetCapHeight(unit)) * 100))
        let line = ctLine("New messages", font, gray)
        let tw = lineWidth(line)
        let tx = (Double(L.width) - tw) / 2
        image.draw(line, x: tx, baseline: Double(divTop + L.px(26)))
        for y in rng(divTop + L.px(12), divTop + L.px(15)) {
            image.fillRow(y, x0: L.px(60), x1: Int(tx) - L.px(34), gray)
            image.fillRow(y, x0: Int(tx + tw) + L.px(33), x1: L.width - L.px(60), gray)
        }

        // A divider splits a group: both sides get big corners again.
        if let p, L.grouped(p, m) {
            let NL = layout, grad = Gradient(image, NL)
            var p2 = p; p2.top += delta; p2.bottom += delta; p2.bubbleBottom += delta
            setCorner(p2, top: false, small: false, NL, grad)
            setCorner(m, top: true, small: false, NL, grad)
        }
    }

    // MARK: - Reactions

    static let pillFill = RGB(38, 43, 49)

    mutating func setReaction(_ top: Int, _ emoji: String?, _ L: Layout) throws {
        guard let i = L.index(of: top) else { throw EngineError.noBlock }
        var b = L.blocks[i]
        guard b.kind == .received else { throw EngineError.notReceived }
        var L = L
        if b.hasReaction {
            // Repaint the bubble where the pill overlapped it, then close the room the pill took.
            let c = corners(b, L)
            var x0 = Int.max, x1 = Int.min
            for y in rng(b.bubbleBottom + 2, b.bottom) { for x in b.left..<b.right where image.rgb(x, y).maxDiff(L.bg) > 12 { x0 = min(x0, x); x1 = max(x1, x) } }
            if x0 <= x1 {
                for y in rng(max(0, b.bubbleBottom - L.px(30)), b.bottom) {
                    for x in rng(max(b.left, x0 - L.px(6)), min(L.width, x1 + L.px(6))) {
                        let cov = coverage(x, y, l: Double(b.left), t: Double(b.top), r: Double(b.right), b: Double(b.bubbleBottom), c)
                        image.set(x, y, L.bg.mix(b.fill, cov))
                    }
                }
            }
            let hang = b.bottom - b.bubbleBottom
            shift(b.bubbleBottom, by: hang, clear: nil, L)
            guard emoji != nil else { return }
            L = layout
            guard let nb = L.block(at: b.bottom - 1) else { throw EngineError.noBlock }
            b = nb
        }
        guard let emoji, !emoji.isEmpty else { return }
        let hang = L.px(44), ph = Double(L.px(60)), ring = Double(L.px(4))
        shift(b.bottom, by: -hang, clear: rng(b.bottom - hang, b.bottom), L)
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, CGFloat(38 * L.s), nil)
        let line = ctLine(emoji, font, .white)
        let ew = lineWidth(line)
        let pw = max(ph, ew + Double(L.px(32)))
        let pill = CGRect(x: Double(b.left + L.px(24)), y: Double(b.bottom) - ph, width: pw, height: ph)
        image.fill(CGPath(roundedRect: pill.insetBy(dx: -ring, dy: -ring), cornerWidth: ph / 2 + ring, cornerHeight: ph / 2 + ring, transform: nil), L.bg)
        image.fill(CGPath(roundedRect: pill, cornerWidth: ph / 2, cornerHeight: ph / 2, transform: nil), Self.pillFill)
        var asc: CGFloat = 0, desc: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &asc, &desc, nil)
        image.draw(line, x: pill.midX - ew / 2, baseline: pill.midY + Double(asc - desc) / 2)
    }
}
