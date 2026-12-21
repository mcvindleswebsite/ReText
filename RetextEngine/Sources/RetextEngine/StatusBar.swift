import CoreGraphics
import CoreText
import Foundation

/// iOS status bar contents. Geometry is measured from a 1320px-wide (iPhone Pro Max) screenshot.
/// Drawing only touches what differs from the screenshot; everything else keeps its original pixels.
public struct StatusBar: Codable, Hashable, Sendable {
    public var time = ""                // empty keeps the original time
    public var battery = 100            // 1...100
    public var lowPower = false
    public var charging = false
    public var signal = 4               // 0...4 bars
    public var wifi = true
    public var silent = false

    public init() {}

    // Battery body [1105, 1190) x [74, 119), radius 14. The nub to its right is never touched.
    static func body(_ s: Double) -> CGRect { CGRect(x: 1105 * s, y: 74 * s, width: 85 * s, height: 45 * s) }

    /// Reads signal, Wi-Fi, silent and battery from a screenshot (the time needs typing).
    public static func detect(_ img: Bitmap) -> StatusBar {
        let s = Double(img.width) / 1320
        func p(_ v: Double) -> Int { Int((v * s).rounded()) }
        var sb = StatusBar()
        sb.signal = (0..<4).filter { k in min3(img.rgb(p(942 + 18 * Double(k)), p(112))) > 180 }.count
        sb.wifi = stride(from: p(1026), to: p(1080), by: 2).contains { x in
            stride(from: p(76), to: p(115), by: 2).contains { y in min3(img.rgb(x, y)) > 150 }
        }
        sb.silent = timeSegments(img).count >= 2
        let fill = img.rgb(p(1112), p(80))
        var x = p(1112)
        while x < p(1189) && img.rgb(x, p(80)).maxDiff(fill) < 40 { x += 1 }
        sb.battery = min(100, max(1, Int((Double(x - p(1105)) / Double(p(85)) * 100).rounded())))
        sb.lowPower = fill.r > 180 && fill.g > 150 && fill.b < 100
        sb.charging = !sb.lowPower && fill.g > fill.r + 50 && fill.g > fill.b + 50
        return sb
    }

    static func min3(_ c: RGB) -> Double { min(c.r, c.g, c.b) }

    /// Bright glyph groups in the left ear: the time, then the bell if there is one.
    static func timeSegments(_ img: Bitmap) -> [Box] {
        let s = Double(img.width) / 1320
        return img.segments(Box(x0: Int(100 * s), y0: Int(66 * s), x1: img.width / 2, y1: Int(126 * s)), gap: Int(12 * s))
    }

