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

enum Theme {
    static let bg = Color(red: 0.055, green: 0.059, blue: 0.071)
    static let card = Color(red: 0.102, green: 0.110, blue: 0.125)
    static let line = Color.white.opacity(0.08)
    static let accent = Color(red: 0.443, green: 0.235, blue: 0.933)
    static let bubble = LinearGradient(colors: [Color(red: 0.537, green: 0.231, blue: 0.882),
                                                Color(red: 0.365, green: 0.286, blue: 0.941)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// The "Rt" badge in the sent-bubble gradient.
struct Badge: View {
    var size: CGFloat = 30
    var body: some View {
        Text("Rt")
            .font(.system(size: size * 0.46, weight: .heavy, design: .rounded))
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

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            TabView(selection: $tab) {
                HomeView(open: $open, pick: { tool in pendingTool = tool; showPicker = true })
                    .tabItem { Label("Home", systemImage: "house.fill") }.tag(0)
                FilesView(open: $open)
                    .tabItem { Label("Files", systemImage: "folder.fill") }.tag(1)
            }
            Button { pendingTool = nil; showPicker = true } label: {
                Image(systemName: "plus").font(.title2.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .background(Theme.bubble, in: Circle())
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
            }
            .accessibilityLabel("New edit")
            .padding(.trailing, 20).padding(.bottom, 64)
        }
        .photosPicker(isPresented: $showPicker, selection: $pickerItem, matching: .screenshots)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let p = store.create(from: data) {
                    open = OpenRequest(project: p, tool: pendingTool)
                }
                pickerItem = nil
            }
        }
        .fullScreenCover(item: $open) { req in EditorView(project: req.project, tool: req.tool, store: store) }
    }
}
