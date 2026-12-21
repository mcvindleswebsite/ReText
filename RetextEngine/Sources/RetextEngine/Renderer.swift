import CoreGraphics
import CoreText
import Foundation

/// Something drawn on the screen, for selection in the editor.
public struct Placed: Sendable, Hashable, Identifiable {
    public let id: String
    public let piece: UUID?          // nil for computed timestamps
    public let box: Box
    public let title: String
}

public struct Rendered: Sendable {
    public let image: Bitmap
    public let placed: [Placed]
}

/// Renders a Chat from scratch: background, pieces stacked bottom-up with Instagram's spacing,
/// computed timestamps, the header (fade + blur over whatever is under it) and chrome edits on top.
public enum Renderer {
    public static func render(_ chat: Chat, template T: Template, images: [String: Bitmap]) -> Rendered {
        Painter(chat, T, images).run()
    }

    /// Timestamp text the way Instagram writes it, relative to when the screenshot is taken.
    public static func timestampText(_ d: Date, now: Date) -> String {
        let cal = Calendar.current
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "h:mm a"
        let time = f.string(from: d)
        if cal.isDate(d, inSameDayAs: now) { return time }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(d, inSameDayAs: y) { return "YESTERDAY \(time)" }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 99
        f.dateFormat = days < 7 ? "EEE" : "MMM d,"
        return "\(f.string(from: d).uppercased()) \(time)"
    }
}

struct SplitMix64 {
    var state: UInt64
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}

private struct El {
    var id: String
    var index: Int?                 // piece
    var ts: String?                 // computed timestamp text
    var forPiece: Int?              // the piece a timestamp sits above
    var h = 0
    var top = 0
    var bubble = Box(x0: 0, y0: 0, x1: 0, y1: 0)   // x absolute, y relative to the element top
}

private final class Painter {
    let chat: Chat, T: Template, L: Layout, images: [String: Bitmap]
    let strip: Strip, s: Double, W: Int, H: Int
    var C: Bitmap
    var cache: [SpriteRef: Sprite] = [:]
    var assets: [String: Bitmap] = [:]

    init(_ chat: Chat, _ T: Template, _ images: [String: Bitmap]) {
        self.chat = chat; self.T = T; self.L = T.L; self.images = images
        W = T.L.width; H = T.L.height; s = T.L.s
        strip = Strip(height: H)
        C = Bitmap(width: W, height: H, colorSpace: T.plate.colorSpace)
        for y in 0..<H { C.fillRow(y, T.L.bg) }
    }

    func px(_ v: Double) -> Int { Int((v * s).rounded()) }

    // MARK: sprites

    func asset(_ name: String) -> Bitmap? {
        if let a = assets[name] { return a }
        let a = Bitmap.asset(name)
        assets[name] = a
        return a
    }

    func assetRef(_ name: String, stripped: Bool = false, sourceY: Int? = nil, part: Box? = nil) -> SpriteRef? {
        guard let a = asset(name) else { return nil }
        return SpriteRef(image: "asset:" + name, box: part ?? Box(x0: 0, y0: 0, x1: a.width, y1: a.height),
                         stripped: stripped, sourceY: sourceY, margin: 4)
    }

    func sprite(_ r: SpriteRef, fill: RGB? = nil) -> Sprite? {
        if let c = cache[r] { return c }
        let src = r.image.hasPrefix("asset:") ? asset(String(r.image.dropFirst(6))) : images[r.image]
        guard let src else { return nil }
        var sp = Sprite(src, r.box)
        if r.clearPill {
            // the reaction pill overlapped this bubble's bottom-left: repaint bubble/background there
            let m = r.margin, R = Double(px(60))
            let rect = (l: Double(m), t: Double(m), r: Double(sp.w - m), b: Double(sp.h - m))
            for y in max(0, sp.h - m - px(44))..<sp.h {
                let f = r.stripped ? strip.color(Double((r.sourceY ?? r.box.y0) + y)) : (fill ?? chat.receivedFill)
                for x in 0..<min(sp.w, m + px(130)) {
                    let cov = coverage(x, y, l: rect.l, t: rect.t, r: rect.r, b: rect.b, Corners(tl: R, tr: R, br: R, bl: R))
                    sp.set(x, y, L.bg.mix(f, cov))
                }
            }
        }
        if r.unfade {
            // the header showed w * content here (no blur below the nav): recover the content
            let bd = max(L.bg.dot(L.bg), 1)
            for row in 0..<sp.h {
                let sy = r.box.y0 + row
                guard sy >= 0, sy < src.height else { continue }
                let w = min(1, src.rgb(2, sy).dot(L.bg) / bd)
                guard w < 0.995, w > 0.3 else { continue }
                for x in 0..<sp.w { sp.set(x, row, sp.pixel(x, row) * (1 / w)) }
            }
        }
        if r.stripped { sp.separate(strip, bg: L.bg, sourceY: r.sourceY ?? r.box.y0) }
        if r.circle { sp.maskCircle() }
        cache[r] = sp
        return sp
    }

