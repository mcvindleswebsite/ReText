import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Turns a screenshot into a Chat: every message, label and the profile intro becomes a piece that
/// keeps its original pixels; timestamps are read so message times can drive them from then on.
public enum Importer {
    public static func chat(from shot: Bitmap, fillTop: Bitmap? = nil, taken: Date? = nil) -> Chat {
        let img = Template.removingScrollIndicator(shot)
        let L = Layout.detect(img)
        let strip = Strip(height: img.height)
        var chat = Chat()
        chat.now = taken ?? Date()

        // Blocks from the earlier screenshot that sit above (or under the header in) this one.
        var sources: [(key: String, img: Bitmap, L: Layout, blocks: [Block], dy: Int)] = []
        var firstOwn = L.blocks.startIndex
        if let ft0 = fillTop {
            let ft = Template.removingScrollIndicator(ft0)
            let fl = Layout.detect(ft)
            if let o = align(img, L, ft, fl) {
                // earlier-shot blocks that start above this shot's first fully visible block replace
                // whatever of them this shot shows (clipped, faded or split by the header)
                let firstVisible = L.blocks.first { $0.top >= L.zoneEnd }?.top ?? L.footerTop
                let fromFT = fl.blocks.filter { $0.top >= fl.headerEnd && $0.top - o < firstVisible }
                if let coverEnd = fromFT.map({ $0.bottom - o }).max() {
                    sources.append(("filltop", ft, fl, fromFT, -o))
                    firstOwn = L.blocks.firstIndex { $0.top >= max(L.zoneEnd, coverEnd) } ?? L.blocks.endIndex
                }
            }
        }
        sources.append(("original", img, L, Array(L.blocks[firstOwn...]), 0))

        var lastID: String?
        var lastBottom: Int?
        var pendingTS: (text: String, ref: SpriteRef, top: Int, bottom: Int, above: String?, gap: Int?)?
        var pendingEdited: (ref: SpriteRef, top: Int, bottom: Int, above: String?, gap: Int?)?
        var sectionTime: Date?
        var prevBlock: Block?, prevKey = ""

        for src in sources {
            let s = src.L.s
            func px(_ v: Double) -> Int { Int((v * s).rounded()) }
            for (bi, b) in src.blocks.enumerated() {
                let top = b.top + src.dy, bottom = b.bottom + src.dy          // in this screenshot's rows
                let gapAbove = lastBottom.map { top - $0 }
                // a block cut by the header still has unblurred (only faded) rows down from the nav bottom
                let spriteTop = max(src.L.navBottom, b.clippedFrom ?? b.top)
                let fullBox = Box(x0: 0, y0: spriteTop - 2, x1: Int(Double(src.img.width) * 0.98), y1: b.bottom + 2)
                let inFade = spriteTop < src.L.zoneEnd

                if b.kind == .label && (b.isTimestamp) {
                    let ref = SpriteRef(image: src.key, box: fullBox, margin: 2)
                    var text = ocr(src.img, Box(x0: b.left - 8, y0: b.top - 6, x1: b.right + 8, y1: b.bottom + 6)) ?? ""
                    if let t = parseTimestamp(text, now: chat.now) {
                        sectionTime = t
                        text = Renderer.timestampText(t, now: chat.now)   // canonical, so re-rendering reuses these pixels
                    }
                    if !text.isEmpty { chat.timestampSprites[text] = ref }
                    pendingTS = (text, ref, top, bottom, lastID, gapAbove)
                    lastBottom = bottom
                    continue
                }
                if b.kind == .label && !b.isNewMessages && Double(b.left) > 0.6 * Double(src.img.width) {
                    // "Edited" belongs to the sent bubble under it
                    pendingEdited = (SpriteRef(image: src.key, box: Box(x0: b.left - 4, y0: b.top - 2, x1: b.right + 4, y1: b.bottom + 2), margin: 2),
                                     top, bottom, lastID, gapAbove)
                    lastBottom = bottom
                    continue
                }

                var p: Piece
                switch b.kind {
                case .sent, .received:
                    let side: Side = b.kind == .sent ? .sent : .received
                    p = Piece(.text(side, ""))
                    var ref = SpriteRef(image: src.key, box: Box(x0: b.left - 2, y0: b.top - 2, x1: b.right + 2, y1: b.bubbleBottom + 2),
                                        stripped: side == .sent, margin: 2)
                    if b.hasReaction {
                        ref.clearPill = true
                        p.reaction = ""
                        let d = px(99), cx = b.left + px(15) + px(87) / 2
                        p.reactionSprite = SpriteRef(image: src.key, box: Box(x0: cx - d / 2, y0: b.bottom + px(6) - d, x1: cx - d / 2 + d, y1: b.bottom + px(6)), circle: true)
                    }
                    p.sprite = ref
                    if side == .received { p.fill = b.fill; chat.receivedFill = b.fill }
                    if chat.xHeight == nil { chat.xHeight = xHeight(src.img, b, s) }
                    if chat.avatar == nil && side == .received, let a = avatarBox(src.img, src.L, b) { chat.avatar = SpriteRef(image: src.key, box: a) }
                    // grouping baked into this sprite's corners
                    let next = bi + 1 < src.blocks.count ? src.blocks[bi + 1] : nil
                    var o = Orig(gap: 0)
                    o.groupedAbove = prevKey == src.key && prevBlock.map { src.L.grouped($0, b) && !$0.hasReaction } ?? false
                    o.groupedBelow = next.map { src.L.grouped(b, $0) && !b.hasReaction } ?? false
                    p.orig = o
                case .profile:
                    p = Piece(.profileIntro)
                    p.sprite = SpriteRef(image: src.key, box: fullBox, margin: 2, unfade: inFade)
                    if let a = src.L.profileAvatar { chat.introAvatar = Box(x0: a.x0, y0: a.y0 - fullBox.y0, x1: a.x1, y1: a.y1 - fullBox.y0) }
                    if let n = src.L.profileName { chat.introName = Box(x0: n.x0, y0: n.y0 - fullBox.y0, x1: n.x1, y1: n.y1 - fullBox.y0) }
                    p.orig = Orig(gap: 0)
                case .label where b.isNewMessages:
                    p = Piece(.newMessages)
                    p.sprite = SpriteRef(image: src.key, box: fullBox, margin: 2)
                    p.orig = Orig(gap: 0)
                default:
                    p = Piece(.other)
                    p.sprite = SpriteRef(image: src.key, box: fullBox, margin: 2, unfade: inFade)
                    p.orig = Orig(gap: 0)
                }

                // what sat right above this piece, and how far
                var pieceTop = top
                if p.content.isMessage, let e = pendingEdited, case .text(.sent, _) = p.content {
                    p.edited = true
                    p.editedSprite = e.ref
                    p.editedGap = top - e.bottom
                    pieceTop = e.top
                    p.orig?.above = e.above; p.orig?.gap = e.gap ?? 0
                } else {
                    p.orig?.above = lastID; p.orig?.gap = gapAbove ?? 0
                }
                pendingEdited = nil
                if p.content.isMessage {
                    if let ts = pendingTS {
                        p.orig?.tsAbove = ts.above; p.orig?.tsGap = ts.gap
                        p.orig?.above = "ts:\(p.id)"; p.orig?.gap = pieceTop - ts.bottom
                    }
                    pendingTS = nil
                    p.time = sectionTime
                    sectionTime = sectionTime?.addingTimeInterval(60)
                } else if pendingTS != nil {
                    pendingTS = nil   // a timestamp over a non-message is dropped (it would be recomputed anyway)
                }
                chat.pieces.append(p)
                lastID = p.id.uuidString
                lastBottom = bottom
                prevBlock = b; prevKey = src.key
            }
        }
        if let last = lastBottom { chat.bottomGap = L.footerTop - last }
        return chat
    }

