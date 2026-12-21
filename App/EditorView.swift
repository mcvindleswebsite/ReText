import Photos
import PhotosUI
import SwiftUI
import RetextEngine

@MainActor
final class EditorModel: ObservableObject {
    let project: Project
    @Published var image: UIImage?
    @Published var layout: RetextEngine.Layout?
    @Published var crops: [Int: UIImage] = [:]
    @Published var selected: Block?
    @Published var edits: [Edit]
    @Published var redoStack: [Edit] = []
    @Published var busy = false
    @Published var message: String?
    private var original: Bitmap?
    private var fillTop: Bitmap?
    private var engine: Engine?
    private let store: Store

    init(project: Project, store: Store) {
        self.project = project
        self.store = store
        edits = Store.edits(in: project.dir)
        original = Bitmap(url: project.dir.appendingPathComponent("original.png"))
        fillTop = Bitmap(url: project.dir.appendingPathComponent("filltop.png"))
        rerender()
    }

    var statusBar: StatusBar {
        for case .statusBar(let sb) in edits.reversed() { return sb }
        return engine.map { StatusBar.detect($0.image) } ?? StatusBar()
    }
    var hasFillTop: Bool { fillTop != nil }

    private func publish(_ e: Engine) {
        engine = e
        let L = e.layout
        layout = L
        guard let cg = e.image.cgImage() else { return }
        image = UIImage(cgImage: cg)
        var c: [Int: UIImage] = [:]
        for b in [L.header] + L.blocks {
            let pad = b.kind == .label ? L.px(8) : 0
            let x0 = b.kind == .header || b.kind == .profile ? 0 : max(0, b.left - pad)
            let x1 = b.kind == .header || b.kind == .profile ? L.width : min(L.width, b.right + pad)
            let rect = CGRect(x: x0, y: max(0, b.top - pad), width: x1 - x0, height: min(L.height, b.bottom + pad) - max(0, b.top - pad))
            if let crop = cg.cropping(to: rect) { c[b.top] = UIImage(cgImage: crop) }
        }
        crops = c
        if let s = selected { selected = ([L.header] + L.blocks).first { $0.top == s.top && $0.kind == s.kind } }
    }

    private func run(_ work: @escaping @Sendable () throws -> Engine, then: @escaping (Engine) -> Void) {
        busy = true
        Task.detached(priority: .userInitiated) {
            let result = Result { try work() }
            await MainActor.run {
                self.busy = false
                switch result {
                case .success(let e): then(e); self.publish(e); self.store.save(self.project, edits: self.edits, rendered: self.image)
                case .failure(let err): self.message = err.localizedDescription
                }
            }
        }
    }

    func rerender() {
        guard let original else { message = "Couldn't open this screenshot."; return }
        let edits = edits, ft = fillTop
        run({
            var e = Engine(image: original, fillTop: ft)
            for edit in edits { try e.apply(edit) }
            return e
        }, then: { _ in })
    }

    func apply(_ edit: Edit, keepRedo: Bool = false) {
        guard let engine else { return }
        selected = nil
        run({ var e = engine; try e.apply(edit); return e }, then: { _ in
            self.edits.append(edit)
            if !keepRedo { self.redoStack.removeAll() }
        })
    }

    func setStatusBar(_ sb: StatusBar) {
        edits.removeAll { if case .statusBar = $0 { return true }; return false }
        edits.append(.statusBar(sb))
        redoStack.removeAll()
        rerender()
    }

    func undo() {
        guard let last = edits.popLast() else { return }
        redoStack.append(last)
        selected = nil
        rerender()
    }

    func redo() {
        guard let e = redoStack.popLast() else { return }
        apply(e, keepRedo: true)
    }

    func setFillTop(_ data: Data) {
        guard let png = UIImage(data: data)?.normalizedPNG() else { return }
        try? png.write(to: project.dir.appendingPathComponent("filltop.png"))
        fillTop = Bitmap(pngData: png)
        rerender()
    }

    func select(at y: Int) {
        guard let L = layout else { return }
        selected = y < L.headerEnd ? L.header : L.block(at: y)
    }

    func setProfilePhoto(_ data: Data) {
        // downscale: the largest avatar is under 300px across
        guard let ui = UIImage(data: data) else { message = "Couldn't read that photo."; return }
        let side: CGFloat = 512
        let k = side / min(ui.size.width, ui.size.height)
        let size = CGSize(width: ui.size.width * k, height: ui.size.height * k)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let png = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in ui.draw(in: CGRect(origin: .zero, size: size)) }.pngData()
        if let png { apply(.profilePhoto(png)) }
    }

    func saveToPhotos() {
        guard let data = image?.pngData() else { return }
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
        guard let data = image?.pngData() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Retext.png")
        try? data.write(to: url)
        return url
    }
}