    // MARK: fonts

    lazy var bubbleFont: CTFont = {
        let xh = chat.xHeight ?? 25 * s
        return sfFont(CGFloat(xh / Double(CTFontGetXHeight(sfFont(100))) * 100))
    }()

    func capFont(_ cap: Double, weight: CGFloat) -> CTFont {
        sfFont(CGFloat(cap / Double(CTFontGetCapHeight(sfFont(100, weight: weight))) * 100), weight: weight)
    }

    lazy var tsFont: CTFont = {
        if let ref = chat.timestampSprites.values.first, let sp = sprite(ref) {
            let b = sp.bitmap(strip: strip, bg: L.bg)
            if let ink = measureInk(b, Box(x0: 0, y0: 0, x1: b.width, y1: b.height), { $0.maxDiff(self.L.bg) > 60 }) {
                return matchFont("FRI 3:19 PM", ink)
            }
        }
        return capFont(27 * s, weight: 0.23)
    }()

    // MARK: geometry

    func groupable(_ c: Content) -> Bool {
        switch c { case .text, .photo, .voice, .viewOnce: return true; default: return false }
    }

    func grouped(_ a: El?, _ b: El?) -> Bool {
        guard let a, let b, let ia = a.index, let ib = b.index else { return false }
        let pa = chat.pieces[ia], pb = chat.pieces[ib]
        guard let sa = pa.content.side, sa == pb.content.side, groupable(pa.content), groupable(pb.content) else { return false }
        return pa.reaction == nil && !pb.edited
    }

    func textLayout(_ text: String) -> (lines: [String], w: Int, h: Int, lineH: Double) {
        let pad = Double(px(36))
        let lines = wrap(text, bubbleFont, maxWidth: 0.66 * Double(W) - 2 * pad)
        let lineH = (1.27 * Double(CTFontGetSize(bubbleFont))).rounded()
        let tw = lines.map { lineWidth(ctLine($0, bubbleFont, .white)) }.max() ?? 0
        return (lines, Int((tw + 2 * pad).rounded(.up)), px(120) + Int(lineH) * (lines.count - 1), lineH)
    }

    func photoSize(_ key: String) -> (Int, Int) {
        guard let img = images[key] else { return (px(968), px(726)) }
        let a = Double(img.width) / Double(max(1, img.height))
        if a >= 1 { let w = px(968); return (w, max(px(467), Int(Double(w) / a))) }
        let w = px(492); return (w, min(px(765), Int(Double(w) / a)))
    }

    /// Fanned stack: cards fit a 476px box, alternate sides and tilt, each overlapping the one above.
    func stackLayout(_ keys: [String], side: Side) -> (cards: [(CGRect, Double, String)], w: Int, h: Int, label: Int) {
        let box = Double(px(476))
        var cards: [(CGRect, Double, String)] = []
        var y = 0.0, w = 0.0
        let label = side == .sent ? px(56) : 0
        for (k, key) in keys.enumerated() {
            let img = images[key]
            let a = img.map { Double($0.width) / Double(max(1, $0.height)) } ?? 1
            let cw = a >= 1 ? box : box * a, ch = a >= 1 ? box / a : box
            let x = k % 2 == 0 ? 0.0 : Double(px(150))
            cards.append((CGRect(x: x, y: y + Double(label), width: cw, height: ch), k % 2 == 0 ? -3.5 : 3.0, key))
            w = max(w, x + cw)
            y += ch * 0.62
            if k == keys.count - 1 { y += ch * 0.38 }
        }
        return (cards, Int(w.rounded(.up)) + px(12), Int(y.rounded(.up)) + px(16) + label, label)
    }