    /// A conversation-free screen from any screenshot: header, profile intro and footer stay, messages go.
    public static func blankChat(from img: Bitmap, taken: Date? = nil) -> Chat {
        var c = chat(from: img, taken: taken)
        c.pieces.removeAll { $0.content.isMessage || $0.content == .newMessages }
        return c
    }

    /// The bundled default template (an anonymized DM screen).
    public static var defaultTemplate: Bitmap? { Bitmap.asset("default_template") }

    // MARK: - Helpers

    /// x-height of the text in a bubble (rows dense with white ink).
    static func xHeight(_ img: Bitmap, _ b: Block, _ s: Double) -> Double? {
        let x0 = b.left + Int(20 * s), x1 = b.right - Int(20 * s)
        let rows = (b.top..<min(b.bubbleBottom, b.top + Int(120 * s))).map { y in
            (x0..<x1).reduce(0) { n, x in let c = img.rgb(x, y); return n + (min(c.r, c.g, c.b) > 200 ? 1 : 0) }
        }
        guard let mx = rows.max(), mx > 0, let mi = rows.firstIndex(of: mx) else { return nil }
        let th = Int(Double(mx) * 0.35)
        var a = mi, z = mi
        while a > 0 && rows[a - 1] >= th { a -= 1 }
        while z + 1 < rows.count && rows[z + 1] >= th { z += 1 }
        let h = Double(z - a + 1)
        return h >= 15 * s && h <= 40 * s ? h : nil
    }

