import Foundation
import RetextEngine

// Runs the engine on samples/ and writes before/after PNGs. Exits non-zero if a check fails.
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
    // Status bar.
    var sb = StatusBar()
    sb.time = "10:08"; sb.battery = 15; sb.charging = false; sb.signal = 2; sb.wifi = false; sb.silent = true
    _ = run(s1, "status_bar_low", [{ _ in .statusBar(sb) }])
    sb.battery = 64; sb.lowPower = true; sb.charging = true; sb.wifi = true; sb.signal = 4; sb.silent = false
    _ = run(s1, "status_bar_lowpower_charging", [{ _ in .statusBar(sb) }])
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
