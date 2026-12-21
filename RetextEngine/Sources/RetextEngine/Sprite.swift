import Foundation

/// Pixels cut from a screenshot (or a bundled asset). A "stripped" sprite was a window onto the sent
/// gradient: each pixel is stored as bg + u*(strip-bg) + v*(white-strip) + residual, so it can be
/// redrawn anywhere and pick up the strip color of its new rows.
public struct Sprite: Sendable {
    public let w: Int, h: Int
    var px: [RGB]                 // plain pixels, or the residual for stripped sprites
    var u: [Float]?, v: [Float]?
    var alpha: [Float]?           // optional coverage mask (e.g. a round reaction pill)

    public init(_ img: Bitmap, _ b: Box) {
        w = b.w; h = b.h
        px = []
        px.reserveCapacity(w * h)
        for y in b.y0..<b.y1 { for x in b.x0..<b.x1 { px.append(img.inside(x, y) ? img.rgb(x, y) : RGB(0, 0, 0)) } }
    }

    /// Splits a gradient window into strip coefficients, using the strip color of each source row.
    public init(stripped img: Bitmap, _ b: Box, strip: Strip, bg: RGB, sourceY: Int? = nil) {
        self.init(img, b)
        separate(strip, bg: bg, sourceY: sourceY ?? b.y0)
    }

    /// Pixel access for patching before stripping.
    public mutating func set(_ x: Int, _ y: Int, _ c: RGB) { px[y * w + x] = c }

    public mutating func separate(_ strip: Strip, bg: RGB, sourceY: Int) {
        var us = [Float](repeating: 0, count: w * h), vs = us
        for row in 0..<h {
            let f = strip.color(Double(sourceY + row))
            let a = f - bg, c = RGB.white - f
            let aa = a.dot(a), ac = a.dot(c), cc = c.dot(c)
            let det = aa * cc - ac * ac
            for col in 0..<w {
                let i = row * w + col
                let p = px[i] - bg
                guard abs(det) > 1e-6 else { continue }
                let pa = p.dot(a), pc = p.dot(c)
                let uu = (pa * cc - pc * ac) / det, vv = (pc * aa - pa * ac) / det
                us[i] = Float(uu); vs[i] = Float(vv)
                px[i] = px[i] - (bg + a * uu + c * vv)
            }
        }
        u = us; v = vs
    }

    public func draw(into c: inout Bitmap, x: Int, y: Int, strip: Strip, bg: RGB) {
        for row in 0..<h {
            let ty = y + row
            guard ty >= 0, ty < c.height else { continue }
            let f = strip.color(Double(ty))
            for col in 0..<w {
                let tx = x + col
                guard tx >= 0, tx < c.width else { continue }
                let i = row * w + col
                var p = px[i]
                if let u, let v { p = bg + (f - bg) * Double(u[i]) + (RGB.white - f) * Double(v[i]) + p }
                if let alpha {
                    let a = Double(alpha[i])
                    guard a > 0 else { continue }
                    p = c.rgb(tx, ty).mix(p, a)
                }
                c.set(tx, ty, p)
            }
        }
    }

    /// Round mask (for pills cut out of a bubble's corner).
    public mutating func maskCircle() {
        let r = Double(min(w, h)) / 2, cx = Double(w) / 2, cy = Double(h) / 2
        alpha = (0..<(w * h)).map { i in
            let dx = Double(i % w) + 0.5 - cx, dy = Double(i / w) + 0.5 - cy
            return Float(min(1, max(0, r - (dx * dx + dy * dy).squareRoot() + 0.5)))
        }
    }

    public func pixel(_ x: Int, _ y: Int) -> RGB { px[y * w + x] }

    /// As a bitmap over `bg` (for measuring text in it).
    func bitmap(strip: Strip, bg: RGB, at y: Int = 0) -> Bitmap {
        var b = Bitmap(width: w, height: h)
        draw(into: &b, x: 0, y: 0, strip: strip, bg: bg)
        return b
    }
}

extension Bitmap {
    func inside(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height }

    /// Loads a bundled asset (PNG in Resources).
    static func asset(_ name: String) -> Bitmap? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Resources") else { return nil }
        return Bitmap(url: url)
    }
}
