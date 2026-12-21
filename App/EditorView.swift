import Photos
import PhotosUI
import SwiftUI
import RetextEngine

/// Holds one project's chat. Every edit changes the chat; the screen is rendered from scratch each time.
@MainActor
final class EditorModel: ObservableObject {
    let project: Project
    let store: Store
    @Published var chat: Chat
    @Published var image: UIImage?
    @Published var placed: [Placed] = []
    @Published var crops: [String: UIImage] = [:]
    @Published var selectedID: String?
    @Published var busy = true
    @Published var message: String?
    @Published private(set) var history: [Chat] = []
    @Published private(set) var future: [Chat] = []
    private(set) var template: Template?
    private(set) var images: [String: Bitmap] = [:]
    private var bitmap: Bitmap?
    private var generation = 0

    init(project: Project, store: Store) {
        self.project = project
        self.store = store
        chat = Store.loadChat(project.chatURL) ?? Chat()
        Task { await load() }
    }

    func load() async {
        let p = project
        let (imgs, t) = await Task.detached(priority: .userInitiated) { () -> ([String: Bitmap], Template?) in
            let imgs = Store.images(for: p)
            return (imgs, imgs["original"].map { Template($0) })
        }.value
        images = imgs
        template = t
        if t == nil { message = "Couldn't open this screenshot." }
        render()
    }

    func render() {
        guard let template else { return }
        generation += 1
        let gen = generation, chat = chat, imgs = images
        busy = true
        Task.detached(priority: .userInitiated) {
            let r = Renderer.render(chat, template: template, images: imgs)
            let cg = r.image.cgImage()
            var crops: [String: UIImage] = [:]
            if let cg {
                for p in r.placed {
                    let b = p.box
                    let rect = CGRect(x: max(0, b.x0 - 8), y: max(0, b.y0 - 4), width: min(cg.width, b.x1 + 8) - max(0, b.x0 - 8),
                                      height: min(cg.height, b.y1 + 4) - max(0, b.y0 - 4))
                    if rect.width > 0, rect.height > 0, let c = cg.cropping(to: rect) { crops[p.id] = UIImage(cgImage: c) }
                }
            }
            await MainActor.run {
                guard gen == self.generation else { return }
                self.bitmap = r.image
                self.image = cg.map { UIImage(cgImage: $0) }
                self.placed = r.placed
                self.crops = crops
                self.busy = false
                if self.selectedID.map({ id in !r.placed.contains { $0.id == id } }) == true { self.selectedID = nil }
                self.store.save(self.project, chat: self.chat, rendered: self.image)
            }
        }
    }

    // MARK: edits

    func change(_ f: (inout Chat) -> Void) {
        history.append(chat)
        future.removeAll()
        f(&chat)
        render()
    }

    func undo() {
        guard let last = history.popLast() else { return }
        future.append(chat); chat = last; render()
    }

    func redo() {
        guard let next = future.popLast() else { return }
        history.append(chat); chat = next; render()
    }

    var selected: Placed? { placed.first { $0.id == selectedID } }
    var selectedIndex: Int? { selected?.piece.flatMap { id in chat.pieces.firstIndex { $0.id == id } } }
    var selectedPiece: Piece? { selectedIndex.map { chat.pieces[$0] } }

    func select(x: Int, y: Int) {
        let hits = placed.filter { x >= $0.box.x0 - 20 && x < $0.box.x1 + 20 && y >= $0.box.y0 && y < $0.box.y1 }
        selectedID = (hits.first { $0.piece != nil } ?? hits.first)?.id
    }

    /// Time for a new message: a minute after the one it follows.
    func nextTime(after index: Int?) -> Date {
        let before = index.map { Array(chat.pieces[...$0]) } ?? chat.pieces
        return before.last(where: { $0.time != nil })?.time?.addingTimeInterval(60) ?? chat.now.addingTimeInterval(-60)
    }

