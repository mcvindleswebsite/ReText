import PhotosUI
import SwiftUI
import RetextEngine

@main
struct RetextApp: App {
    @StateObject private var store = Store()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

/// Surfaces use the DM screen's own near-black; violet appears only where Retext is acting on something.
enum Theme {
    static let bg = Color(hex: 0x0C1014)
    static let card = Color(hex: 0x13181D)
    static let raised = Color(hex: 0x1B2127)
    static let line = Color.white.opacity(0.08)
    static let text = Color(hex: 0xEEF0F5)
    static let secondary = Color(hex: 0xA3A9B8)
    static let muted = Color(hex: 0x7A8296)
    static let accent = Color(hex: 0x713CEE)   // sent-bubble violet, for selection only
    static let bubble = LinearGradient(colors: [Color(hex: 0x893BE1), Color(hex: 0x5D49F0)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

/// Primary action: off-white with dark text.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.bg)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Theme.text.opacity(configuration.isPressed ? 0.85 : 1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// The selection bracket: the one mark used wherever a block is picked.
struct SelectionBracket: Shape {
    var arm: CGFloat = 10
    func path(in r: CGRect) -> Path {
        var p = Path()
        for (c, dx, dy) in [(CGPoint(x: r.minX, y: r.minY), 1.0, 1.0), (CGPoint(x: r.maxX, y: r.minY), -1.0, 1.0),
                            (CGPoint(x: r.maxX, y: r.maxY), -1.0, -1.0), (CGPoint(x: r.minX, y: r.maxY), 1.0, -1.0)] {
            p.move(to: CGPoint(x: c.x + arm * dx, y: c.y)); p.addLine(to: c); p.addLine(to: CGPoint(x: c.x, y: c.y + arm * dy))
        }
        return p
    }
}

/// The "Rt" badge in the sent-bubble gradient.
struct Badge: View {
    var size: CGFloat = 28
    var body: some View {
        Text("Rt")
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Theme.bubble, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

/// Which tool the editor opens with, from a Home quick action.
enum Tool: String, CaseIterable, Identifiable {
    case remove = "Remove message", retype = "Retype message", removeLabel = "Remove label",
         newMessages = "New messages bar", reaction = "Reaction", statusBar = "Status bar",
         fillTop = "Fill top", export = "Export"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .remove: return "trash"
        case .retype: return "character.cursor.ibeam"
        case .removeLabel: return "tag.slash"
        case .newMessages: return "line.3.horizontal.decrease"
        case .reaction: return "face.smiling"
        case .statusBar: return "battery.75percent"
        case .fillTop: return "rectangle.topthird.inset.filled"
        case .export: return "square.and.arrow.up"
        }
    }
    var hint: String {
        switch self {
        case .remove: return "Tap a message to remove it"
        case .retype: return "Tap a message to retype it"
        case .removeLabel: return "Tap a timestamp or “Edited” label"
        case .newMessages: return "Tap the message the bar goes above"
        case .reaction: return "Tap one of their messages"
        default: return "Tap a block to select it"
        }
    }
}

struct OpenRequest: Identifiable, Hashable {
    let project: Project
    var tool: Tool?
    var id: String { project.id + (tool?.rawValue ?? "") }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @State private var tab = 0
    @State private var open: OpenRequest?
    @State private var pickerItem: PhotosPickerItem?
    @State private var pendingTool: Tool?
    @State private var showPicker = false
    @State private var importing = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            TabView(selection: $tab) {
                HomeView(open: $open, pick: { tool in pendingTool = tool; showPicker = true })
                    .tabItem { Label("Home", systemImage: "house.fill") }.tag(0)
                NewChatView(open: $open)
                    .tabItem { Label("New", systemImage: "square.and.pencil") }.tag(1)
                FilesView(open: $open)
                    .tabItem { Label("Files", systemImage: "folder.fill") }.tag(2)
            }
            if tab != 1 {
                Button { pendingTool = nil; showPicker = true } label: {
                    Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.bg)
                        .frame(width: 56, height: 56)
                        .background(Theme.text, in: Circle())
                        .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                }
                .accessibilityLabel("New edit")
                .padding(.trailing, 16).padding(.bottom, 64)
            }
        }
        .overlay { if importing { ImportingOverlay() } }
        .photosPicker(isPresented: $showPicker, selection: $pickerItem, matching: .screenshots)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            importing = true
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let p = await store.create(screenshot: data) {
                    open = OpenRequest(project: p, tool: pendingTool)
                }
                pickerItem = nil
                importing = false
            }
        }
        .fullScreenCover(item: $open) { req in EditorView(project: req.project, tool: req.tool, store: store) }
    }
}

struct ImportingOverlay: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            Text("Reading the screenshot").font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