    /// The round avatar left of a received bubble.
    static func avatarBox(_ img: Bitmap, _ L: Layout, _ b: Block) -> Box? {
        var x0 = Int.max, x1 = Int.min, y0 = Int.max, y1 = Int.min
        for y in b.top..<min(L.height, b.bubbleBottom + L.px(8)) {
            for x in L.px(30)..<max(L.px(30), b.left - L.px(8)) where img.rgb(x, y).maxDiff(L.bg) > 12 {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        guard x1 >= x0, abs((x1 - x0) - (y1 - y0)) <= L.px(4), Double(x1 - x0) >= 60 * L.s else { return nil }
        return Box(x0: x0 - 2, y0: y0 - 2, x1: x1 + 3, y1: y1 + 3)
    }

    /// When the screenshot was taken (EXIF), for reading "FRI" / "YESTERDAY".
    public static func dateTaken(_ data: Data) -> Date? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f.date(from: s)
    }

    /// On-device text recognition of a small label.
    static func ocr(_ img: Bitmap, _ box: Box) -> String? {
        var crop = Bitmap(width: max(1, box.w), height: max(1, box.h))
        for y in 0..<crop.height { for x in 0..<crop.width {
            let sx = box.x0 + x, sy = box.y0 + y
            crop.set(x, y, img.inside(sx, sy) ? img.rgb(sx, sy) : RGB(0, 0, 0))
        } }
        guard let cg = crop.cgImage() else { return nil }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: cg).perform([req])
        let text = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    /// "FRI 3:19 PM", "YESTERDAY 6:17 AM", "6:17 AM" relative to `now`.
    public static func parseTimestamp(_ raw: String, now: Date) -> Date? {
        let s = raw.uppercased().replacingOccurrences(of: "\u{202F}", with: " ")
        guard let m = s.range(of: #"(\d{1,2}):(\d{2})\s*([AP])\.?M"#, options: .regularExpression) else { return nil }
        let t = String(s[m])
        let digits = t.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard digits.count >= 2 else { return nil }
        var hour = digits[0] % 12
        if t.contains("P") { hour += 12 }
        let cal = Calendar.current
        var day = cal.startOfDay(for: now)
        let prefix = s[..<m.lowerBound].trimmingCharacters(in: .whitespaces)
        let days = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
        if prefix.hasPrefix("YESTERDAY") {
            day = cal.date(byAdding: .day, value: -1, to: day)!
        } else if let wd = days.firstIndex(where: { prefix.hasPrefix($0) }) {
            // the most recent such weekday before today
            for back in 1...7 {
                let d = cal.date(byAdding: .day, value: -back, to: day)!
                if cal.component(.weekday, from: d) == wd + 1 { day = d; break }
            }
        }
        return cal.date(bySettingHour: hour, minute: digits[1], second: 0, of: day)
    }

    /// Offset o so row y of `cur` matches row y+o of `ft` (row signatures over 8 bands, then a pixel check).
    public static func align(_ cur: Bitmap, _ cl: Layout, _ ft: Bitmap, _ fl: Layout) -> Int? {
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
        let sample = stride(from: 0, to: best.rows.count, by: max(1, best.rows.count / 40)).map { best.rows[$0] }
        let diffs = sample.map { y -> Double in
            var d = 0.0
            for x in stride(from: 0, to: cur.width * 98 / 100, by: 3) { d += cur.rgb(x, y).maxDiff(ft.rgb(x, y + best.o)) }
            return d / Double(cur.width * 98 / 300)
        }.sorted()
        return diffs[diffs.count / 2] < 4 ? best.o : nil
    }
}