    func insert(_ content: Content) {
        let at = selectedIndex
        var p = Piece(content, time: content.isMessage ? nextTime(after: at) : nil)
        if case .voice = content { p.time = nextTime(after: at) }
        change { c in
            if let at { c.pieces.insert(p, at: at + 1) } else { c.pieces.append(p) }
        }
        selectedID = p.id.uuidString
    }

    func update(_ f: (inout Piece) -> Void) {
        guard let i = selectedIndex else { return }
        change { f(&$0.pieces[i]) }
    }

    func delete() {
        guard let i = selectedIndex else { return }
        change { $0.pieces.remove(at: i) }
        selectedID = nil
    }

    func move(_ by: Int) {
        guard let i = selectedIndex, chat.pieces.indices.contains(i + by) else { return }
        change { $0.pieces.swapAt(i, i + by) }
    }

    func retype(_ text: String) {
        update { p in
            guard let side = p.content.side else { return }
            p.content = .text(side, text)
            p.sprite = nil
        }
    }

    func addMedia(_ data: [Data]) -> [String] {
        let keys = data.compactMap { Store.addMedia($0, to: project) }
        for k in keys { images[k] = Bitmap(url: project.dir.appendingPathComponent(k + ".png")) }
        return keys
    }

    func setFillTop(_ data: Data) {
        guard let png = Store.originalPNG(data), let ft = Bitmap(pngData: png), let original = images["original"] else { return }
        try? png.write(to: project.dir.appendingPathComponent("filltop.png"))
        images["filltop"] = ft
        let now = chat.now
        busy = true
        Task {
            let c = await Task.detached { Importer.chat(from: original, fillTop: ft, taken: now) }.value
            change { $0 = c }
        }
    }

    var detectedStatusBar: StatusBar {
        chat.statusBar ?? images["original"].map { StatusBar.detect($0) } ?? StatusBar()
    }

    func saveToPhotos() {
        guard let data = bitmap?.pngData() else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in self.message = "Allow Photos access in Settings to save." }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }) { ok, err in
                Task { @MainActor in self.message = ok ? "Saved to Photos" : (err?.localizedDescription ?? "Couldn't save") }
            }
        }
    }

    func exportURL() -> URL? {
        guard let data = bitmap?.pngData() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Retext.png")
        try? data.write(to: url)
        return url
    }
}

enum Sheet: Identifiable {
    case text(new: Side?), time, reaction, voice, status, rename, now
    var id: String { "\(self)" }
}

enum PickerPurpose { case photo(Side), stack(Side), profile, fillTop, replacePhoto }

