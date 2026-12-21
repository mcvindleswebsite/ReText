import Foundation
import RetextEngine

// Runs the piece engine on samples/ and writes PNGs. Exits non-zero if a check fails.
setvbuf(stdout, nil, _IONBF, 0)
let args = CommandLine.arguments
let inDir = URL(fileURLWithPath: args.count > 1 ? args[1] : "samples")
let outDir = URL(fileURLWithPath: args.count > 2 ? args[2] : "out")
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
var failures = 0

func load(_ name: String) -> Bitmap? { Bitmap(url: inDir.appendingPathComponent(name)) }
func save(_ b: Bitmap, _ name: String) { try? b.pngData()!.write(to: outDir.appendingPathComponent(name + ".png")) }
func check(_ ok: Bool, _ msg: String) { print(ok ? "PASS" : "FAIL", msg); if !ok { failures += 1 } }
func meanDiff(_ a: Bitmap, _ b: Bitmap, x0: Int = 0, y0: Int, x1: Int = 1290, y1: Int) -> Double {
    var d = 0.0, n = 0.0
    for y in y0..<y1 { for x in stride(from: x0, to: x1, by: 2) { d += a.rgb(x, y).maxDiff(b.rgb(x, y)); n += 1 } }
    return n > 0 ? d / n : 0
}
func render(_ c: Chat, _ t: Template, _ imgs: [String: Bitmap], _ name: String) -> Rendered {
    let r = Renderer.render(c, template: t, images: imgs)
    save(r.image, name)
    return r
}
func dump(_ c: Chat, _ title: String) {
    print("== \(title): \(c.pieces.count) pieces, timestamps \(c.timestampSprites.keys.sorted())")
    for p in c.pieces { print("   \(p.content) time=\(p.time.map { "\($0)" } ?? "-") reaction=\(p.reaction ?? "-") edited=\(p.edited)") }
}

guard let s1 = load("Instagram DM edited.png"), let s2 = load("Instagram DM edited 2.png") else { fatalError("samples missing") }
let T1 = Template(s1)
let c1 = Importer.chat(from: s1)
dump(c1, "sample 1")
let imgs1: [String: Bitmap] = ["original": s1]

// 1. Round trip: rendering an untouched import gives the screenshot back.
let r0 = render(c1, T1, imgs1, "roundtrip_sample1")
let rtBody = meanDiff(r0.image, s1, y0: T1.L.zoneEnd, y1: T1.L.footerTop), rtHead = meanDiff(r0.image, s1, y0: 0, y1: T1.L.zoneEnd)
check(rtBody < 0.5, "round trip: chat area matches (\(rtBody))")
check(rtHead < 3, "round trip: header matches (\(rtHead))")
let tsCount = r0.placed.filter { $0.piece == nil }.count
check(tsCount == 4, "round trip: 4 timestamps computed from message times (\(tsCount))")

let sentIdx = c1.pieces.indices.filter { c1.pieces[$0].content.side == .sent }
let recvIdx = c1.pieces.indices.filter { c1.pieces[$0].content.side == .received }
check(sentIdx.count == 3 && recvIdx.count == 4, "import: 3 sent, 4 received")

