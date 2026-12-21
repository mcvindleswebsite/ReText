import Foundation
import RetextEngine

// Runs the engine on samples/ and writes before/after PNGs. Exits non-zero if a check fails.
setvbuf(stdout, nil, _IONBF, 0)   // keep output if a check traps
let args = CommandLine.arguments
let inDir = URL(fileURLWithPath: args.count > 1 ? args[1] : "samples")
let outDir = URL(fileURLWithPath: args.count > 2 ? args[2] : "out")
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
var failures = 0

func load(_ name: String) -> Bitmap? { Bitmap(url: inDir.appendingPathComponent(name)) }
func save(_ b: Bitmap, _ name: String) { try? b.pngData()!.write(to: outDir.appendingPathComponent(name)) }
func check(_ ok: Bool, _ msg: String) { print(ok ? "PASS" : "FAIL", msg); if !ok { failures += 1 } }
func dump(_ L: Layout, _ title: String) {
    print("== \(title): bg=\(L.bg) headerEnd=\(L.headerEnd) footerTop=\(L.footerTop)")
    for b in L.blocks {
        print("  \(b.kind.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)) y \(b.top)-\(b.bottom) x \(b.left)-\(b.right)"
              + (b.isTimestamp ? " timestamp" : "") + (b.isNewMessages ? " new-messages" : "") + (b.hasReaction ? " reaction" : ""))
    }
}
/// Runs edits chosen against the evolving layout; writes the result.
func run(_ img: Bitmap, _ name: String, _ steps: [(Layout) -> Edit?]) -> Bitmap? {
    var e = Engine(image: img)
    for step in steps {
        guard let edit = step(e.layout) else { check(false, "\(name): target block not found"); return nil }
        do { try e.apply(edit) } catch { check(false, "\(name): \(error)"); return nil }
    }
    save(e.image, "\(name).png")
    check(e.image.width == img.width && e.image.height == img.height, "\(name): same resolution")
    return e.image
}
func sent(_ L: Layout) -> [Block] { L.blocks.filter { $0.kind == .sent } }
func received(_ L: Layout) -> [Block] { L.blocks.filter { $0.kind == .received } }
func gapAbove(_ L: Layout, _ b: Block) -> Int? {
    guard let i = L.index(of: b.top), i > 0 else { return nil }
    return b.top - L.blocks[i - 1].bottom
}

let files = try FileManager.default.contentsOfDirectory(atPath: inDir.path).filter { $0.hasSuffix(".png") }.sorted()
for f in files { if let b = load(f) { dump(Layout.detect(b), f) } }

if let s1 = load("Instagram DM edited.png") {
    let L = Layout.detect(s1)
    check(sent(L).count == 3 && received(L).count == 4, "sample 1: 3 sent + 4 received bubbles")
    check(L.blocks.contains { $0.isNewMessages }, "sample 1: New messages divider found")

    // Test case 2's edits on the shot that still has "Edited": delete it, retype "hi whats up?" as "whats up".
    if let out = run(s1, "case2_delete-edited_retype", [
        { L in L.blocks.first { $0.kind == .label && !$0.isTimestamp && !$0.isNewMessages }.map { .delete(top: $0.top) } },
        { L in sent(L).first.map { .retype(top: $0.top, text: "whats up") } },
    ]) {
        let NL = Layout.detect(out)
        if let b = sent(NL).first, let g = gapAbove(NL, b) { check(abs(g - NL.px(55)) <= 1, "case2: timestamp to bubble gap \(g) == 55") }
        if let b = sent(NL).first { check(abs(b.bottom - b.top - NL.px(120)) <= 1, "case2: retyped bubble is single-line 120px (\(b.bottom - b.top))") }
    }

    // Delete the lower of two grouped sent bubbles: content shifts down, the upper one's corner opens up.
    if let out = run(s1, "delete_grouped_sent", [{ L in sent(L).last.map { .delete(top: $0.top) } }]) {
        check(sent(Layout.detect(out)).count == 2, "delete_grouped_sent: one sent bubble gone")
    }
    // Delete a received message between two timestamps.
    _ = run(s1, "delete_received", [{ L in received(L).dropFirst().first.map { .delete(top: $0.top) } }])
    // Remove the New messages divider: sent and received stay on their own sides.
    _ = run(s1, "remove_new_messages", [{ L in L.blocks.first { $0.isNewMessages }.map { .delete(top: $0.top) } }])
    // Reaction add, change, remove on the last received message.
    _ = run(s1, "reaction_add", [{ L in received(L).last.map { .reaction(top: $0.top, emoji: "❤️") } }])
    _ = run(s1, "reaction_change", [
        { L in received(L).last.map { .reaction(top: $0.top, emoji: "❤️") } },
        { L in received(L).last.map { .reaction(top: $0.top, emoji: "😂") } },
    ])
    if let out = run(s1, "reaction_remove", [
        { L in received(L).last.map { .reaction(top: $0.top, emoji: "❤️") } },
        { L in received(L).last.map { .reaction(top: $0.top, emoji: nil) } },
    ]) {
        let NL = Layout.detect(out)
        check(received(NL).last.map { !$0.hasReaction } ?? false, "reaction_remove: pill gone")
        check(received(NL).last?.top == received(L).last?.top, "reaction_remove: layout back in place")
    }
}