struct EditorView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m: EditorModel
    @State private var tool: Tool?
    @State private var showLayers = true
    @State private var retypeText = ""
    @State private var showRetype = false
    @State private var showReaction = false
    @State private var showStatus = false
    @State private var showFillPicker = false
    @State private var fillItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var showRename = false
    @State private var renameText = ""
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
            if let tool, m.selected == nil, [.remove, .retype, .removeLabel, .newMessages, .reaction].contains(tool) {
                Text(tool.hint).font(.footnote).foregroundStyle(Theme.secondary)
                    .padding(.vertical, 8).frame(maxWidth: .infinity)
                    .background(Theme.raised)
            }
            contextBar
            if showLayers { layers }
        }
        .background(Theme.bg.ignoresSafeArea())
        .overlay { if m.busy { ProgressView().controlSize(.large).padding(24).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        .alert(m.message ?? "", isPresented: Binding(get: { m.message != nil }, set: { if !$0 { m.message = nil } })) { Button("OK") {} }
        .sheet(isPresented: $showRetype) { retypeSheet.presentationDetents([.height(260)]) }
        .sheet(isPresented: $showReaction) { reactionSheet.presentationDetents([.height(330)]) }
        .sheet(isPresented: $showStatus) { StatusBarSheet(initial: m.statusBar) { m.setStatusBar($0) }.presentationDetents([.medium, .large]) }
        .photosPicker(isPresented: $showFillPicker, selection: $fillItem, matching: .screenshots)
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { if let d = try? await item.loadTransferable(type: Data.self) { m.setProfilePhoto(d) }; photoItem = nil }
        }
        .sheet(isPresented: $showRename) { renameSheet.presentationDetents([.height(220)]) }
        .onChange(of: fillItem) { _, item in
            guard let item else { return }
            Task { if let d = try? await item.loadTransferable(type: Data.self) { m.setFillTop(d) }; fillItem = nil }
        }
        .onAppear {
            switch tool {
            case .statusBar: showStatus = true; tool = nil
            case .fillTop: showFillPicker = true; tool = nil
            default: break
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 20) {
            Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
            Badge(size: 24)
            Spacer()
            Button { m.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(m.edits.isEmpty || m.busy).accessibilityLabel("Undo")
            Button { m.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(m.redoStack.isEmpty || m.busy).accessibilityLabel("Redo")
            Button { withAnimation { showLayers.toggle() } } label: { Image(systemName: "square.3.layers.3d") }
                .accessibilityLabel("Layers")
            exportMenu
        }
        .font(.system(size: 17, weight: .medium))
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var exportMenu: some View {
        Menu {
            Button { m.saveToPhotos() } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
            if let url = m.exportURL() { ShareLink(item: url) { Label("Share…", systemImage: "square.and.arrow.up") } }
        } label: {
            Text("Export").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.bg)
                .padding(.horizontal, 12).frame(height: 32)
                .background(Theme.text, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var canvas: some View {
        GeometryReader { geo in
            if let img = m.image {
                let fit = min(geo.size.width / img.size.width, geo.size.height / img.size.height)
                let size = CGSize(width: img.size.width * fit, height: img.size.height * fit)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: img).resizable().frame(width: size.width, height: size.height)
                    if let b = m.selected {
                        let k = fit
                        let x0 = b.isBubble ? CGFloat(b.left) : 0
                        let x1 = b.isBubble ? CGFloat(b.right) : img.size.width
                        ZStack {
                            Rectangle().fill(Theme.accent.opacity(0.08))
                            Rectangle().stroke(Theme.accent.opacity(0.5), lineWidth: 1 / scale)
                            SelectionBracket(arm: 10 / scale).stroke(Theme.accent, lineWidth: 2 / scale)
                        }
                        .frame(width: (x1 - x0) * k + 8, height: CGFloat(b.bottom - b.top) * k + 8)
                        .offset(x: x0 * k - 4, y: CGFloat(b.top) * k - 4)
                        .allowsHitTesting(false)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .onTapGesture { loc in tapped(y: Int(loc.y / fit)) }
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

    private func tapped(y: Int) {
        m.select(at: y)
        guard let b = m.selected, let t = tool else { return }
        switch t {
        case .remove where b.isBubble, .removeLabel where b.kind == .label: m.apply(.delete(top: b.top))
        case .retype where b.isBubble: retypeText = ""; showRetype = true
        case .newMessages: m.apply(.newMessages(aboveTop: b.top))
        case .reaction where b.kind == .received: showReaction = true
        default: break
        }
    }

    @ViewBuilder private var contextBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let b = m.selected, b.kind == .header || b.kind == .profile {
                    chip("Change photo", "person.crop.circle") { showPhotoPicker = true }
                    chip("Rename", "character.cursor.ibeam") { renameText = ""; showRename = true }
                    chip("Deselect", "xmark.circle") { m.selected = nil }
                } else if let b = m.selected {
                    chip(b.kind == .label ? "Remove label" : "Delete", "trash") { m.apply(.delete(top: b.top)) }
                    if b.isBubble {
                        chip("Retype", "character.cursor.ibeam") { retypeText = ""; showRetype = true }
                        chip("New messages above", "line.3.horizontal.decrease") { m.apply(.newMessages(aboveTop: b.top)) }
                    }
                    if b.kind == .received { chip(b.hasReaction ? "Change reaction" : "Reaction", "face.smiling") { showReaction = true } }
                    chip("Deselect", "xmark.circle") { m.selected = nil }
                } else {
                    chip("Status bar", "battery.75percent") { showStatus = true }
                    chip(m.hasFillTop ? "Replace fill top" : "Fill top", "rectangle.topthird.inset.filled") { showFillPicker = true }
                    chip("Save to Photos", "square.and.arrow.down") { m.saveToPhotos() }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .background(Theme.card)
        .overlay(alignment: .top) { Theme.line.frame(height: 1) }
        .disabled(m.busy)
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

    private var layers: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Layers").font(.footnote.weight(.medium)).foregroundStyle(Theme.secondary)
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
            ScrollView {
                LazyVStack(spacing: 2) {
                    if let L = m.layout {
                        ForEach([L.header] + L.blocks, id: \.top) { b in layerRow(b) }
                    }
                }
            }
        }
        .frame(height: 190)
        .background(Theme.bg)
    }

    private func layerRow(_ b: Block) -> some View {
        let selected = m.selected?.top == b.top && m.selected?.kind == b.kind
        return Button { m.selected = b } label: {
            HStack(spacing: 12) {
                Image(systemName: icon(b)).font(.system(size: 16)).frame(width: 20).foregroundStyle(Theme.muted)
                if let crop = m.crops[b.top] {
                    Image(uiImage: crop).resizable().scaledToFit().frame(height: 24).frame(maxWidth: 168, alignment: .leading)
                }
                Spacer()
                Text(name(b)).font(.caption).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(selected ? Theme.raised : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { if selected { SelectionBracket(arm: 6).stroke(Theme.accent, lineWidth: 1.5).padding(2) } }
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func icon(_ b: Block) -> String {
        switch b.kind {
        case .sent: return "arrow.up.right"
        case .received: return "arrow.down.left"
        case .label: return b.isNewMessages ? "line.3.horizontal.decrease" : "textformat.size"
        case .profile: return "person.crop.circle"
        case .header: return "lock"
        case .other: return "square.dashed"
        }
    }

    private func name(_ b: Block) -> String {
        switch b.kind {
        case .sent: return "Sent"
        case .received: return b.hasReaction ? "Received · reacted" : "Received"
        case .label: return b.isNewMessages ? "New messages" : b.isTimestamp ? "Timestamp" : "Label"
        case .profile: return "Profile"
        case .header: return "Header · locked"
        case .other: return "Other"
        }
    }

    private var renameSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                TextField("Username", text: $renameText)
                    .textInputAutocapitalization(.never)
                    .padding(12).background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text("Changes the name in the top bar and under the profile photo.")
                    .font(.caption).foregroundStyle(Theme.muted)
                Spacer()
            }
            .padding()
            .navigationTitle("Rename").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showRename = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { m.apply(.username(renameText)); showRename = false }
                        .disabled(renameText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var retypeSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                TextField("New message text", text: $retypeText, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(12).background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text("Drawn in SF Pro at the size of the original text. The right edge stays put for your messages.")
                    .font(.caption).foregroundStyle(Theme.muted)
                Spacer()
            }
            .padding()
            .navigationTitle("Retype message").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showRetype = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        if let b = m.selected { m.apply(.retype(top: b.top, text: retypeText)) }
                        showRetype = false
                    }.disabled(retypeText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    @State private var customEmoji = ""
    private var reactionSheet: some View {
        NavigationStack {
            VStack(spacing: 18) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 16) {
                    ForEach(["❤️", "😂", "😮", "😢", "😡", "👍", "🔥", "🙏", "😍", "💀", "😭", "👀"], id: \.self) { e in
                        Button { react(e) } label: { Text(e).font(.system(size: 34)) }
                    }
                }
                HStack {
                    TextField("Any emoji", text: $customEmoji)
                        .padding(12).background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Button("Use") { react(customEmoji) }.disabled(customEmoji.isEmpty)
                }
                if m.selected?.hasReaction == true {
                    Button(role: .destructive) { react(nil) } label: { Label("Remove my reaction", systemImage: "trash") }
                }
            }
            .padding()
            .navigationTitle("Reaction").navigationBarTitleDisplayMode(.inline)
        }
    }

    private func react(_ emoji: String?) {
        if let b = m.selected { m.apply(.reaction(top: b.top, emoji: emoji.map { String($0.prefix(1)) })) }
        showReaction = false
        customEmoji = ""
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