    func draw(into img: inout Bitmap, _ L: Layout) {
        let s = L.s
        func p(_ v: Double) -> Double { v * s }
        func pi(_ v: Double) -> Int { Int((v * s).rounded()) }
        let was = StatusBar.detect(img)
        let orig = img
        let white: (RGB) -> Bool = { min($0.r, $0.g, $0.b) > 150 }

        // Time and bell.
        let segs = StatusBar.timeSegments(orig)
        let bell = was.silent ? segs.last : nil
        let timeSegs = was.silent ? Array(segs.dropLast()) : segs
        if let t0 = timeSegs.first, let t1 = timeSegs.last {
            let timeBox = Box(x0: t0.x0, y0: min(t0.y0, t1.y0), x1: t1.x1, y1: max(t0.y1, t1.y1))
            var timeRight = timeBox.x1
            if !time.isEmpty, let ink = measureInk(orig, Box(x0: timeBox.x0, y0: timeBox.y0 - 2, x1: timeBox.x1, y1: timeBox.y1 + 2), white) {
                let line = ctLine(time, matchFont(time, ink), .white)
                let w = lineWidth(line)
                let x = Double(timeBox.x0 + timeBox.x1) / 2 - w / 2
                img.eraseBox(Box(x0: timeBox.x0 - 3, y0: timeBox.y0 - 3, x1: timeBox.x1 + 3, y1: timeBox.y1 + 3))
                img.draw(line, x: x, baseline: Double(ink.baseline))
                timeRight = Int((x + w).rounded())
            }
            let gap = bell.map { $0.x0 - timeBox.x1 } ?? pi(16)
            if silent != was.silent || (silent && timeRight != timeBox.x1) {
                if let b = bell { img.eraseBox(Box(x0: b.x0 - 3, y0: b.y0 - 3, x1: b.x1 + 3, y1: b.y1 + 3)) }
                if silent {
                    if let b = bell { img.copyGlyph(from: orig, b, dx: timeRight + gap - b.x0) }
                    else if let sym = symbolImage("bell.slash.fill", height: CGFloat(p(44)), color: .white) {
                        let h = p(43), w = Double(sym.width) / Double(sym.height) * h
                        img.draw(sym, in: CGRect(x: Double(timeRight + gap), y: p(76), width: w, height: h))
                    }
                }
            }
        }

        // Signal and Wi-Fi: redrawn only when they change. Signal sits further right without Wi-Fi.
        if signal != was.signal || wifi != was.wifi {
            if wifi != was.wifi {
                img.eraseBox(Box(x0: pi(930), y0: pi(70), x1: pi(1086), y1: pi(121)))
                if wifi, let w = symbolImage("wifi", height: CGFloat(p(43)), color: .white) {
                    let h = p(43), ww = min(p(58), Double(w.width) / Double(w.height) * h)
                    img.draw(w, in: CGRect(x: p(1082) - ww, y: p(74), width: ww, height: h))
                }
            } else {
                img.eraseBox(Box(x0: pi(930), y0: pi(70), x1: wifi ? pi(1012) : pi(1086), y1: pi(121)))
            }
            let right = wifi ? p(1002) : p(1082)
            for (k, h) in [21.0, 27, 35, 43].enumerated() {
                let bar = CGRect(x: right - p(11) - p(18) * Double(3 - k), y: p(117) - p(h), width: p(11), height: p(h))
                img.fill(CGPath(roundedRect: bar, cornerWidth: p(3), cornerHeight: p(3), transform: nil), .white, alpha: k < signal ? 1 : 0.3)
            }
        }

        // Battery: keep the outline and nub, repaint only the fill level and the digits inside.
        if battery != was.battery || lowPower != was.lowPower || charging != was.charging {
            let B = StatusBar.body(s)
            let R = p(14)
            let level = Double(min(100, max(1, battery)))
            let red = RGB(255, 69, 58)
            let fillColor: RGB = lowPower ? RGB(255, 214, 10) : charging ? RGB(52, 199, 89) : level < 20 ? red : .white
            let oldFill = orig.rgb(pi(1112), pi(80))
            let oldEnd = B.minX + B.width * Double(was.battery) / 100
            let empty = was.battery < 95 ? orig.rgb(Int(B.maxX - p(7)), pi(80)) : orig.rgb(Int(B.minX) - pi(6), pi(80)).mix(.white, 0.5)
            let newEnd = B.minX + B.width * level / 100
            let digitBox = Box(x0: Int(B.minX + p(6)), y0: Int(B.minY + p(4)), x1: Int(B.maxX - p(6)), y1: Int(B.maxY - p(4)))
            let digitInk = measureInk(orig, digitBox) { max($0.r, $0.g, $0.b) < 90 }
            var digitColor = RGB(0, 0, 0)
            if let ink = digitInk {
                for y in ink.box.y0..<ink.box.y1 { for x in ink.box.x0..<ink.box.x1 { let c = orig.rgb(x, y); if c.r + c.g + c.b < digitColor.r + digitColor.g + digitColor.b + 1 { digitColor = c } } }
            }
            if fillColor == red { digitColor = .white }

            for y in Int(B.minY) - 1..<Int(B.maxY) + 1 {
                let base = orig.rgb(Int(B.minX) - pi(6), y)
                for x in Int(B.minX) - 1..<Int(B.maxX) + 1 {
                    let px = Double(x) + 0.5, py = Double(y) + 0.5
                    let dx = max(B.minX + R - px, px - (B.maxX - R), 0), dy = max(B.minY + R - py, py - (B.maxY - R), 0)
                    let d = dx > 0 && dy > 0 ? R - (dx * dx + dy * dy).squareRoot() : min(px - B.minX, B.maxX - px, py - B.minY, B.maxY - py)
                    guard d > -1.5 else { continue }
                    let t = min(1, max(0, newEnd - Double(x)))
                    let cNew = empty.mix(fillColor, t)
                    if d >= 2.5 { img.set(x, y, cNew); continue }
                    // edge pixel: keep the original anti-aliased outline, swap only its color
                    let cOld = Double(x) < oldEnd ? oldFill : empty
                    let span = cOld - base
                    let a = min(1, max(0, (orig.rgb(x, y) - base).dot(span) / max(1, span.dot(span))))
                    img.set(x, y, base + (cNew - base) * a)
                }
            }
            let digits = "\(Int(level))"
            let ink = digitInk ?? Ink(box: digitBox, capTop: pi(84), baseline: pi(108), stroke: p(5))
            let font = matchFont(digits, ink)
            let line = ctLine(digits, font, digitColor)
            let nw = lineWidth(line)
            let bolt = charging ? symbolImage("bolt.fill", height: CGFloat(ink.capHeight), color: digitColor) : nil
            let boltW = bolt.map { Double($0.width) / Double($0.height) * Double(ink.capHeight) } ?? 0
            let total = nw + (bolt == nil ? 0 : boltW + p(2))
            let nx = Double(B.midX) - total / 2
            img.draw(line, x: nx, baseline: Double(ink.baseline))
            if let bolt { img.draw(bolt, in: CGRect(x: nx + nw + p(2), y: Double(ink.capTop), width: boltW, height: Double(ink.capHeight))) }
        }
    }
}
