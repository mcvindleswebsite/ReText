import Photos
import SwiftUI

struct HomeView: View {
    @EnvironmentObject var store: Store
    @Binding var open: OpenRequest?
    var pick: (Tool?) -> Void
    @StateObject var shots = RecentScreenshots()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    hero
                    quickActions
                    recentEdits
                }
                .padding(.horizontal, 18).padding(.bottom, 120)
            }
            .background(Theme.bg)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 10) { Badge(); Text("Retext").font(.title3.weight(.bold)) }
                }
            }
            .toolbarBackground(Theme.bg, for: .navigationBar)
        }
        .task { await shots.load() }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose a screenshot to begin").font(.title2.weight(.bold))
            Button { pick(nil) } label: {
                Label("Browse screenshots", systemImage: "photo.on.rectangle")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.white)
            }
            if !shots.assets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(shots.assets, id: \.localIdentifier) { asset in
                            AssetThumb(asset: asset, manager: shots.manager)
                                .onTapGesture { Task { await openAsset(asset) } }
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var quickActions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quick actions").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(Tool.allCases) { tool in
                        Button { pick(tool) } label: {
                            VStack(spacing: 8) {
                                Image(systemName: tool.icon).font(.title3)
                                    .frame(width: 56, height: 56)
                                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                Text(tool.rawValue).font(.caption).multilineTextAlignment(.center)
                                    .frame(width: 76).lineLimit(2, reservesSpace: true)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var recentEdits: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recent edits").font(.headline)
            if store.projects.isEmpty {
                Text("Your edits show up here.").foregroundStyle(.secondary).font(.subheadline)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 12) {
                ForEach(store.projects) { p in
                    Button { open = OpenRequest(project: p, tool: nil) } label: { ProjectThumb(project: p) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    private func openAsset(_ asset: PHAsset) async {
        let opts = PHImageRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.version = .current
        let data: Data? = await withCheckedContinuation { c in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { d, _, _, _ in c.resume(returning: d) }
        }
        if let data, let p = store.create(from: data) { open = OpenRequest(project: p, tool: nil) }
    }
}

struct ProjectThumb: View {
    let project: Project
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(0.46, contentMode: .fit)
                .overlay {
                    if let ui = UIImage(contentsOfFile: project.thumbURL.path) ?? UIImage(contentsOfFile: project.dir.appendingPathComponent("original.png").path) {
                        Image(uiImage: ui).resizable().scaledToFill()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line))
            Text(project.updated, style: .relative).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

@MainActor
final class RecentScreenshots: ObservableObject {
    @Published var assets: [PHAsset] = []
    let manager = PHCachingImageManager()

    func load() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { return }
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 20
        opts.predicate = NSPredicate(format: "(mediaSubtype & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
        let res = PHAsset.fetchAssets(with: .image, options: opts)
        var out: [PHAsset] = []
        res.enumerateObjects { a, _, _ in out.append(a) }
        assets = out
    }
}

struct AssetThumb: View {
    let asset: PHAsset
    let manager: PHCachingImageManager
    @State private var image: UIImage?
    var body: some View {
        ZStack { if let image { Image(uiImage: image).resizable().scaledToFill() } else { Theme.bg } }
            .frame(width: 70, height: 140)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line))
            .onAppear {
                manager.requestImage(for: asset, targetSize: CGSize(width: 210, height: 420), contentMode: .aspectFill, options: nil) { img, _ in
                    if let img { image = img }
                }
            }
    }
}

struct FilesView: View {
    @EnvironmentObject var store: Store
    @Binding var open: OpenRequest?
    var body: some View {
        NavigationStack {
            List {
                ForEach(store.projects) { p in
                    Button { open = OpenRequest(project: p, tool: nil) } label: {
                        HStack(spacing: 14) {
                            ProjectThumb(project: p).frame(width: 54)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.updated, format: .dateTime.month().day().hour().minute()).font(.subheadline.weight(.semibold))
                                Text("\(p.editCount) edit\(p.editCount == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete { idx in idx.map { store.projects[$0] }.forEach(store.delete) }
                .listRowBackground(Theme.card)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Files")
            .overlay { if store.projects.isEmpty { ContentUnavailableView("No edits yet", systemImage: "folder", description: Text("Tap + to open a screenshot.")) } }
        }
    }
}
