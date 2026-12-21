import CoreGraphics
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Empty instead of trapping when a > b.
func rng(_ a: Int, _ b: Int) -> Range<Int> { a < b ? a..<b : a..<a }

/// SF Pro (the system font). weight: 0 regular, 0.3 semibold, 0.4 bold.
func sfFont(_ size: CGFloat, weight: CGFloat = 0) -> CTFont {
    let base = CTFontCreateUIFontForLanguage(.system, size, nil)!
    guard weight != 0 else { return base }
    let traits = [kCTFontWeightTrait: weight] as CFDictionary
    let desc = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(base),
                                                        [kCTFontTraitsAttribute: traits] as CFDictionary)
    return CTFontCreateWithFontDescriptor(desc, size, nil)
}

func ctLine(_ text: String, _ font: CTFont, _ color: RGB) -> CTLine {
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
    ]
    return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
}

func lineWidth(_ line: CTLine) -> Double { CTLineGetTypographicBounds(line, nil, nil, nil) }

/// Greedy word wrap; words longer than the width get their own line.
func wrap(_ text: String, _ font: CTFont, maxWidth: Double) -> [String] {
    var lines: [String] = []
    for para in text.components(separatedBy: "\n") {
        var cur = ""
        for word in para.split(separator: " ", omittingEmptySubsequences: false).map(String.init) {
            let next = cur.isEmpty ? word : cur + " " + word
            if !cur.isEmpty && lineWidth(ctLine(next, font, .white)) > maxWidth { lines.append(cur); cur = word } else { cur = next }
        }
        lines.append(cur)
    }
    return lines
}

extension Bitmap {
    mutating func draw(_ line: CTLine, x: Double, baseline: Double) {
        withContext { ctx in
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(line, ctx)
        }
    }

    /// Draws a CGImage into a top-down rect.
    mutating func draw(_ image: CGImage, in r: CGRect) {
        withContext { ctx in
            ctx.saveGState()
            ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(origin: .zero, size: r.size))
            ctx.restoreGState()
        }
    }

    mutating func fill(_ path: CGPath, _ color: RGB, alpha: Double = 1) {
        withContext { ctx in
            ctx.addPath(path)
            ctx.setFillColor(color.cgColor.copy(alpha: alpha)!)
            ctx.fillPath()
        }
    }
}

/// Crops an image to its non-transparent pixels (symbol images carry alignment padding).
func trimmed(_ img: CGImage) -> CGImage {
    var bmp = Bitmap(width: img.width, height: img.height, data: [UInt8](repeating: 0, count: img.width * img.height * 4))
    let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
    bmp.withContext { ctx in ctx.translateBy(x: 0, y: r.height); ctx.scaleBy(x: 1, y: -1); ctx.draw(img, in: r) }
    var x0 = img.width, x1 = -1, y0 = img.height, y1 = -1
    for y in 0..<img.height { for x in 0..<img.width where bmp.data[(y * img.width + x) * 4 + 3] > 8 {
        x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
    } }
    guard x1 >= x0, let c = img.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)) else { return img }
    return c
}

/// White (or tinted) SF Symbol rendered at a pixel height, trimmed to its visible bounds.
func symbolImage(_ name: String, height: CGFloat, color: RGB) -> CGImage? {
    rawSymbol(name, height: height, color: color).map(trimmed)
}

private func rawSymbol(_ name: String, height: CGFloat, color: RGB) -> CGImage? {
    #if canImport(UIKit)
    let cfg = UIImage.SymbolConfiguration(pointSize: height, weight: .semibold)
    let ui = UIColor(cgColor: color.cgColor)
    guard let img = UIImage(systemName: name, withConfiguration: cfg)?.withTintColor(ui, renderingMode: .alwaysOriginal) else { return nil }
    let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
    return UIGraphicsImageRenderer(size: img.size, format: fmt).image { _ in img.draw(at: .zero) }.cgImage
    #else
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: height, weight: .semibold)) else { return nil }
    let ns = NSColor(cgColor: color.cgColor) ?? .white
    let img = NSImage(size: base.size, flipped: false) { rect in
        base.draw(in: rect); ns.set(); rect.fill(using: .sourceAtop); return true
    }
    var r = CGRect(origin: .zero, size: base.size)
    return img.cgImage(forProposedRect: &r, context: nil, hints: nil)
    #endif
}