struct EditorView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m: EditorModel
    @State private var tool: Tool?
    @State private var showLayers = true
    @State private var sheet: Sheet?
    @State private var picker: PickerPurpose?
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPicker = false
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    init(project: Project, tool: Tool?, store: Store) {
        _m = StateObject(wrappedValue: EditorModel(project: project, store: store))
        _tool = State(initialValue: tool)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            canvas
            if let tool, m.selectedID == nil, [.remove, .retype, .removeLabel, .newMessages, .reaction].contains(tool) {
                Text(tool.hint).font(.footnote).foregroundStyle(Theme.secondary)
                    .padding(.vertical, 8).frame(maxWidth: .infinity).background(Theme.raised)
            }
            contextBar
            if showLayers { layers }
        }
        .background(Theme.bg.ignoresSafeArea())
        .overlay { if m.busy { ProgressView().controlSize(.large).padding(24).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        .alert(m.message ?? "", isPresented: Binding(get: { m.message != nil }, set: { if !$0 { m.message = nil } })) { Button("OK") {} }
        .sheet(item: $sheet) { s in sheetView(s) }
        .photosPicker(isPresented: $showPicker, selection: $pickerItems, maxSelectionCount: pickerMax, matching: pickerFilter)
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty, let purpose = picker else { return }
            Task {
                var datas: [Data] = []
                for it in items { if let d = try? await it.loadTransferable(type: Data.self) { datas.append(d) } }
                pickerItems = []
                handlePicked(datas, purpose)
            }
        }
        .onAppear {
            switch tool {
            case .statusBar: sheet = .status; tool = nil
            case .fillTop: pick(.fillTop); tool = nil
            default: break
            }
        }
    }

    var pickerMax: Int { if case .stack = picker { return 10 }; return 1 }
    var pickerFilter: PHPickerFilter { if case .fillTop = picker { return .screenshots }; return .images }

    func pick(_ p: PickerPurpose) { picker = p; showPicker = true }

    func handlePicked(_ datas: [Data], _ purpose: PickerPurpose) {
        switch purpose {
        case .photo(let side):
            if let k = m.addMedia(Array(datas.prefix(1))).first { m.insert(.photo(side, k)) }
        case .stack(let side):
            let keys = m.addMedia(datas)
            if keys.count == 1 { m.insert(.photo(side, keys[0])) } else if !keys.isEmpty { m.insert(.stack(side, keys)) }
        case .replacePhoto:
            if let k = m.addMedia(Array(datas.prefix(1))).first {
                m.update { p in
                    switch p.content {
                    case .photo(let s, _): p.content = .photo(s, k); p.sprite = nil
                    default: break
                    }
                }
            }
        case .profile:
            if let k = m.addMedia(Array(datas.prefix(1))).first { m.change { $0.profilePhoto = k } }
        case .fillTop:
            if let d = datas.first { m.setFillTop(d) }
        }
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 20) {
            Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
            Badge(size: 24)
            Spacer()
            Button { m.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(m.history.isEmpty || m.busy).accessibilityLabel("Undo")
            Button { m.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(m.future.isEmpty || m.busy).accessibilityLabel("Redo")
            Button { withAnimation { showLayers.toggle() } } label: { Image(systemName: "square.3.layers.3d") }
                .accessibilityLabel("Layers")
            Menu {
                Button { m.saveToPhotos() } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
                if let url = m.exportURL() { ShareLink(item: url) { Label("Share…", systemImage: "square.and.arrow.up") } }
            } label: {
                Text("Export").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.bg)
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(Theme.text, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .font(.system(size: 17, weight: .medium))
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    // MARK: canvas

    private var canvas: some View {
        GeometryReader { geo in
            if let img = m.image {
                let fit = min(geo.size.width / img.size.width, geo.size.height / img.size.height)
                let size = CGSize(width: img.size.width * fit, height: img.size.height * fit)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: img).resizable().frame(width: size.width, height: size.height)
                    if let b = m.selected?.box {
                        ZStack {
                            Rectangle().fill(Theme.accent.opacity(0.08))
                            Rectangle().stroke(Theme.accent.opacity(0.5), lineWidth: 1 / scale)
                            SelectionBracket(arm: 10 / scale).stroke(Theme.accent, lineWidth: 2 / scale)
                        }
                        .frame(width: CGFloat(b.w) * fit + 8, height: CGFloat(b.h) * fit + 8)
                        .offset(x: CGFloat(b.x0) * fit - 4, y: CGFloat(b.y0) * fit - 4)
                        .allowsHitTesting(false)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .onTapGesture { loc in tapped(x: Int(loc.x / fit), y: Int(loc.y / fit)) }
                .scaleEffect(scale)
                .offset(offset)
                .frame(width: geo.size.width, height: geo.size.height)
                .gesture(MagnifyGesture()
                    .onChanged { v in scale = min(6, max(1, lastScale * v.magnification)) }
                    .onEnded { _ in lastScale = scale; if scale == 1 { offset = .zero; lastOffset = .zero } })
                .simultaneousGesture(DragGesture(minimumDistance: 10)
                    .onChanged { v in if scale > 1 { offset = CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height) } }
                    .onEnded { _ in lastOffset = offset })
                .onTapGesture(count: 2) { withAnimation { scale = 1; lastScale = 1; offset = .zero; lastOffset = .zero } }
            } else {
                Color.clear
            }
        }
        .clipped()
    }

    private func tapped(x: Int, y: Int) {
        m.select(x: x, y: y)
        guard let t = tool, let p = m.selectedPiece else { return }
        switch t {
        case .remove where p.content.isMessage: m.delete()
        case .retype where p.content.isMessage: sheet = .text(new: nil)
        case .removeLabel where p.edited: m.update { $0.edited = false; $0.editedSprite = nil }
        case .newMessages: m.selectedID = nil; insertAbove(p, .newMessages)
        case .reaction where p.content.isMessage: sheet = .reaction
        default: break
        }
    }

    private func insertAbove(_ p: Piece, _ content: Content) {
        guard let i = m.chat.pieces.firstIndex(where: { $0.id == p.id }) else { return }
        m.change { $0.pieces.insert(Piece(content), at: i) }
    }

    // MARK: context bar

    @ViewBuilder private var contextBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let s = m.selected, s.piece == nil {
                    Text("Timestamps follow message times. Change the time of the message under it.")
                        .font(.footnote).foregroundStyle(Theme.secondary)
                    chip("Deselect", "xmark.circle") { m.selectedID = nil }
                } else if let p = m.selectedPiece {
                    pieceChips(p)
                } else {
                    addMenu
                    chip("Status bar", "battery.75percent") { sheet = .status }
                    chip("Rename", "character.cursor.ibeam") { sheet = .rename }
                    chip("Profile photo", "person.crop.circle") { pick(.profile) }
                    chip("Screenshot time", "clock") { sheet = .now }
                    chip("Fill top", "rectangle.topthird.inset.filled") { pick(.fillTop) }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .background(Theme.card)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
        .disabled(m.busy)
    }

    @ViewBuilder private func pieceChips(_ p: Piece) -> some View {
        addMenu
        if p.content.isMessage {
            if case .text = p.content { chip("Retype", "character.cursor.ibeam") { sheet = .text(new: nil) } }
            chip("Time", "clock") { sheet = .time }
            chip(p.reaction == nil ? "React" : "Reaction", "face.smiling") { sheet = .reaction }
            if p.content.side == .sent {
                chip(p.edited ? "Remove Edited" : "Mark Edited", "pencil") {
                    m.update { $0.edited.toggle(); if !$0.edited { $0.editedSprite = nil } }
                }
            }
            switch p.content {
            case .viewOnce(.received, let opened):
                chip(opened ? "Mark unopened" : "Mark opened", "eye") { m.update { $0.content = .viewOnce(.received, opened: !opened) } }
            case .voice:
                chip("Voice", "waveform") { sheet = .voice }
            case .photo:
                chip("Replace photo", "photo") { pick(.replacePhoto) }
            default: EmptyView()
            }
        }
        chip("Up", "arrow.up") { m.move(-1) }
        chip("Down", "arrow.down") { m.move(1) }
        chip("Delete", "trash") { m.delete() }
        chip("Deselect", "xmark.circle") { m.selectedID = nil }
    }

    private var addMenu: some View {
        Menu {
            Section("Text") {
                Button("Sent message") { sheet = .text(new: .sent) }
                Button("Received message") { sheet = .text(new: .received) }
            }
            Section("Photos") {
                Button("Sent photo") { pick(.photo(.sent)) }
                Button("Received photo") { pick(.photo(.received)) }
                Button("Sent photos (stack)") { pick(.stack(.sent)) }
                Button("Received photos (stack)") { pick(.stack(.received)) }
            }
            Section("View once") {
                Button("Sent view-once photo") { m.insert(.viewOnce(.sent, opened: false)) }
                Button("Received view-once (unopened)") { m.insert(.viewOnce(.received, opened: false)) }
                Button("Received view-once (opened)") { m.insert(.viewOnce(.received, opened: true)) }
            }
            Section("Voice") {
                Button("Sent voice message") { m.insert(.voice(.sent, seconds: 5, seed: .random(in: 1...UInt64.max), played: false, transcript: nil)) }
                Button("Received voice message") { m.insert(.voice(.received, seconds: 5, seed: .random(in: 1...UInt64.max), played: false, transcript: nil)) }
            }
            Button("New messages bar") { m.insert(.newMessages) }
        } label: {
            Label(m.selectedID == nil ? "Add" : "Add below", systemImage: "plus")
                .font(.subheadline.weight(.medium)).foregroundStyle(Theme.bg)
                .padding(.horizontal, 12).frame(height: 36)
                .background(Theme.text, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func chip(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                .padding(.horizontal, 12).frame(height: 36)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.line))
        }
        .buttonStyle(.plain)
    }

    // MARK: layers

    private var layers: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Layers").font(.footnote.weight(.medium)).foregroundStyle(Theme.secondary)
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
            ScrollView {
                LazyVStack(spacing: 2) {
                    layerRow(id: "header", title: "Header · locked", icon: "lock", crop: nil)
                    ForEach(m.placed) { p in
                        layerRow(id: p.id, title: p.title, icon: p.piece == nil ? "clock" : icon(p.title), crop: m.crops[p.id])
                    }
                }
            }
        }
        .frame(height: 190)
        .background(Theme.bg)
    }

    private func icon(_ title: String) -> String {
        if title.hasPrefix("Sent") { return "arrow.up.right" }
        if title.hasPrefix("Received") { return "arrow.down.left" }
        if title == "Profile" { return "person.crop.circle" }
        if title == "New messages" { return "line.3.horizontal.decrease" }
        return "square.dashed"
    }

    private func layerRow(id: String, title: String, icon: String, crop: UIImage?) -> some View {
        let selected = m.selectedID == id
        return Button { if id != "header" { m.selectedID = id } } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 16)).frame(width: 20).foregroundStyle(Theme.muted)
                if let crop { Image(uiImage: crop).resizable().scaledToFit().frame(height: 24).frame(maxWidth: 168, alignment: .leading) }
                Spacer()
                Text(title).font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(selected ? Theme.raised : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { if selected { SelectionBracket(arm: 6).stroke(Theme.accent, lineWidth: 1.5).padding(2) } }
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: sheets

    @ViewBuilder private func sheetView(_ s: Sheet) -> some View {
        switch s {
        case .text(let new):
            TextSheet(title: new == nil ? "Retype message" : (new == .sent ? "New sent message" : "New received message"),
                      initial: "") { text in
                if let side = new { m.insert(.text(side, text)) } else { m.retype(text) }
            }
            .presentationDetents([.height(260)])
        case .time:
            TimeSheet(initial: m.selectedPiece?.time ?? m.nextTime(after: m.selectedIndex), now: m.chat.now) { d in m.update { $0.time = d } }
                .presentationDetents([.medium])
        case .reaction:
            ReactionSheet(hasReaction: m.selectedPiece?.reaction != nil) { e in m.update { $0.reaction = e; if e != "" { $0.reactionSprite = nil } } }
                .presentationDetents([.height(330)])
        case .voice:
            if let p = m.selectedPiece, case .voice(let side, let secs, let seed, let played, let tr) = p.content {
                VoiceSheet(seconds: secs, played: played, transcript: tr) { s2, pl, t2, shuffle in
                    m.update { $0.content = .voice(side, seconds: s2, seed: shuffle ? .random(in: 1...UInt64.max) : seed, played: pl, transcript: t2) }
                }
                .presentationDetents([.medium])
            }
        case .status:
            StatusBarSheet(initial: m.detectedStatusBar) { sb in m.change { $0.statusBar = sb } }
                .presentationDetents([.medium, .large])
        case .rename:
            TextSheet(title: "Rename", initial: m.chat.username ?? "", note: "Changes the name in the top bar and under the profile photo.") { name in
                m.change { $0.username = name }
            }
            .presentationDetents([.height(260)])
        case .now:
            TimeSheet(initial: m.chat.now, now: nil) { d in m.change { $0.now = d } }
                .presentationDetents([.medium])
        }
    }
}

