import PhotosUI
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
                VStack(alignment: .leading, spacing: 32) {
                    hero
                    quickActions
                    recentEdits
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 128)
            }
            .background(Theme.bg)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 8) { Badge(); Text("Retext").font(.headline).foregroundStyle(Theme.text) }
                }
            }
            .toolbarBackground(Theme.bg, for: .navigationBar)
        }
        .task { await shots.load() }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose a screenshot to begin").font(.title2.weight(.medium)).foregroundStyle(Theme.text)
            if !shots.assets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(shots.assets, id: \.localIdentifier) { asset in
                            Button { Task { await openAsset(asset) } } label: { AssetThumb(asset: asset, manager: shots.manager) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                .scrollClipDisabled()
            }
            Button { pick(nil) } label: { Label("Browse screenshots", systemImage: "photo.on.rectangle") }
                .buttonStyle(PrimaryButtonStyle())
        }
    }

    private var quickActions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quick actions").font(.headline).foregroundStyle(Theme.text)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Tool.allCases) { tool in
                        Button { pick(tool) } label: {
                            VStack(spacing: 8) {
                                Image(systemName: tool.icon).font(.system(size: 18))
                                    .foregroundStyle(Theme.secondary)
                                    .frame(width: 56, height: 56)
                                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line))
                                Text(tool.rawValue).font(.caption).foregroundStyle(Theme.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(width: 72).lineLimit(2, reservesSpace: true)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollClipDisabled()
        }
    }

    private var recentEdits: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recent edits").font(.headline).foregroundStyle(Theme.text)
            if store.projects.isEmpty {
                Text("Your edits show up here").foregroundStyle(Theme.muted).font(.subheadline)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 16) {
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
        if let data, let p = await store.create(screenshot: data) { open = OpenRequest(project: p, tool: nil) }
    }
}

struct ProjectThumb: View {
    let project: Project
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.aspectRatio(0.46, contentMode: .fit)
                .overlay {
                    if let ui = UIImage(contentsOfFile: project.thumbURL.path) ?? UIImage(contentsOfFile: project.dir.appendingPathComponent("original.png").path) {
                        Image(uiImage: ui).resizable().scaledToFill()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line))
                .overlay(alignment: .topLeading) {
                    if project.messageCount > 0 {
                        SelectionBracket(arm: 6).stroke(Theme.accent, lineWidth: 1.5)
                            .frame(width: 16, height: 16).padding(8)
                    }
                }
            Text(project.updated, style: .relative).font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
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
        ZStack { if let image { Image(uiImage: image).resizable().scaledToFill() } else { Theme.card } }
            .frame(width: 120, height: 260)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line))
            .onAppear {
                manager.requestImage(for: asset, targetSize: CGSize(width: 360, height: 780), contentMode: .aspectFill, options: nil) { img, _ in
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
                        HStack(spacing: 12) {
                            ProjectThumb(project: p).frame(width: 56)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.updated, format: .dateTime.month().day().hour().minute()).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                                Text("\(p.messageCount) message\(p.messageCount == 1 ? "" : "s")").font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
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
            .overlay { if store.projects.isEmpty { ContentUnavailableView("No edits yet", systemImage: "folder", description: Text("Tap + to open a screenshot")) } }
        }
    }
}

/// Build a conversation from scratch on a template: the header, blur, profile intro and footer are
/// already there; you add the messages.
struct NewChatView: View {
    @EnvironmentObject var store: Store
    @Binding var open: OpenRequest?
    @State private var item: PhotosPickerItem?
    @State private var showPicker = false
    @State private var working = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Start a conversation").font(.title2.weight(.medium)).foregroundStyle(Theme.text)
                Text("Pick the screen it happens on. The status bar, header, profile and message bar come from it; you add the messages.")
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Button {
                    working = true
                    Task { if let p = await store.createBlankDefault() { open = OpenRequest(project: p, tool: nil) }; working = false }
                } label: { Label("Default template", systemImage: "rectangle.portrait") }
                .buttonStyle(PrimaryButtonStyle())
                Button { showPicker = true } label: {
                    Label("Use one of my screenshots", systemImage: "photo.on.rectangle")
                        .font(.body.weight(.semibold)).foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line))
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(16)
            .background(Theme.bg)
            .navigationTitle("New")
            .overlay { if working { ImportingOverlay() } }
        }
        .photosPicker(isPresented: $showPicker, selection: $item, matching: .screenshots)
        .onChange(of: item) { _, it in
            guard let it else { return }
            working = true
            Task {
                if let d = try? await it.loadTransferable(type: Data.self), let p = await store.create(screenshot: d, blank: true) {
                    open = OpenRequest(project: p, tool: nil)
                }
                item = nil; working = false
            }
        }
    }
}