    func voiceLayout(_ seconds: Int, _ transcript: String?) -> (w: Int, h: Int, lines: [String]) {
        let w = min(px(950), px(464) + max(0, seconds - 1) * px(117))
        let t = transcript == nil ? "View transcription" : (transcript!.isEmpty ? "Can't transcribe message" : transcript!)
        let lines = wrap(t, tsFont, maxWidth: Double(w - px(100)))
        return (w, px(294) + max(0, lines.count - 1) * px(48), lines)
    }

    /// Bubble size and x for a message piece (y is decided by the layout).
    func bubbleRect(_ p: Piece) -> Box {
        let side = p.content.side ?? .received
        func place(_ w: Int, _ h: Int) -> Box {
            let x0 = side == .sent ? W - px(24) - w : px(168)
            return Box(x0: x0, y0: 0, x1: x0 + w, y1: h)
        }
        switch p.content {
        case .text(_, let text):
            if text.isEmpty, let r = p.sprite { return Box(x0: r.box.x0 + r.margin, y0: 0, x1: r.box.x1 - r.margin, y1: r.box.h - 2 * r.margin) }
            let t = textLayout(text); return place(t.w, t.h)
        case .photo(_, let key): let (w, h) = photoSize(key); return place(w, h)
        case .stack(let sd, let keys): let l = stackLayout(keys, side: sd); return place(l.w, l.h)
        case .viewOnce(let sd, let opened):
            let name = sd == .sent ? "viewonce_sent" : (opened ? "viewonce_recv_opened" : "viewonce_recv_unopened")
            let a = asset(name)
            return place((a?.width ?? px(260)) - 8, (a?.height ?? px(120)) - 8)
        case .voice(_, let secs, _, _, let tr): let v = voiceLayout(secs, tr); return place(v.w, v.h)
        default:
            if let r = p.sprite { return Box(x0: r.box.x0 + r.margin, y0: 0, x1: r.box.x1 - r.margin, y1: r.box.h - 2 * r.margin) }
            return Box(x0: 0, y0: 0, x1: W, y1: px(33))   // drawn "New messages"
        }
    }

    var editedH: Int { px(29) }

    func gap(_ a: El, _ b: El) -> Int {
        if let ib = b.index, let o = chat.pieces[ib].orig, o.above == a.id { return o.gap }
        if b.ts != nil, let fp = b.forPiece, let o = chat.pieces[fp].orig, o.tsAbove == a.id, let g = o.tsGap { return g }
        if b.ts != nil {
            if let ia = a.index, [Content.profileIntro, .other].contains(chat.pieces[ia].content) { return px(104) }
            return px(68)
        }
        if a.ts != nil { return b.index.map { chat.pieces[$0].edited } == true ? px(64) : px(55) }
        let ca = a.index.map { chat.pieces[$0].content }, cb = b.index.map { chat.pieces[$0].content }
        if cb == .newMessages { return px(39) }
        if ca == .newMessages { return px(51) }
        if ca?.isMessage == true && cb?.isMessage == true {
            if grouped(a, b) { return px(6) }
            if let ia = a.index, chat.pieces[ia].reaction != nil { return px(42) }
            return px(36)
        }
        return px(48)
    }

    // MARK: run