struct TextSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @State var text: String
    var note = "Drawn in SF Pro at the size of the screenshot's text."
    let apply: (String) -> Void

    init(title: String, initial: String, note: String? = nil, apply: @escaping (String) -> Void) {
        self.title = title
        _text = State(initialValue: initial)
        if let note { self.note = note }
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                TextField("Text", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(12).background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(note).font(.caption).foregroundStyle(Theme.muted)
                Spacer()
            }
            .padding()
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { apply(text); dismiss() }.disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct TimeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var date: Date
    let now: Date?
    let apply: (Date) -> Void

    init(initial: Date, now: Date?, apply: @escaping (Date) -> Void) {
        _date = State(initialValue: initial)
        self.now = now
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Time", selection: $date)
                if let now {
                    Text("Shows as “\(Renderer.timestampText(date, now: now))”. A timestamp appears above a message when an hour or more passed since the one before it.")
                        .font(.caption).foregroundStyle(Theme.muted)
                } else {
                    Text("When the screenshot was taken. Timestamps read relative to this (today, YESTERDAY, weekday).")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
            }
            .navigationTitle(now == nil ? "Screenshot time" : "Message time").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Apply") { apply(date); dismiss() } }
            }
        }
    }
}

struct ReactionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let hasReaction: Bool
    let apply: (String?) -> Void
    @State private var custom = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 16) {
                    ForEach(["❤️", "😂", "😮", "😢", "😡", "👍", "🔥", "🙏", "😍", "💀", "😭", "👀"], id: \.self) { e in
                        Button { apply(e); dismiss() } label: { Text(e).font(.system(size: 34)) }
                    }
                }
                HStack {
                    TextField("Any emoji", text: $custom)
                        .padding(12).background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Button("Use") { apply(String(custom.prefix(1))); dismiss() }.disabled(custom.isEmpty)
                }
                if hasReaction {
                    Button(role: .destructive) { apply(nil); dismiss() } label: { Label("Remove reaction", systemImage: "trash") }
                }
            }
            .padding()
            .navigationTitle("Reaction").navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct VoiceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var seconds: Int
    @State var played: Bool
    @State var mode: Int          // 0 View transcription, 1 Can't transcribe, 2 text
    @State var text: String
    @State var shuffle = false
    let apply: (Int, Bool, String?, Bool) -> Void

    init(seconds: Int, played: Bool, transcript: String?, apply: @escaping (Int, Bool, String?, Bool) -> Void) {
        _seconds = State(initialValue: seconds)
        _played = State(initialValue: played)
        _mode = State(initialValue: transcript == nil ? 0 : (transcript!.isEmpty ? 1 : 2))
        _text = State(initialValue: transcript ?? "")
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            Form {
                Stepper("Length: \(seconds / 60):\(String(format: "%02d", seconds % 60))", value: $seconds, in: 1...600)
                Toggle("Played", isOn: $played)
                Picker("Under the waveform", selection: $mode) {
                    Text("View transcription").tag(0)
                    Text("Can't transcribe").tag(1)
                    Text("Transcript").tag(2)
                }
                if mode == 2 { TextField("Transcript", text: $text, axis: .vertical) }
                Toggle("New random waveform", isOn: $shuffle)
            }
            .navigationTitle("Voice message").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { apply(seconds, played, mode == 0 ? nil : (mode == 1 ? "" : text), shuffle); dismiss() }
                }
            }
        }
    }
}

struct StatusBarSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var sb: StatusBar
    let apply: (StatusBar) -> Void

    init(initial: StatusBar, apply: @escaping (StatusBar) -> Void) {
        _sb = State(initialValue: initial)
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Time") { TextField("Keep current time", text: $sb.time).keyboardType(.numbersAndPunctuation) }
                Section("Battery") {
                    HStack {
                        Slider(value: Binding(get: { Double(sb.battery) }, set: { sb.battery = Int($0) }), in: 1...100, step: 1)
                        Text("\(sb.battery)%").monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                    Toggle("Low Power Mode", isOn: $sb.lowPower)
                    Toggle("Charging", isOn: $sb.charging)
                }
                Section("Connectivity") {
                    Stepper("Signal: \(sb.signal) bar\(sb.signal == 1 ? "" : "s")", value: $sb.signal, in: 0...4)
                    Toggle("Wi-Fi", isOn: $sb.wifi)
                    Toggle("Silent (bell)", isOn: $sb.silent)
                }
            }
            .navigationTitle("Status bar").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Apply") { apply(sb); dismiss() } }
            }
        }
    }
}