if sentIdx.count == 3 && recvIdx.count == 4 {
    // 2. Delete "hi whats up?" (with its Edited label): its timestamp goes away with it.
    var c = c1
    c.pieces.remove(at: sentIdx[0])
    let rDel = render(c, T1, imgs1, "delete_hi_whats_up")
    check(rDel.placed.filter { $0.piece == nil }.count == 3, "delete: its timestamp disappears")

    // 3. Timestamps follow times: a reply within the hour has none; push it out and it comes back.
    c = c1
    if let t = c.pieces[sentIdx[0]].time { c.pieces[recvIdx[1]].time = t.addingTimeInterval(30 * 60) }
    let rWithin = render(c, T1, imgs1, "timestamp_within_hour")
    check(rWithin.placed.filter { $0.piece == nil }.count == 3, "timestamps: reply within the hour has none")
    if let t = c.pieces[sentIdx[0]].time {
        c.pieces[recvIdx[1]].time = t.addingTimeInterval(2 * 3600)
        let rOut = render(c, T1, imgs1, "timestamp_outside_hour")
        let want = Renderer.timestampText(t.addingTimeInterval(2 * 3600), now: c.now)
        check(rOut.placed.contains { $0.piece == nil && $0.title.contains(want) }, "timestamps: reply 2h later gets \"\(want)\"")
    }

    // 4. Retype "hi whats up?" -> "whats up", drop Edited.
    c = c1
    c.pieces[sentIdx[0]].content = .text(.sent, "whats up")
    c.pieces[sentIdx[0]].sprite = nil
    c.pieces[sentIdx[0]].edited = false
    c.pieces[sentIdx[0]].editedSprite = nil
    let rRe = render(c, T1, imgs1, "retype_whats_up")
    if let b = rRe.placed.first(where: { $0.piece == c.pieces[sentIdx[0]].id }) { check(abs(b.box.h - 120) <= 1, "retype: single-line bubble 120px (\(b.box.h))") }

    // 5. Gradient: delete the bubble under "sorry…" so it moves down; its fill must match the strip there.
    c = c1
    c.pieces.remove(at: sentIdx[2])
    let rMove = render(c, T1, imgs1, "delete_grouped_sent")
    if let b = rMove.placed.first(where: { $0.piece == c1.pieces[sentIdx[1]].id }) {
        let y = (b.box.y0 + b.box.y1) / 2, got = rMove.image.rgb(b.box.x0 + 24, y)
        let want = Strip(height: 2868).color(Double(y))
        check(got.maxDiff(want) < 6, "gradient: moved bubble shows the strip at its new row (\(got) vs \(want))")
    }

    // 6. Reactions on both sides; remove one.
    c = c1
    c.pieces[recvIdx[3]].reaction = "❤️"
    c.pieces[sentIdx[1]].reaction = "😂"
    let rReact = render(c, T1, imgs1, "reactions_added")
    c.pieces[recvIdx[3]].reaction = nil
    let rNoReact = render(c, T1, imgs1, "reaction_removed")
    check(meanDiff(rNoReact.image, rReact.image, y0: 2300, y1: 2600) > 0.5, "reactions: removing one changes the screen")

    // 8. Status bar, profile photo, username.
    var edits = c1
    var sb = StatusBar.detect(s1)
    sb.battery = 49
    edits.statusBar = sb
    let rSB = render(edits, T1, imgs1, "status_battery_49")
    check(meanDiff(rSB.image, r0.image, y0: 0, y1: 70) < 0.01, "status: top rows untouched")
    var photo = Bitmap(width: 64, height: 64)
    for y in 0..<64 { for x in 0..<64 { photo.set(x, y, RGB(230, 120, Double(x * 3))) } }
    edits.profilePhoto = "pfp"
    edits.username = "Jordan Lee"
    let rP = render(edits, T1, ["original": s1, "pfp": photo], "profile_edits")
    check(rP.image.rgb(275, 269).maxDiff(RGB(230, 120, 96)) < 40, "profile: nav avatar replaced")
    check(rP.image.rgb(90, 1157).maxDiff(RGB(230, 120, 96)) < 60, "profile: chat avatar replaced")
}

// 7. Every message type, from scratch on the template.
var imgs: [String: Bitmap] = ["original": s1]
for n in ["1 tall 9x16", "2 portrait 3x4", "3 square 1x1", "4 landscape 4x3", "5 wide 16x9", "6 panorama 3x1"] { imgs[n] = load("photo tests/" + n + ".png") }
var blank = Importer.blankChat(from: s1)
blank.pieces.removeAll { $0.content != .profileIntro }
let base = blank.now.addingTimeInterval(-3 * 3600)
func msg(_ content: Content, _ minutes: Double) -> Piece { Piece(content, time: base.addingTimeInterval(minutes * 60)) }
var conv = blank
conv.pieces += [
    msg(.text(.received, "yo did you see this"), 0),
    msg(.photo(.received, "4 landscape 4x3"), 1),
    msg(.text(.sent, "LMAO no way"), 2),
    msg(.voice(.sent, seconds: 3, seed: 7, played: false, transcript: nil), 3),
    msg(.voice(.received, seconds: 15, seed: 11, played: true, transcript: "Can you call me later"), 80),
    msg(.viewOnce(.received, opened: false), 81),
    msg(.viewOnce(.sent, opened: false), 82),
]
let rConv = render(conv, T1, imgs, "scratch_conversation")
check(rConv.placed.filter { $0.piece == nil }.count == 2, "scratch: 2 timestamps (first message, then after 78 min)")
var photos = blank
photos.pieces += ["2 portrait 3x4", "1 tall 9x16", "3 square 1x1", "6 panorama 3x1"].enumerated().map { msg(.photo(.sent, $0.element), Double($0.offset)) }
let rPh = render(photos, T1, imgs, "scratch_photos")
let sizes = rPh.placed.filter { $0.piece != nil && $0.title.contains("photo") }.map { [$0.box.w, $0.box.h] }
check(sizes == [[492, 656], [492, 765], [968, 968], [968, 467]], "photos: 3:4 492x656, 9:16 capped 492x765, square 968, panorama 968x467 (\(sizes))")
var stacks = blank
stacks.pieces += [msg(.stack(.received, ["2 portrait 3x4", "4 landscape 4x3", "1 tall 9x16"]), 0), msg(.stack(.sent, ["3 square 1x1", "5 wide 16x9"]), 1)]
_ = render(stacks, T1, imgs, "scratch_stacks")
var voices = blank
voices.pieces += [1, 3, 15].map { msg(.voice(.received, seconds: $0, seed: UInt64($0), played: false, transcript: nil), 0) }
let rV = render(voices, T1, imgs, "scratch_voices")
let vw = rV.placed.filter { $0.title.contains("voice") }.map { $0.box.w }
check(vw == [464, 698, 950], "voice widths by duration 464/698/950 (\(vw))")