    func run() -> Rendered {
        // elements, with timestamps wherever an hour or more passed since the previous message
        var els: [El] = []
        var prevTime: Date?, seenMessage = false
        for (i, p) in chat.pieces.enumerated() {
            if p.content.isMessage {
                if let t = p.time, (!seenMessage || (prevTime.map { t.timeIntervalSince($0) >= 3600 } ?? false)) {
                    var e = El(id: "ts:\(p.id)", ts: Renderer.timestampText(t, now: chat.now), forPiece: i)
                    if let r = chat.timestampSprites[e.ts!] { e.h = r.box.h - 2 * r.margin } else { e.h = px(27) }
                    els.append(e)
                }
                if let t = p.time { prevTime = t }
                seenMessage = true
            }
            var e = El(id: p.id.uuidString, index: i)
            e.bubble = bubbleRect(p)
            var h = e.bubble.y1
            if p.content.isMessage {
                if p.edited {
                    let lh = p.editedSprite.map { $0.box.h - 2 * $0.margin } ?? editedH
                    let g = p.editedGap ?? px(26)
                    e.bubble.y0 += lh + g; e.bubble.y1 += lh + g; h += lh + g
                }
                if p.reaction != nil { h += px(51) }
            }
            e.h = h
            els.append(e)
        }
        // stack from the bottom up
        var y = L.footerTop - chat.bottomGap
        for k in stride(from: els.count - 1, through: 0, by: -1) {
            els[k].top = y - els[k].h
            if k > 0 { y = els[k].top - gap(els[k - 1], els[k]) }
        }

        var placed: [Placed] = []
        var avatars: [Box] = []
        for (k, e) in els.enumerated() where e.top + e.h > 0 && e.top < L.footerTop {
            if let text = e.ts {
                drawTimestamp(text, top: e.top)
                placed.append(Placed(id: e.id, piece: nil, box: Box(x0: 0, y0: e.top, x1: W, y1: e.top + e.h), title: "Timestamp · \(text)"))
                continue
            }
            let p = chat.pieces[e.index!]
            let gA = grouped(k > 0 ? els[k - 1] : nil, e), gB = grouped(e, k + 1 < els.count ? els[k + 1] : nil)
            let rect = Box(x0: e.bubble.x0, y0: e.top + e.bubble.y0, x1: e.bubble.x1, y1: e.top + e.bubble.y1)
            if p.content.isMessage {
                if p.edited { drawEdited(p, rect: rect, top: e.top) }
                drawMessage(p, rect, gA, gB)
                if let r = p.reaction { drawReaction(p, r, rect) }
                if p.content.side == .received && !gB { avatars.append(rect) }
            } else if let r = p.sprite, let sp = sprite(r) {
                sp.draw(into: &C, x: r.box.x0, y: e.top - r.margin, strip: strip, bg: L.bg)
                if p.content == .profileIntro { editIntro(spriteTop: e.top - r.margin) }
            } else if p.content == .newMessages {
                drawDivider(top: e.top)
            }
            placed.append(Placed(id: e.id, piece: p.id, box: Box(x0: min(rect.x0, e.bubble.x0), y0: e.top, x1: rect.x1, y1: e.top + e.h), title: title(p)))
        }
        for r in avatars { drawAvatar(bubble: r) }

        var out = T.compose(content: C)
        if let sb = chat.statusBar { sb.draw(into: &out, L) }
        if let name = chat.username, !name.isEmpty { Profile.renameNav(&out, name, L) }
        if let key = chat.profilePhoto, let photo = images[key]?.cgImage() {
            let (c, r) = Profile.navAvatar(L)
            Profile.drawCircle(&out, center: c, radius: r, photo: photo)
        }
        return Rendered(image: out, placed: placed)
    }

    func title(_ p: Piece) -> String {
        let side = p.content.side == .sent ? "Sent" : "Received"
        switch p.content {
        case .text: return side + (p.reaction != nil ? " · reacted" : "")
        case .photo: return side + " photo"
        case .stack(_, let k): return side + " · \(k.count) photos"
        case .viewOnce(_, let o): return side + " view-once" + (o ? " · opened" : "")
        case .voice(_, let secs, _, _, _): return side + " voice · 0:\(String(format: "%02d", secs))"
        case .newMessages: return "New messages"
        case .profileIntro: return "Profile"
        case .other: return "Other"
        }
    }

    // MARK: drawing

    func fillFor(_ side: Side, _ p: Piece?) -> (Int) -> RGB {
        if side == .sent { return { self.strip.color(Double($0)) } }
        let f = p?.fill ?? chat.receivedFill
        return { _ in f }
    }

