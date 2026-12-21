import SwiftUI
import RetextEngine

/// One edited screenshot on disk: Documents/Projects/<id>/{original.png, filltop.png, edits.json, thumb.jpg}
struct Project: Identifiable, Hashable {
    let id: String
    var updated: Date
    var editCount: Int
    var dir: URL { Store.root.appendingPathComponent(id) }
    var thumbURL: URL { dir.appendingPathComponent("thumb.jpg") }
}

@MainActor
final class Store: ObservableObject {
    static let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Projects")
    @Published var projects: [Project] = []

    init() { reload() }

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.root, withIntermediateDirectories: true)
        let ids = (try? fm.contentsOfDirectory(atPath: Self.root.path)) ?? []
        projects = ids.compactMap { id in
            let dir = Self.root.appendingPathComponent(id)
            guard fm.fileExists(atPath: dir.appendingPathComponent("original.png").path) else { return nil }
            let date = (try? fm.attributesOfItem(atPath: dir.path)[.modificationDate] as? Date) ?? .distantPast
            return Project(id: id, updated: date, editCount: Self.edits(in: dir).count)
        }.sorted { $0.updated > $1.updated }
    }

    func create(from imageData: Data) -> Project? {
        guard let ui = UIImage(data: imageData), let png = ui.normalizedPNG() else { return nil }
        let id = UUID().uuidString
        let dir = Self.root.appendingPathComponent(id)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: dir.appendingPathComponent("original.png"))
        } catch { return nil }
        reload()
        return projects.first { $0.id == id }
    }

    func delete(_ p: Project) {
        try? FileManager.default.removeItem(at: p.dir)
        reload()
    }

    static func edits(in dir: URL) -> [Edit] {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("edits.json")) else { return [] }
        return (try? JSONDecoder().decode([Edit].self, from: d)) ?? []
    }

    func save(_ p: Project, edits: [Edit], rendered: UIImage?) {
        try? JSONEncoder().encode(edits).write(to: p.dir.appendingPathComponent("edits.json"))
        if let thumb = rendered?.preparingThumbnail(of: CGSize(width: 300, height: 652))?.jpegData(compressionQuality: 0.8) {
            try? thumb.write(to: p.thumbURL)
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: p.dir.path)
        reload()
    }
}

extension UIImage {
    /// PNG with orientation baked in, at the screenshot's native pixel size.
    func normalizedPNG() -> Data? {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let px = CGSize(width: size.width * scale, height: size.height * scale)
        return UIGraphicsImageRenderer(size: px, format: fmt).image { _ in draw(in: CGRect(origin: .zero, size: px)) }.pngData()
    }
}
