import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Profile photo and username edits, applied to the header chrome and the profile intro.
enum Profile {
    static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// Replaces a round photo: clears it (edge included) from the pixels beside it on each row, then draws.
    static func drawCircle(_ img: inout Bitmap, center c: CGPoint, radius r: Double, photo: CGImage) {
        for y in Int(c.y - r - 2)..<Int(c.y + r + 3) where y >= 0 && y < img.height {
            let dy = Double(y) + 0.5 - c.y
            guard abs(dy) <= r + 1.5 else { continue }
            let half = (max(0, (r + 1.5) * (r + 1.5) - dy * dy)).squareRoot()
            let xl = Int(c.x - half) - 1, xr = Int(c.x + half) + 1
            guard xl >= 1, xr < img.width - 1 else { continue }
            let lc = img.rgb(xl - 1, y), rc = img.rgb(xr + 1, y)
            for x in xl...xr { img.set(x, y, lc.mix(rc, Double(x - xl + 1) / Double(xr - xl + 2))) }
        }
        let rect = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
        let pw = Double(photo.width), ph = Double(photo.height)
        let k = max(rect.width / pw, rect.height / ph)
        let d = CGRect(x: rect.midX - pw * k / 2, y: rect.midY - ph * k / 2, width: pw * k, height: ph * k)
        img.withContext { ctx in
            ctx.saveGState()
            ctx.addEllipse(in: rect); ctx.clip()
            ctx.interpolationQuality = .high
            ctx.translateBy(x: d.minX, y: d.maxY); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(photo, in: CGRect(origin: .zero, size: d.size))
            ctx.restoreGState()
        }
    }

    /// Nav-bar avatar circle at 1320px width.
    static func navAvatar(_ L: Layout) -> (CGPoint, Double) { (CGPoint(x: 275.5 * L.s, y: 269.5 * L.s), 48 * L.s) }

    /// Renames the nav title. Only the first (white, bold) line is the name; a gray second line stays.
    static func renameNav(_ img: inout Bitmap, _ name: String, _ L: Layout) {
        let white: (RGB) -> Bool = { min($0.r, $0.g, $0.b) > 200 }
        let x0 = L.px(334), x1 = Int(Double(L.width) * 0.74)
        var rows: [Int] = []
        for y in L.px(200)..<L.px(345) where (x0..<x1).contains(where: { white(img.rgb($0, y)) }) { rows.append(y) }
        guard let first = rows.first else { return }
        var end = first
        while rows.contains(end + 1) { end += 1 }
        let band = Box(x0: x0, y0: first - 3, x1: x1, y1: end + 4)
        var segs = img.segments(band, gap: L.px(16))
        var chevron: Box?
        if segs.count >= 2, let last = segs.last, last.w < L.px(25) { chevron = last; segs.removeLast() }
        guard let f = segs.first, let l = segs.last,
              let ink = measureInk(img, Box(x0: f.x0, y0: band.y0, x1: l.x1, y1: band.y1), white) else { return }
        let gap = chevron.map { $0.x0 - ink.box.x1 } ?? 0
        let old = img
        let font = matchFont(name, ink)
        var text = name
        var line = ctLine(text, font, .white)
        let limit = Double(x1) - Double(chevron.map { $0.w + gap } ?? 0)
        while Double(ink.box.x0) + lineWidth(line) > limit && text.count > 1 {
            text = String(text.dropLast(2)) + "…"
            line = ctLine(text, font, .white)
        }
        img.eraseBox(Box(x0: ink.box.x0 - 3, y0: band.y0, x1: ink.box.x1 + 3, y1: band.y1))
        if let ch = chevron { img.eraseBox(Box(x0: ch.x0 - 3, y0: band.y0, x1: ch.x1 + 3, y1: band.y1)) }
        img.draw(line, x: Double(ink.box.x0), baseline: Double(ink.baseline))
        if let ch = chevron { img.copyGlyph(from: old, ch, dx: ink.box.x0 + Int(lineWidth(line).rounded()) + gap - ch.x0) }
    }

    /// Renames the big centered name under the profile photo.
    static func renameBig(_ img: inout Bitmap, _ nb: Box, _ name: String, bg: RGB, _ L: Layout) {
        guard let ink = measureInk(img, nb, { min($0.r, $0.g, $0.b) > 150 }) else { return }
        let line = ctLine(name, matchFont(name, ink), .white)
        for y in (nb.y0 - 3)..<(nb.y1 + 3) { img.fillRow(y, x0: L.px(16), x1: L.width - L.px(16), bg) }
        img.draw(line, x: (Double(L.width) - lineWidth(line)) / 2, baseline: Double(ink.baseline))
    }
}