    /// Rounded bubble shape filled per row (sent = the strip, received = flat gray).
    func drawShape(_ r: Box, _ side: Side, _ gA: Bool, _ gB: Bool, R: Double, fill: (Int) -> RGB) {
        let sm = Double(px(12))
        let c = side == .sent ? Corners(tl: R, tr: gA ? sm : R, br: gB ? sm : R, bl: R)
                              : Corners(tl: gA ? sm : R, tr: R, br: R, bl: gB ? sm : R)
        for y in max(0, r.y0)..<min(H, r.y1) {
            let f = fill(y)
            for x in max(0, r.x0)..<min(W, r.x1) {
                let cov = coverage(x, y, l: Double(r.x0), t: Double(r.y0), r: Double(r.x1), b: Double(r.y1), c)
                if cov > 0 { C.set(x, y, C.rgb(x, y).mix(f, cov)) }
            }
        }
    }

    /// Repaints one aligned-side corner of a sprite bubble whose grouping changed (outside the big circle only).
    func fixCorner(_ r: Box, _ side: Side, top: Bool, small: Bool, fill: (Int) -> RGB) {
        let R = Double(px(60)), sm = Double(px(12))
        let rad = small ? sm : R
        let right = side == .sent
        let target = Corners(tl: !right && top ? rad : R, tr: right && top ? rad : R, br: right && !top ? rad : R, bl: !right && !top ? rad : R)
        let big = Corners(tl: R, tr: R, br: R, bl: R)
        let xs = right ? (r.x1 - Int(R))..<r.x1 : r.x0..<(r.x0 + Int(R))
        let ys = top ? r.y0..<(r.y0 + Int(R)) : (r.y1 - Int(R))..<r.y1
        for y in ys where y >= 0 && y < H {
            let f = fill(y)
            for x in xs where x >= 0 && x < W {
                let l = Double(r.x0), t = Double(r.y0), rr = Double(r.x1), b = Double(r.y1)
                guard coverage(x, y, l: l, t: t, r: rr, b: b, big) < 1 else { continue }
                C.set(x, y, L.bg.mix(f, coverage(x, y, l: l, t: t, r: rr, b: b, target)))
            }
        }
    }

    func drawMessage(_ p: Piece, _ r: Box, _ gA: Bool, _ gB: Bool) {
        let side = p.content.side ?? .received
        let fill = fillFor(side, p)
        switch p.content {
        case .text(_, let text):
            if text.isEmpty, let ref = p.sprite, let sp = sprite(ref, fill: p.fill) {
                sp.draw(into: &C, x: r.x0 - ref.margin, y: r.y0 - ref.margin, strip: strip, bg: L.bg)
                if let o = p.orig {
                    if o.groupedAbove != gA { fixCorner(r, side, top: true, small: gA, fill: fill) }
                    if o.groupedBelow != gB && p.reaction == nil { fixCorner(r, side, top: false, small: gB, fill: fill) }
                }
            } else {
                let t = textLayout(text)
                drawShape(r, side, gA, gB, R: Double(px(60)), fill: fill)
                for (k, line) in t.lines.enumerated() {
                    C.draw(ctLine(line, bubbleFont, .white), x: Double(r.x0 + px(36)), baseline: Double(r.y0 + px(74)) + t.lineH * Double(k))
                }
            }
        case .photo(_, let key):
            drawPhoto(key, CGRect(x: r.x0, y: r.y0, width: r.w, height: r.h), angle: 0, radius: Double(px(54)))
            drawButtons(beside: r, side: side, both: true)
        case .stack(_, let keys):
            let l = stackLayout(keys, side: side)
            if side == .sent {
                let label = ctLine("You sent \(keys.count) photos", tsFont, chat.labelGray)
                C.draw(label, x: Double(r.x1) - lineWidth(label), baseline: Double(r.y0 + px(36)))
            }
            for (rect, angle, key) in l.cards {
                let x = side == .sent ? Double(r.x1) - rect.maxX : Double(r.x0) + rect.minX
                drawPhoto(key, CGRect(x: x, y: Double(r.y0) + rect.minY, width: rect.width, height: rect.height), angle: side == .sent ? -angle : angle, radius: Double(px(36)))
            }
            drawButtons(beside: Box(x0: r.x0, y0: r.y0 + l.label, x1: r.x1, y1: r.y1), side: side, both: false)
        case .viewOnce(let sd, let opened):
            let name = sd == .sent ? "viewonce_sent" : (opened ? "viewonce_recv_opened" : "viewonce_recv_unopened")
            if let ref = assetRef(name, stripped: sd == .sent, sourceY: sd == .sent ? Int(2462 * Double(H) / 2868) : nil), let sp = sprite(ref) {
                sp.draw(into: &C, x: r.x0 - 4, y: r.y0 - 4, strip: strip, bg: L.bg)
            }
        case .voice(_, let secs, let seed, let played, let tr):
            drawVoice(r, side, secs, seed, played, tr, gA, gB, fill)
        default: break
        }
    }

