import CoreGraphics
import CoreText
import Foundation

/// iOS status bar contents. Geometry is measured from a 1320px-wide (iPhone Pro Max) screenshot.
public struct StatusBar: Codable, Hashable, Sendable {
    public var time = "9:41"
    public var battery = 100            // 1...100
    public var lowPower = false
    public var charging = false
    public var signal = 4               // 0...4 bars
    public var wifi = true
    public var silent = false

    public init() {}

    func draw(into img: inout Bitmap, _ L: Layout) {
        let s = L.s
        func p(_ v: Double) -> Double { v * s }

        // Erase the originals: each row back to the header gradient seen at the left edge.
        for y in rng(L.px(55), L.px(135)) { img.fillRow(y, img.rgb(2, y)) }

        // Time, SF Pro semibold, cap height 40px, centered in the left ear.
        let unit = sfFont(100, weight: 0.3)
        let tf = sfFont(CGFloat(p(40) / Double(CTFontGetCapHeight(unit)) * 100), weight: 0.3)
        let tl = ctLine(time, tf, .white)
        let tw = lineWidth(tl)
        let tx = p(221.5) - tw / 2
        img.draw(tl, x: tx, baseline: p(118))
        if silent, let bell = symbolImage("bell.slash.fill", height: CGFloat(p(44)), color: .white) {
            img.draw(bell, in: fit(bell, CGRect(x: tx + tw + p(16), y: p(76), width: p(60), height: p(44)), alignLeft: true))
        }

        // Battery body [1105, 1190) x [74, 119), cap [1192, 1198) x [90, 103).
        let body = CGRect(x: p(1105), y: p(74), width: p(85), height: p(45))
        let level = Double(min(100, max(1, battery)))
        let fillColor: RGB = lowPower ? RGB(255, 214, 10) : charging ? RGB(52, 199, 89) : level < 20 ? RGB(255, 69, 58) : .white
        img.withContext { ctx in
            let path = CGPath(roundedRect: body, cornerWidth: p(14), cornerHeight: p(14), transform: nil)
            ctx.addPath(path); ctx.setFillColor(CGColor(gray: 1, alpha: 0.5)); ctx.fillPath()
            ctx.saveGState()
            ctx.addPath(path); ctx.clip()
            ctx.setFillColor(fillColor.cgColor)
            ctx.fill(CGRect(x: body.minX, y: body.minY, width: body.width * level / 100, height: body.height))
            ctx.restoreGState()
            let cap = CGRect(x: p(1192), y: p(90), width: p(6), height: p(13))
            ctx.addPath(CGPath(roundedRect: cap, cornerWidth: p(3), cornerHeight: p(3), transform: nil))
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.5)); ctx.fillPath()
        }
        let numColor: RGB = fillColor == RGB(255, 69, 58) ? .white : RGB(0, 0, 0)
        let bunit = sfFont(100, weight: 0.4)
        let nf = sfFont(CGFloat(p(24) / Double(CTFontGetCapHeight(bunit)) * 100), weight: 0.4)
        let nl = ctLine("\(Int(level))", nf, numColor)
        let nw = lineWidth(nl)
        let bolt = charging ? symbolImage("bolt.fill", height: CGFloat(p(22)), color: numColor) : nil
        let boltW = bolt.map { Double($0.width) / Double($0.height) * p(24) } ?? 0
        let total = nw + (bolt == nil ? 0 : boltW + p(2))
        let nx = Double(body.midX) - total / 2
        img.draw(nl, x: nx, baseline: Double(body.midY) + p(12))
        if let bolt { img.draw(bolt, in: CGRect(x: nx + nw + p(2), y: Double(body.midY) - p(12), width: boltW, height: p(24))) }

        // Wi-Fi [1024, 1082) x [74, 117), then signal bars to its left.
        var right = p(1081)
        if wifi, let w = symbolImage("wifi", height: CGFloat(p(43)), color: .white) {
            img.draw(w, in: fit(w, CGRect(x: p(1024), y: p(74), width: p(58), height: p(43)), alignLeft: false))
            right = p(1001)
        }
        let heights = [21.0, 27, 35, 43]
        for (k, h) in heights.enumerated() {
            let x = right - p(11) - p(18) * Double(3 - k) + p(1)
            let bar = CGRect(x: x, y: p(117) - p(h), width: p(11), height: p(h))
            img.fill(CGPath(roundedRect: bar, cornerWidth: p(3), cornerHeight: p(3), transform: nil), .white, alpha: k < signal ? 1 : 0.3)
        }
    }

    /// Aspect-fit an image into a box, vertically centered.
    private func fit(_ img: CGImage, _ box: CGRect, alignLeft: Bool) -> CGRect {
        let a = Double(img.width) / Double(img.height)
        var w = box.height * a, h = box.height
        if w > box.width { w = box.width; h = w / a }
        let x = alignLeft ? box.minX : box.maxX - w
        return CGRect(x: x, y: box.midY - h / 2, width: w, height: h)
    }
}
