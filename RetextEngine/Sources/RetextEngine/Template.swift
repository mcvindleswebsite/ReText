import Foundation

/// The fixed layers of a DM screen, taken from one real screenshot:
/// the background, the header (its fade, its blur and the chrome drawn on top) and the footer.
/// Messages are never part of it; they are pieces rendered underneath the header every time.
public struct Template: Sendable {
    public let L: Layout
    public let plate: Bitmap            // chrome kept, everything else reset to background/header base
    let chrome: [Bool]                  // W x navBottom: original header pixels that stay as they are
    let base: [RGB]                     // header color per row with nothing behind it (left edge)

    public init(_ original: Bitmap) {
        let img = Template.removingScrollIndicator(original)
        let L = Layout.detect(img)
        self.L = L
        let W = img.width, nav = min(L.navBottom, img.height), Z = min(L.zoneEnd, img.height)
        base = (0..<img.height).map { img.rgb(2, $0) }
        chrome = Template.chromeMask(img, base, W: W, nav: nav)
        var plate = img
        for y in 0..<Z {
            for x in 0..<W where !(y < nav && chrome[y * W + x]) { plate.set(x, y, base[y]) }
        }
        for y in Z..<min(L.footerTop, img.height) { plate.fillRow(y, L.bg) }
        self.plate = plate
    }

    /// Header chrome = sharp things (status bar glyphs, buttons, avatar, title) plus whatever they enclose.
    /// Content behind the header is blurred, so it has no hard edges and stays out of the mask.
    static func chromeMask(_ img: Bitmap, _ base: [RGB], W: Int, nav: Int) -> [Bool] {
        guard nav > 4 else { return [] }
        var edge = [Bool](repeating: false, count: W * nav)
        for y in 1..<(nav - 1) {
            for x in 1..<(W - 1) {
                let p = img.rgb(x, y)
                guard p.maxDiff(base[y]) > 10 else { continue }
                if p.maxDiff(img.rgb(x + 1, y)) > 18 || p.maxDiff(img.rgb(x, y + 1)) > 18
                    || p.maxDiff(img.rgb(x - 1, y)) > 18 || p.maxDiff(img.rgb(x, y - 1)) > 18 { edge[y * W + x] = true }
            }
        }
        // grow edges by 2px so outlines close up
        var grown = edge
        for y in 0..<nav { for x in 0..<W where edge[y * W + x] {
            for yy in max(0, y - 2)...min(nav - 1, y + 2) { for xx in max(0, x - 2)...min(W - 1, x + 2) { grown[yy * W + xx] = true } }
        } }
        // flood the open background from the borders; anything not reached is enclosed by chrome
        var outside = [Bool](repeating: false, count: W * nav)
        var stack: [Int] = []
        for x in 0..<W { stack.append(x); stack.append((nav - 1) * W + x) }
        for y in 0..<nav { stack.append(y * W); stack.append(y * W + W - 1) }
        while let i = stack.popLast() {
            guard !outside[i], !grown[i] else { continue }
            outside[i] = true
            let x = i % W, y = i / W
            if x > 0 { stack.append(i - 1) }; if x < W - 1 { stack.append(i + 1) }
            if y > 0 { stack.append(i - W) }; if y < nav - 1 { stack.append(i + W) }
        }
        var mask = (0..<(W * nav)).map { grown[$0] || !outside[$0] }
        // content just above the nav bottom is barely blurred and can look sharp: drop anything touching it
        var seen = [Bool](repeating: false, count: W * nav)
        for start in 0..<(W * nav) where mask[start] && !seen[start] {
            var comp: [Int] = [], q = [start], maxY = 0
            seen[start] = true
            while let i = q.popLast() {
                comp.append(i); maxY = max(maxY, i / W)
                let x = i % W
                for n in [i - 1, i + 1, i - W, i + W] where n >= 0 && n < W * nav && mask[n] && !seen[n] && abs(n % W - x) <= 1 {
                    seen[n] = true; q.append(n)
                }
            }
            if maxY >= nav - 2 { for i in comp { mask[i] = false } }
        }
        return mask
    }

    /// The thin gray scroll indicator at ~98.6% width is painted out before anything else.
    public static func removingScrollIndicator(_ src: Bitmap) -> Bitmap {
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

    /// Final screen: content below the header as-is; inside the header, base + fade * blur(content - bg),
    /// with the chrome kept from the screenshot; footer from the screenshot.
    func compose(content C: Bitmap) -> Bitmap {
        var out = plate
        let W = out.width, H = out.height
        let nav = min(L.navBottom, H), Z = min(L.zoneEnd, H), foot = min(L.footerTop, H)
        out.copyRows(from: C, Z, count: max(0, foot - Z), to: Z)
        let rMax = L.px(20), statusBottom = Double(L.px(150))
        func radius(_ y: Int) -> Int {
            Int((Double(rMax) * min(1, max(0, (Double(nav) - Double(y)) / (Double(nav) - statusBottom)))).rounded())
        }
        let dRows = min(H, Z + rMax + 1)
        var D = [Float](repeating: 0, count: dRows * W * 3)
        for y in 0..<dRows { for x in 0..<W {
            let d = C.rgb(x, y) - L.bg
            let i = (y * W + x) * 3
            D[i] = Float(d.r); D[i + 1] = Float(d.g); D[i + 2] = Float(d.b)
        } }
        var V = [Float](repeating: 0, count: W * 3)
        var prefix = [Float](repeating: 0, count: (W + 1) * 3)
        for y in 0..<Z {
            let r = radius(y), w = L.headerWeight[y]
            let r0 = max(0, y - r), r1 = min(dRows - 1, y + r)
            for k in 0..<(W * 3) {
                var s: Float = 0
                for rr in r0...r1 { s += D[rr * W * 3 + k] }
                V[k] = s / Float(r1 - r0 + 1)
            }
            for x in 0..<W { for ch in 0..<3 { prefix[(x + 1) * 3 + ch] = prefix[x * 3 + ch] + V[x * 3 + ch] } }
            for x in 0..<W {
                if y < nav && chrome[y * W + x] { continue }
                let x0 = max(0, x - r), x1 = min(W - 1, x + r)
                let n = Float(x1 - x0 + 1)
                let b = RGB(Double((prefix[(x1 + 1) * 3] - prefix[x0 * 3]) / n),
                            Double((prefix[(x1 + 1) * 3 + 1] - prefix[x0 * 3 + 1]) / n),
                            Double((prefix[(x1 + 1) * 3 + 2] - prefix[x0 * 3 + 2]) / n))
                out.set(x, y, base[y] + b * w)
            }
        }
        return out
    }
}