    func drawPhoto(_ key: String, _ rect: CGRect, angle: Double, radius: Double) {
        guard let photo = images[key]?.cgImage() else {
            C.fill(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil), RGB(60, 64, 70))
            return
        }
        let pw = Double(photo.width), ph = Double(photo.height)
        let k = max(rect.width / pw, rect.height / ph)
        C.withContext { ctx in
            ctx.saveGState()
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.rotate(by: angle * .pi / 180)
            let local = CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
            ctx.addPath(CGPath(roundedRect: local, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.clip()
            ctx.interpolationQuality = .high
            ctx.translateBy(x: 0, y: ph * k / 2); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(photo, in: CGRect(x: -pw * k / 2, y: 0, width: pw * k, height: ph * k))
            ctx.restoreGState()
        }
    }

    /// Share (and remix) buttons beside media: left of sent, right of received, centered on it.
    func drawButtons(beside r: Box, side: Side, both: Bool) {
        guard let a = asset("photo_buttons") else { return }
        let part = both ? nil : Box(x0: 0, y0: 0, x1: a.width, y1: a.height / 2 + 2)
        guard let ref = assetRef("photo_buttons", part: part), let sp = sprite(ref) else { return }
        let x = side == .sent ? r.x0 - px(24) - (sp.w - 4) : r.x1 + px(24) - 4
        sp.draw(into: &C, x: x, y: (r.y0 + r.y1) / 2 - sp.h / 2, strip: strip, bg: L.bg)
    }

    func drawVoice(_ r: Box, _ side: Side, _ secs: Int, _ seed: UInt64, _ played: Bool, _ tr: String?,
                   _ gA: Bool, _ gB: Bool, _ fill: @escaping (Int) -> RGB) {
        drawShape(r, side, gA, gB, R: Double(px(54)), fill: fill)
        let cy = r.y0 + px(94)
        let playColor = side == .sent ? RGB.white : strip.color(Double(cy))
        if let play = symbolImage("play.fill", height: CGFloat(px(60)), color: playColor) {
            let h = Double(px(58)), w = Double(play.width) / Double(play.height) * h
            C.draw(play, in: CGRect(x: Double(r.x0 + px(45)), y: Double(cy) - h / 2, width: w, height: h))
        }
        let dur = ctLine(String(format: "%d:%02d", secs / 60, secs % 60), capFont(27 * s, weight: 0.23), .white)
        let dx = Double(r.x1 - px(51)) - lineWidth(dur)
        C.draw(dur, x: dx, baseline: Double(cy + px(14)))
        var rng = SplitMix64(state: seed)
        let start = r.x0 + px(144), end = Int(dx) - px(30), pitch = px(18)
        let n = max(1, (end - start) / pitch)
        let phase = rng.next() * 6
        for i in 0..<n {
            let env = 0.35 + 0.65 * (0.5 + 0.5 * sin(Double(i) * 0.45 + phase))
            let h = max(Double(px(20)), Double(px(113)) * env * (0.6 + 0.4 * rng.next()))
            let bar = CGRect(x: Double(start + i * pitch), y: Double(cy) - h / 2, width: Double(px(9)), height: h)
            C.fill(CGPath(roundedRect: bar, cornerWidth: Double(px(9)) / 2, cornerHeight: Double(px(9)) / 2, transform: nil),
                   .white, alpha: played ? 0.5 : 1)
        }
        if secs >= 6 {   // longer than the bars can show: "···"
            for d in 0..<3 {
                let dot = CGRect(x: Double(start + n * pitch + d * px(12)), y: Double(cy - px(3)), width: Double(px(6)), height: Double(px(6)))
                C.fill(CGPath(ellipseIn: dot, transform: nil), .white, alpha: 0.8)
            }
        }
        let lines = voiceLayout(secs, tr).lines
        let color: RGB = tr == nil ? (side == .sent ? RGB(236, 228, 252) : chat.labelGray) : .white
        for (k, line) in lines.enumerated() {
            C.draw(ctLine(line, tsFont, color), x: Double(r.x0 + px(50)), baseline: Double(r.y0 + px(230) + k * px(48)))
        }
    }

    func drawReaction(_ p: Piece, _ emoji: String, _ r: Box) {
        let d = px(87), ring = px(6)
        let x0 = r.x0 + px(15), y1 = r.y1 + px(51)
        if emoji.isEmpty, let ref = p.reactionSprite, let sp = sprite(ref) {
            sp.draw(into: &C, x: x0 + d / 2 - sp.w / 2, y: y1 + ring - sp.h, strip: strip, bg: L.bg)
            return
        }
        let pill = CGRect(x: x0, y: y1 - d, width: d, height: d)
        C.fill(CGPath(ellipseIn: pill.insetBy(dx: -Double(ring), dy: -Double(ring)), transform: nil), L.bg)
        C.fill(CGPath(ellipseIn: pill, transform: nil), chat.receivedFill)
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, CGFloat(40 * s), nil)
        let line = ctLine(emoji, font, .white)
        var asc: CGFloat = 0, desc: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &asc, &desc, nil)
        C.draw(line, x: pill.midX - lineWidth(line) / 2, baseline: pill.midY + Double(asc - desc) / 2)
    }

    func drawEdited(_ p: Piece, rect: Box, top: Int) {
        if let ref = p.editedSprite, let sp = sprite(ref) {
            sp.draw(into: &C, x: ref.box.x0, y: top - ref.margin, strip: strip, bg: L.bg)
            return
        }
        let line = ctLine("Edited", capFont(23 * s, weight: 0.3), RGB(78, 92, 240))
        C.draw(line, x: Double(rect.x1 - px(38)) - lineWidth(line), baseline: Double(top + px(24)))
    }

    func drawTimestamp(_ text: String, top: Int) {
        if let ref = chat.timestampSprites[text], let sp = sprite(ref) {
            sp.draw(into: &C, x: ref.box.x0, y: top - ref.margin, strip: strip, bg: L.bg)
            return
        }
        let line = ctLine(text, tsFont, chat.labelGray)
        C.draw(line, x: (Double(W) - lineWidth(line)) / 2, baseline: Double(top + px(27)))
    }

    func drawDivider(top: Int) {
        let line = ctLine("New messages", capFont(26 * s, weight: 0), chat.labelGray)
        let tw = lineWidth(line), tx = (Double(W) - tw) / 2
        C.draw(line, x: tx, baseline: Double(top + px(26)))
        for y in (top + px(12))..<(top + px(15)) {
            C.fillRow(y, x0: px(60), x1: Int(tx) - px(34), chat.labelGray)
            C.fillRow(y, x0: Int(tx + tw) + px(33), x1: W - px(60), chat.labelGray)
        }
    }

    func drawAvatar(bubble r: Box) {
        if let key = chat.profilePhoto, let photo = images[key]?.cgImage() {
            let rad = 42 * s
            Profile.drawCircle(&C, center: CGPoint(x: Double(px(48)) + rad, y: Double(r.y1) - rad), radius: rad, photo: photo)
        } else if let ref = chat.avatar, let sp = sprite(ref) {
            sp.draw(into: &C, x: ref.box.x0, y: r.y1 + 2 - sp.h, strip: strip, bg: L.bg)
        }
    }

    func editIntro(spriteTop: Int) {
        if let name = chat.username, !name.isEmpty, let nb = chat.introName {
            Profile.renameBig(&C, Box(x0: nb.x0, y0: nb.y0 + spriteTop, x1: nb.x1, y1: nb.y1 + spriteTop), name, bg: L.bg, L)
        }
        if let key = chat.profilePhoto, let photo = images[key]?.cgImage(), let a = chat.introAvatar {
            let c = CGPoint(x: Double(a.x0 + a.x1) / 2, y: Double(a.y0 + a.y1) / 2 + Double(spriteTop))
            Profile.drawCircle(&C, center: c, radius: Double(a.w) / 2, photo: photo)
        }
    }
}
