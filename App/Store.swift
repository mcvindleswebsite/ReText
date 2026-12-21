import SwiftUI
import RetextEngine

/// One edited screen on disk: Documents/Projects/<id>/
///   original.png  the screenshot (or template) exactly as imported, Display P3 intact
///   filltop.png   optional earlier screenshot
///   chat.json     the pieces
///   media/*.png   photos added to the chat
///   thumb.jpg
struct Project: Identifiable, Hashable {
    let id: String
    var updated: Date
    var messageCount: Int
    var dir: URL { Store.root.appendingPathComponent(id) }
    var thumbURL: URL { dir.appendingPathComponent("thumb.jpg") }
    var chatURL: URL { dir.appendingPathComponent("chat.json") }
    var mediaDir: URL { dir.appendingPathComponent("media") }
}

@MainActor
final class Store: ObservableObject {
    nonisolated static let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Projects")
    @Published var projects: [Project] = []

    init() { reload() }

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.root, withIntermediateDirectories: true)
        let ids = (try? fm.contentsOfDirectory(atPath: Self.root.path)) ?? []
        projects = ids.compactMap { id in
            let dir = Self.root.appendingPathComponent(id)
            guard fm.fileExists(atPath: dir.appendingPathComponent("chat.json").path) else { return nil }
            let date = (try? fm.attributesOfItem(atPath: dir.path)[.modificationDate] as? Date) ?? .distantPast
            let n = Self.loadChat(dir.appendingPathComponent("chat.json"))?.pieces.filter { $0.content.isMessage }.count ?? 0
            return Project(id: id, updated: date, messageCount: n)
        }.sorted { $0.updated > $1.updated }
    }

    nonisolated static func loadChat(_ url: URL) -> Chat? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Chat.self, from: d)
    }

    /// The screenshot's own bytes when it is a PNG (keeps Display P3 untouched), else a PNG of it.
    nonisolated static func originalPNG(_ data: Data) -> Data? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        guard let ui = UIImage(data: data), let cg = ui.cgImage, let b = Bitmap(cgImage: cg) else { return nil }
        return b.pngData()
    }

    /// Imports a screenshot (reading its messages, timestamps and photo) into a new project.
    func create(screenshot data: Data, fillTop: Data? = nil, blank: Bool = false) async -> Project? {
        guard let png = Self.originalPNG(data), let shot = Bitmap(pngData: png) else { return nil }
        let ft = fillTop.flatMap(Self.originalPNG)
        let taken = Importer.dateTaken(data)
        let chat = await Task.detached(priority: .userInitiated) { () -> Chat in
            blank ? Importer.blankChat(from: shot, taken: taken)
                  : Importer.chat(from: shot, fillTop: ft.flatMap { Bitmap(pngData: $0) }, taken: taken)
        }.value
        let id = UUID().uuidString
        let dir = Self.root.appendingPathComponent(id)
        do {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("media"), withIntermediateDirectories: true)
            try png.write(to: dir.appendingPathComponent("original.png"))
            if let ft { try ft.write(to: dir.appendingPathComponent("filltop.png")) }
            try JSONEncoder().encode(chat).write(to: dir.appendingPathComponent("chat.json"))
        } catch { return nil }
        reload()
        return projects.first { $0.id == id }
    }

    /// A blank conversation on the built-in template.
    func createBlankDefault() async -> Project? {
        guard let png = Importer.defaultTemplate?.pngData() else { return nil }
        return await create(screenshot: png, blank: true)
    }

    func delete(_ p: Project) {
        try? FileManager.default.removeItem(at: p.dir)
        reload()
    }

    func save(_ p: Project, chat: Chat, rendered: UIImage?) {
        try? JSONEncoder().encode(chat).write(to: p.chatURL)
        if let thumb = rendered?.preparingThumbnail(of: CGSize(width: 300, height: 652))?.jpegData(compressionQuality: 0.8) {
            try? thumb.write(to: p.thumbURL)
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: p.dir.path)
        reload()
    }

    /// Adds a photo to a project's media and returns its key.
    nonisolated static func addMedia(_ data: Data, to p: Project) -> String? {
        guard let ui = UIImage(data: data) else { return nil }
        let maxSide: CGFloat = 1600
        let k = min(1, maxSide / max(ui.size.width * ui.scale, ui.size.height * ui.scale))
        let size = CGSize(width: ui.size.width * ui.scale * k, height: ui.size.height * ui.scale * k)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        guard let png = UIGraphicsImageRenderer(size: size, format: fmt).image(actions: { _ in ui.draw(in: CGRect(origin: .zero, size: size)) }).pngData() else { return nil }
        let key = "media/" + UUID().uuidString
        try? FileManager.default.createDirectory(at: p.mediaDir, withIntermediateDirectories: true)
        try? png.write(to: p.dir.appendingPathComponent(key + ".png"))
        return key
    }

    /// All images a chat can reference: the original, the fill-top shot and every media file.
    nonisolated static func images(for p: Project) -> [String: Bitmap] {
        var out: [String: Bitmap] = [:]
        out["original"] = Bitmap(url: p.dir.appendingPathComponent("original.png"))
        out["filltop"] = Bitmap(url: p.dir.appendingPathComponent("filltop.png"))
        let files = (try? FileManager.default.contentsOfDirectory(atPath: p.mediaDir.path)) ?? []
        for f in files where f.hasSuffix(".png") {
            out["media/" + f.dropLast(4)] = Bitmap(url: p.mediaDir.appendingPathComponent(f))
        }
        return out
    }
}