// MARK: - Bug-report regressions

/// Mean per-pixel difference over a rect.
func meanDiff(_ a: Bitmap, _ b: Bitmap, x0: Int, y0: Int, x1: Int, y1: Int) -> Double {
    var d = 0.0, n = 0.0
    for y in y0..<y1 { for x in stride(from: x0, to: x1, by: 2) { d += a.rgb(x, y).maxDiff(b.rgb(x, y)); n += 1 } }
    return n > 0 ? d / n : 0
}
/// Rows [y0, y1) holding dark ink inside the battery body, and the median dark run length.
func digitMetrics(_ img: Bitmap) -> (height: Int, stroke: Int) {
    var rows: [Int] = [], runs: [Int] = []
    for y in 78..<116 {
        var run = 0, any = false
        for x in 1112...1182 {
            let c = img.rgb(x, y)
            if max(c.r, c.g, c.b) < 90 { run += 1; any = true } else if run > 0 { if y > 88 && y < 104 { runs.append(run) }; run = 0 }
        }
        if any { rows.append(y) }
    }
    runs.sort()
    return ((rows.last ?? 0) - (rows.first ?? 0) + 1, runs.isEmpty ? 0 : runs[runs.count / 2])
}

if let s1 = load("Instagram DM edited.png") {
    let L = Layout.detect(s1)
    // 7. Layers: one Profile layer, labels only where there is real label text.
    check(L.blocks.first?.kind == .profile, "layers: profile photo + name + View profile are one Profile layer")
    check(L.blocks.filter { $0.kind == .label }.count == 6, "layers: exactly 4 timestamps + Edited + New messages (\(L.blocks.filter { $0.kind == .label }.count))")
    check(L.blocks.allSatisfy { $0.top >= L.headerEnd }, "layers: nothing detected inside the header")

    // 1-3. Status bar: detection, then a battery-only change keeps everything else.
    let was = StatusBar.detect(s1)
    check(was.signal == 4 && was.wifi && was.silent && (85...89).contains(was.battery), "status: detected 4 bars, Wi-Fi, silent, battery \(was.battery)")
    var sb = was
    sb.battery = 49
    if let out = run(s1, "status_battery_49", [{ _ in .statusBar(sb) }]) {
        check(meanDiff(out, s1, x0: 0, y0: 0, x1: 1320, y1: 70) < 0.01, "status: no band over the top rows")
        check(meanDiff(out, s1, x0: 0, y0: 60, x1: 1000, y1: 140) < 0.01, "status: time, bell, signal, Wi-Fi untouched")
        check(meanDiff(out, s1, x0: 1191, y0: 80, x1: 1202, y1: 112) < 0.01, "status: battery nub untouched")
        let a = digitMetrics(s1), b = digitMetrics(out)
        check(abs(a.height - b.height) <= 1 && abs(a.stroke - b.stroke) <= 1, "status: digits same size/weight (orig \(a), new \(b))")
    }
    sb.time = "10:08"; sb.battery = 15; sb.signal = 2; sb.wifi = false; sb.silent = false
    if let out = run(s1, "status_all_changed", [{ _ in .statusBar(sb) }]) {
        check(meanDiff(out, s1, x0: 0, y0: 0, x1: 1320, y1: 60) < 0.01 && meanDiff(out, s1, x0: 0, y0: 135, x1: 1320, y1: 400) < 0.01,
              "status: only glyph boxes change, no band")
    }

    // 8. Profile photo and username everywhere.
    var photo = Bitmap(width: 64, height: 64)
    for y in 0..<64 { for x in 0..<64 { photo.set(x, y, RGB(230, 120, Double(x * 3))) } }
    if let out = run(s1, "profile_photo", [{ _ in .profilePhoto(photo.pngData()!) }]) {
        check(out.rgb(275, 269).maxDiff(RGB(230, 120, 96)) < 40, "profile: nav avatar replaced")
        check(out.rgb(660, 515).maxDiff(RGB(230, 120, 96)) < 40, "profile: big avatar replaced")
        let top = out.rgb(660, 392)
        check(top.r > top.g + 40, "profile: big avatar replaced up into the header fade (\(top))")
        check(out.rgb(90, 1157).maxDiff(RGB(230, 120, 96)) < 60, "profile: chat avatar replaced")
    }
    _ = run(s1, "profile_rename", [{ _ in .username("Jordan Lee") }])

    // 4-5. Fill top: content scrolled so the profile photo sits under the header, then a delete brings it back down.
    // "Earlier" shot: the chat top with the photo fully below the header. "Current" shot: photo under the header.
    var earlierE = Engine(image: s1)
    earlierE.scroll(by: 150)
    let earlier = earlierE.image
    let EA = Layout.detect(earlier).profileAvatar
    var scrolled = Engine(image: s1)
    scrolled.scroll(by: -120)
    save(earlier, "filltop_input_earlier.png")
    save(scrolled.image, "filltop_input_current.png")
    var e = Engine(image: scrolled.image, fillTop: earlier)
    let SL = e.layout
    if let target = SL.blocks.filter({ $0.kind == .received }).dropFirst().first {
        try? e.apply(.delete(top: target.top))
        save(e.image, "filltop_delete.png")
        let NL = e.layout
        if let a = NL.profileAvatar {
            check(a.h >= 272 && a.h <= 280 && a.y0 >= NL.zoneEnd, "fill top: full profile photo back below the header (\(a))")
            var streak = 0.0
            for y in NL.zoneEnd..<a.y0 { for x in stride(from: 0, to: 1290, by: 3) { streak = max(streak, e.image.rgb(x, y).maxDiff(NL.bg)) } }
            check(streak < 8, "fill top: no streaks between header and photo (max \(streak))")
            let ea = EA ?? a
            let dy = a.y0 - ea.y0
            var d = 0.0, n = 0.0
            for y in ea.y0..<ea.y1 { for x in stride(from: ea.x0, to: ea.x1, by: 3) { d += e.image.rgb(x, y + dy).maxDiff(earlier.rgb(x, y)); n += 1 } }
            check(d / n < 3, "fill top: photo pixels match the earlier screenshot (mean diff \(d / n))")
        } else { check(false, "fill top: profile photo not found after delete") }
        // 4. Header shows no ghost of the photo once it has moved down out from under it.
        check(meanDiff(e.image, s1, x0: 400, y0: 150, x1: 920, y1: 340) < 3, "fill top: no ghost photo inside the header")
    }
}

// 6. Scroll indicator is painted out before any edit.
if let b5 = Bitmap(url: inDir.appendingPathComponent("bugs/bug 5.png")) {
    let clean = Engine(image: b5).image
    var left = 0.0
    for y in stride(from: 500, to: 2500, by: 10) { for x in 1300..<1314 { left = max(left, clean.rgb(x, y).maxDiff(clean.rgb(2, y))) } }
    check(left < 6, "scroll indicator removed (max residue \(left))")
}

if let s2 = load("Instagram DM edited 2.png") {
    // Insert a New messages divider above "idk u were in my recommended".
    if let out = run(s2, "insert_new_messages", [{ L in received(L).dropFirst(2).first.map { .newMessages(aboveTop: $0.top) } }]) {
        check(Layout.detect(out).blocks.contains { $0.isNewMessages }, "insert_new_messages: divider detected")
    }
    _ = run(s2, "delete_whats_up", [{ L in sent(L).first.map { .delete(top: $0.top) } }])
}

print(failures == 0 ? "all checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
