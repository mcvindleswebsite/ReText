import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Profile photo and username, in every place they appear: the nav bar, the big profile header and chat avatars.
extension Engine {
    /// Nav-bar avatar circle (center x, center y, radius) at 1320px width.
    func navAvatar(_ L: Layout) -> (CGPoint, Double) {
        (CGPoint(x: 275.5 * L.s, y: 269.5 * L.s), 48 * L.s)
    }

    /// Chat avatars beside the other person's bubbles.
    func chatAvatars(_ L: Layout) -> [(CGPoint, Double)] {
        var out: [(CGPoint, Double)] = []
        for b in L.blocks where b.kind == .received {
            var x0 = Int.max, x1 = Int.min, y0 = Int.max, y1 = Int.min
            for y in b.top..<min(L.height, b.bubbleBottom + L.px(8)) {
                for x in L.px(30)..<max(L.px(30), b.left - L.px(8)) where image.rgb(x, y).maxDiff(L.bg) > 12 {
                    x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                }
            }
            guard x1 >= x0 else { continue }
            let w = x1 - x0 + 1, h = y1 - y0 + 1
            guard abs(w - h) <= L.px(4), Double(w) >= 60 * L.s else { continue }
            out.append((CGPoint(x: Double(x0 + x1 + 1) / 2, y: Double(y0 + y1 + 1) / 2), Double(w) / 2))
        }
        return out
    }

    mutating func setProfilePhoto(_ data: Data, _ L: Layout) throws {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let photo = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw EngineError.badImage }
        var circles = [navAvatar(L)] + chatAvatars(L)
        if let a = L.profileAvatar {
            circles.append((CGPoint(x: Double(a.x0 + a.x1) / 2, y: Double(a.y0 + a.y1) / 2), Double(a.w) / 2))
        }
        // shortcut: a profile photo reaching above the nav bottom (blocked chats) keeps its blurred top; below
        // the nav the header only fades (no blur), so the new photo is drawn there dimmed by the measured fade.
        for (c, r) in circles {
            let underHeader = c.y - r < Double(L.zoneEnd) && c.y > Double(L.zoneEnd)
            let clipTop = underHeader ? Double(L.navBottom) : 0
            let before = image
            // Clear the old photo, edge included, from the pixels just outside it on each row.
            for y in Int(c.y - r - 2)..<Int(c.y + r + 3) where y >= Int(clipTop) && y >= 0 && y < L.height {
                let dy = Double(y) + 0.5 - c.y
                guard abs(dy) <= r + 1.5 else { continue }
                let half = (max(0, (r + 1.5) * (r + 1.5) - dy * dy)).squareRoot()
                let xl = Int(c.x - half) - 1, xr = Int(c.x + half) + 1
                guard xl >= 1, xr < L.width - 1 else { continue }
                let lc = image.rgb(xl - 1, y), rc = image.rgb(xr + 1, y)
                for x in xl...xr { image.set(x, y, lc.mix(rc, Double(x - xl + 1) / Double(xr - xl + 2))) }
            }
            let rect = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
            let pw = Double(photo.width), ph = Double(photo.height)
            let k = max(rect.width / pw, rect.height / ph)
            let drawRect = CGRect(x: rect.midX - pw * k / 2, y: rect.midY - ph * k / 2, width: pw * k, height: ph * k)
            let clipTopY = clipTop
            image.withContext { ctx in
                ctx.saveGState()
                if clipTopY > 0 { ctx.clip(to: CGRect(x: 0, y: clipTopY, width: Double(L.width), height: Double(L.height) - clipTopY)) }
                ctx.addEllipse(in: rect); ctx.clip()
                ctx.interpolationQuality = .high
                ctx.translateBy(x: drawRect.minX, y: drawRect.maxY); ctx.scaleBy(x: 1, y: -1)
                ctx.draw(photo, in: CGRect(origin: .zero, size: drawRect.size))
                ctx.restoreGState()
            }
            if underHeader {
                for y in L.navBottom..<L.zoneEnd {
                    let w = L.headerWeight[y]
                    for x in max(0, Int(c.x - r) - 2)..<min(L.width, Int(c.x + r) + 3) {
                        // header shows w * content: keep the cleared base, fade in the photo by w
                        let base = before.rgb(x, y), drawn = image.rgb(x, y)
                        let cleared = Self.clearedBase(before, x, y, c, r)
                        image.set(x, y, (cleared ?? base) + (drawn - (cleared ?? base)) * w)
                    }
                }
            }
        }
    }

    /// The background a cleared avatar row interpolates to (pixels just outside the circle on that row).
    static func clearedBase(_ img: Bitmap, _ x: Int, _ y: Int, _ c: CGPoint, _ r: Double) -> RGB? {
        let dy = Double(y) + 0.5 - c.y
        guard abs(dy) <= r + 1.5 else { return nil }
        let half = (max(0, (r + 1.5) * (r + 1.5) - dy * dy)).squareRoot()
        let xl = Int(c.x - half) - 1, xr = Int(c.x + half) + 1
        guard xl >= 1, xr < img.width - 1, x >= xl, x <= xr else { return nil }
        return img.rgb(xl - 1, y).mix(img.rgb(xr + 1, y), Double(x - xl + 1) / Double(xr - xl + 2))
    }

    mutating func rename(_ name: String, _ L: Layout) {
        let white: (RGB) -> Bool = { min($0.r, $0.g, $0.b) > 150 }
        // Nav title: bright segments right of the nav avatar; a narrow last segment is the chevron.
        let band = Box(x0: L.px(334), y0: L.px(240), x1: Int(Double(L.width) * 0.74), y1: L.px(305))
        var segs = image.segments(band, gap: L.px(16))
        var chevron: Box?
        if segs.count >= 2, let last = segs.last, last.w < L.px(25) { chevron = last; segs.removeLast() }
        if let first = segs.first, let lastTitle = segs.last,
           let ink = measureInk(image, Box(x0: first.x0, y0: band.y0, x1: lastTitle.x1, y1: band.y1), white) {
            let gap = chevron.map { $0.x0 - ink.box.x1 } ?? 0
            let old = image
            let font = matchFont(name, ink)
            var text = name
            var line = ctLine(text, font, .white)
            let limit = Double(band.x1) - Double(chevron.map { $0.w + gap } ?? 0)
            while Double(ink.box.x0) + lineWidth(line) > limit && text.count > 1 {
                text = String(text.dropLast(2)) + "…"
                line = ctLine(text, font, .white)
            }
            image.eraseBox(Box(x0: ink.box.x0 - 3, y0: band.y0, x1: ink.box.x1 + 3, y1: band.y1))
            if let ch = chevron { image.eraseBox(Box(x0: ch.x0 - 3, y0: band.y0, x1: ch.x1 + 3, y1: band.y1)) }
            image.draw(line, x: Double(ink.box.x0), baseline: Double(ink.baseline))
            if let ch = chevron {
                let nx = ink.box.x0 + Int(lineWidth(line).rounded()) + gap
                image.copyGlyph(from: old, ch, dx: nx - ch.x0)
            }
        }
        // Big name under the profile photo.
        if let nb = L.profileName, nb.y0 >= L.zoneEnd, let ink = measureInk(image, nb, white) {
            let font = matchFont(name, ink)
            let line = ctLine(name, font, .white)
            for y in (nb.y0 - 3)..<(nb.y1 + 3) { image.fillRow(y, x0: L.px(16), x1: L.width - L.px(16), L.bg) }
            image.draw(line, x: (Double(L.width) - lineWidth(line)) / 2, baseline: Double(ink.baseline))
        }
    }
}
