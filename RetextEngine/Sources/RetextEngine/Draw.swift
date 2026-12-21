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