/// Corner radii for a bubble: tl, tr, br, bl.
public struct Corners: Equatable { var tl, tr, br, bl: Double }

/// Anti-aliased coverage of pixel (x, y) by a rounded rect [l, r) x [t, b).
func coverage(_ x: Int, _ y: Int, l: Double, t: Double, r: Double, b: Double, _ c: Corners) -> Double {
    let px = Double(x) + 0.5, py = Double(y) + 0.5
    var cov = min(1, max(0, min(px - l, r - px, py - t, b - py) + 0.5))
    func corner(_ cx: Double, _ cy: Double, _ rad: Double, _ inX: Bool, _ inY: Bool) {
        guard inX && inY else { return }
        let d = ((px - cx) * (px - cx) + (py - cy) * (py - cy)).squareRoot()
        cov = min(cov, max(0, min(1, rad - d + 0.5)))
    }
    corner(l + c.tl, t + c.tl, c.tl, px < l + c.tl, py < t + c.tl)
    corner(r - c.tr, t + c.tr, c.tr, px > r - c.tr, py < t + c.tr)
    corner(r - c.br, b - c.br, c.br, px > r - c.br, py > b - c.br)
    corner(l + c.bl, b - c.bl, c.bl, px < l + c.bl, py > b - c.bl)
    return cov
}

// MARK: - Matching existing text

/// Where text ink sits and how thick its strokes are.
struct Ink {
    var box: Box
    var capTop: Int, baseline: Int
    var stroke: Double
    var capHeight: Int { baseline - capTop }
}

/// Measures ink inside `r`: cap top, baseline (last row holding a quarter of the densest row's ink,
/// so descenders are ignored) and median horizontal stroke run in the middle of the x-height.
func measureInk(_ img: Bitmap, _ r: Box, _ isInk: (RGB) -> Bool) -> Ink? {
    var counts = [Int](repeating: 0, count: max(0, r.h))
    var x0 = Int.max, x1 = Int.min
    for y in r.y0..<r.y1 {
        for x in r.x0..<r.x1 where x >= 0 && x < img.width && y >= 0 && y < img.height && isInk(img.rgb(x, y)) {
            counts[y - r.y0] += 1; x0 = min(x0, x); x1 = max(x1, x)
        }
    }
    guard let mx = counts.max(), mx > 0, let top = counts.firstIndex(where: { $0 > 0 }) else { return nil }
    let base = (counts.lastIndex { $0 * 4 >= mx } ?? top) + 1
    var runs: [Int] = []
    let h = base - top
    for y in (r.y0 + top + h * 3 / 10)..<max(r.y0 + top + h * 3 / 10 + 1, r.y0 + top + h * 7 / 10) {
        var run = 0
        for x in r.x0...r.x1 {
            if x < r.x1 && x >= 0 && x < img.width && isInk(img.rgb(x, y)) { run += 1 } else if run > 0 { runs.append(run); run = 0 }
        }
    }
    runs.sort()
    let stroke = runs.isEmpty ? 1 : Double(runs[runs.count / 2])
    return Ink(box: Box(x0: x0, y0: r.y0 + top, x1: x1 + 1, y1: r.y0 + base), capTop: r.y0 + top, baseline: r.y0 + base, stroke: stroke)
}