// 9. Fill top: the profile intro scrolled under the header comes back whole from the earlier shot.
var scrolled = c1
scrolled.bottomGap += 250
let current = render(scrolled, T1, imgs1, "filltop_input_current").image
let curClean = Template.removingScrollIndicator(current), ftClean = Template.removingScrollIndicator(s1)
let LC = Layout.detect(curClean), LF = Layout.detect(ftClean)
print("   fill top: offset", Importer.align(curClean, LC, ftClean, LF) as Any, "current blocks", LC.blocks.map { "\($0.kind)@\($0.top)" },
      "zoneEnd", LC.zoneEnd, "earlier blocks", LF.blocks.map { "\($0.kind)@\($0.top)-\($0.bottom)" }, "earlier headerEnd", LF.headerEnd)
var ftChat = Importer.chat(from: current, fillTop: s1)
dump(ftChat, "fill top import")
check(ftChat.pieces.first?.sprite?.image == "filltop", "fill top: intro taken from the earlier screenshot")
ftChat.pieces.removeAll { $0.content.side == .received }
let TC = Template(current)
let rFT = render(ftChat, TC, ["original": current, "filltop": s1], "filltop_delete")
if let intro = rFT.placed.first(where: { $0.title == "Profile" }) {
    check(intro.box.y0 >= TC.L.zoneEnd, "fill top: intro fully below the header after deletes (\(intro.box.y0))")
    var streak = 0.0
    for y in TC.L.zoneEnd..<max(TC.L.zoneEnd, intro.box.y0) { for x in stride(from: 0, to: 1290, by: 3) { streak = max(streak, rFT.image.rgb(x, y).maxDiff(TC.L.bg)) } }
    check(streak < 8, "fill top: no streaks between header and intro (\(streak))")
}

// 10. Scroll indicator.
if let b5 = load("bugs/bug 5.png") {
    let clean = Template.removingScrollIndicator(b5)
    var left = 0.0
    for y in stride(from: 500, to: 2500, by: 10) { for x in 1300..<1314 { left = max(left, clean.rgb(x, y).maxDiff(clean.rgb(2, y))) } }
    check(left < 6, "scroll indicator removed (\(left))")
}

// Sample 2 round trip.
let T2 = Template(s2)
let c2 = Importer.chat(from: s2)
dump(c2, "sample 2")
let r2 = render(c2, T2, ["original": s2], "roundtrip_sample2")
check(meanDiff(r2.image, s2, y0: T2.L.zoneEnd, y1: T2.L.footerTop) < 0.5, "round trip sample 2: chat area matches")

// The real Wingstop screenshot, when present locally.
if let w = load("reactions and timestamps.png") {
    var cw = Importer.chat(from: w)
    if let i = cw.pieces.firstIndex(where: { $0.content.side == .sent && $0.reaction != nil }) { cw.pieces.remove(at: i) }
    _ = render(cw, Template(w), ["original": w], "wingstop_deleted")
}

print(failures == 0 ? "all checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