/// SF Pro at the cap height of `target`, in the weight whose rendered strokes match it best.
func matchFont(_ text: String, _ target: Ink, weights: [CGFloat] = [0.23, 0.3, 0.4, 0.56, 0.62]) -> CTFont {
    func rendered(_ font: CTFont) -> Ink? {
        let size = CTFontGetSize(font)
        let line = ctLine(text.isEmpty ? "8" : text, font, .white)
        let tw = max(8, Int(lineWidth(line).rounded(.up)) + 8), th = Int(size * 2)
        var scratch = Bitmap(width: tw, height: th, data: [UInt8](repeating: 0, count: tw * th * 4))
        scratch.withContext { ctx in ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: tw, height: th)) }
        scratch.draw(line, x: 4, baseline: Double(size) * 1.4)
        return measureInk(scratch, Box(x0: 0, y0: 0, x1: tw, y1: th), { $0.g > 128 })
    }
    var best: (CGFloat, CGFloat, Double)?   // weight, size, stroke error
    for w in weights {
        let unit = sfFont(100, weight: w)
        let size = CGFloat(Double(target.capHeight) / Double(CTFontGetCapHeight(unit)) * 100)
        guard let ink = rendered(sfFont(size, weight: w)) else { continue }
        let d = abs(ink.stroke - target.stroke)
        if best == nil || d < best!.2 { best = (w, size, d) }
    }
    guard let (w, size, _) = best else { return sfFont(CGFloat(target.capHeight) / 0.7, weight: 0.4) }
    // Calibrate the size on rendered ink so the new glyphs stand exactly as tall as the old ones.
    if let ink = rendered(sfFont(size, weight: w)), ink.capHeight > 0 {
        return sfFont(size * CGFloat(target.capHeight) / CGFloat(ink.capHeight), weight: w)
    }
    return sfFont(size, weight: w)
}

extension Bitmap {
    /// Erases a box by refilling each row from the pixels just left and right of it (no solid bands).
    mutating func eraseBox(_ b: Box) {
        let x0 = max(1, b.x0), x1 = min(width - 1, b.x1)
        guard x1 > x0 else { return }
        for y in max(0, b.y0)..<min(height, b.y1) {
            let l = rgb(x0 - 1, y), r = rgb(x1, y)
            for x in x0..<x1 { set(x, y, l.mix(r, Double(x - x0 + 1) / Double(x1 - x0 + 1))) }
        }
    }

    /// Moves a white glyph from `src` by dx: blends white over what is here now by how much brighter
    /// each source pixel is than the background just left of the glyph, so no box edge comes along.
    mutating func copyGlyph(from src: Bitmap, _ b: Box, dx: Int) {
        for y in max(0, b.y0 - 2)..<min(height, b.y1 + 2) {
            let base = src.rgb(max(0, b.x0 - 4), y)
            for x in max(0, b.x0 - 2)..<min(src.width, b.x1 + 2) where x + dx >= 0 && x + dx < width {
                let t = min(1, max(0, (src.rgb(x, y).g - base.g) / max(1, 255 - base.g)))
                if t > 0 { set(x + dx, y, rgb(x + dx, y).mix(.white, t)) }
            }
        }
    }

    /// Bright segments (min channel > 150) along x inside a row band, split at gaps wider than `gap`.
    func segments(_ b: Box, gap: Int) -> [Box] {
        var out: [Box] = []
        var cur: Box?
        var lastInk = -1000
        for x in max(0, b.x0)..<min(width, b.x1) {
            var y0 = Int.max, y1 = Int.min
            for y in max(0, b.y0)..<min(height, b.y1) { let c = rgb(x, y); if min(c.r, c.g, c.b) > 150 { y0 = min(y0, y); y1 = max(y1, y) } }
            guard y0 <= y1 else { continue }
            if var c = cur, x - lastInk <= gap { c.x1 = x + 1; c.y0 = min(c.y0, y0); c.y1 = max(c.y1, y1 + 1); cur = c }
            else { if let c = cur { out.append(c) }; cur = Box(x0: x, y0: y0, x1: x + 1, y1: y1 + 1) }
            lastInk = x
        }
        if let c = cur { out.append(c) }
        return out
    }
}
