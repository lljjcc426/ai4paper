import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
struct AI4PaperApp: App {
    #if DEBUG
    @LocalState private var workspace = Workspace(files: Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent("AI4Paper-Development")))
    #else
    @LocalState private var workspace = Workspace()
    #endif

    init() {
        // A second copy in another directory must not overwrite the running app’s library.
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }) {
            other.activate()
            exit(EXIT_SUCCESS)
        }
    }

    var body: some Scene {
        Window("AI4Paper", id: "workspace") {
            RootView()
                .environment(workspace)
                .frame(minWidth: 1000, minHeight: 620)
                .onOpenURL { url in workspace.importPDFs([url], attach: true) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in workspace.save() }
                .onDisappear { workspace.save() }
                .task { workspace.loginState = try? await Codex.login() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新对话") { workspace.newChat() }.keyboardShortcut("n")
                Button("打开 PDF…") { workspace.selectFiles() }.keyboardShortcut("o")
                Button("我的书库") { workspace.shelf = .all }.keyboardShortcut("l")
            }
            CommandGroup(replacing: .appSettings) {
                Button("模型设置…") { workspace.settings = true }.keyboardShortcut(",")
            }
            CommandMenu("阅读") {
                Button("显示或隐藏侧栏") { workspace.sidebar.toggle() }.keyboardShortcut("\\")
                Divider()
                Group {
                    Button("引用到对话") { if let q = workspace.selection { workspace.addQuote(q) } }
                        .keyboardShortcut("j").disabled(workspace.selection == nil)
                    Button("查找原文") {
                        workspace.reader.bilingual = false
                        workspace.reader.searchOpen = true
                    }.keyboardShortcut("f")
                    Button("PDF / AI 重排") { workspace.reader.bilingual.toggle() }.keyboardShortcut("b", modifiers: [.command,.shift])
                    Button("放大") { workspace.reader.zoom(1) }.keyboardShortcut("=")
                    Button("缩小") { workspace.reader.zoom(-1) }.keyboardShortcut("-")
                    Button("适合宽度") { workspace.reader.zoom(0) }.keyboardShortcut("0")
                }.disabled(workspace.opened == nil || workspace.shelf != nil)
            }
        }
    }
}

extension Color {
    static let inkBlue = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.55, green: 0.64, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.24, green: 0.32, blue: 0.83, alpha: 1)
    })
    static let sheet = Color(nsColor: .textBackgroundColor)
    static let rail = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua
            ? NSColor(white: 0.103, alpha: 1)
            : NSColor(srgbRed: 0.962, green: 0.966, blue: 0.979, alpha: 1)
    })
    static let hairline = Color.primary.opacity(0.095)
}

struct Mark: View {
    var size: CGFloat
    private static let image = NSImage(contentsOf: Assets.url("Mark.png")) ?? NSImage()
    var body: some View {
        Image(nsImage: Self.image).resizable().interpolation(.high).frame(width: size, height: size)
    }
}

struct HoverButton: ButtonStyle {
    var radius: CGFloat = 7
    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, radius: radius)
    }
    struct HoverBody: View {
        let configuration: ButtonStyle.Configuration
        let radius: CGFloat
        @LocalState private var over = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background(Color.primary.opacity(configuration.isPressed ? 0.105 : over && enabled ? 0.055 : 0),
                            in: RoundedRectangle(cornerRadius: radius))
                .onHover { over = $0 }
                .opacity(enabled ? 1 : 0.38)
        }
    }
}

struct IconButton: View {
    let icon: String
    let title: String
    var size: CGFloat = 14
    let action: () -> Void
    init(_ icon: String, _ title: String, size: CGFloat = 14, action: @escaping () -> Void) {
        self.icon = icon; self.title = title; self.size = size; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium)).frame(width: 28, height: 28)
        }.buttonStyle(HoverButton()).help(title).accessibilityLabel(title)
    }
}

struct ActionLabel: View {
    var text: String
    var icon: String
    var strong = false
    var body: some View {
        Label(text, systemImage: icon)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(strong ? Color.white : Color.primary)
            .padding(.horizontal, 13).frame(height: 33)
            .background(strong ? Color.inkBlue : Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct TopLine<Content: View>: View {
    @Environment(Workspace.self) private var w
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 10) {
            if !w.sidebar {
                IconButton("sidebar.left", "显示侧栏") { w.sidebar = true }.padding(.leading, 69)
            }
            content()
        }
        .padding(.horizontal, 17)
        .frame(height: 54)
        .background(Color.sheet)
        .overlay(alignment: .bottom) { Color.hairline.frame(height: 1) }
    }
}

struct RootView: View {
    @Environment(Workspace.self) private var workspace
    @AppStorage("conversationWidth") private var ratio = 0.415
    @LocalState private var dragStart: CGFloat?
    @LocalState private var hoverDivider = false
    @LocalState private var targeted = false

    var body: some View {
        @Bindable var w = workspace
        HStack(spacing: 0) {
            if w.sidebar {
                Sidebar().frame(width: 211)
                Color.hairline.frame(width: 1)
            }
            if let shelf = w.shelf { LibraryView(shelf: shelf) }
            else if let paper = w.opened {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    let chatWidth = min(width - 446, max(335, (width * ratio).rounded()))
                    HStack(spacing: 0) {
                        ChatView().frame(width: chatWidth)
                        Color.hairline.frame(width: 1)
                        ReaderView(paper: paper, reader: w.reader).id(ObjectIdentifier(w.reader))
                    }
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color.clear).frame(width: 7).contentShape(Rectangle())
                            .overlay { Color.inkBlue.opacity(hoverDivider || dragStart != nil ? 0.42 : 0).frame(width: 2) }
                            .onHover { inside in
                                hoverDivider = inside
                                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                            }
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
                                if dragStart == nil { dragStart = chatWidth }
                                ratio = max(335, min(width - 446, (dragStart ?? chatWidth) + value.translation.width)) / width
                            }.onEnded { _ in dragStart = nil })
                            .offset(x: chatWidth - 3)
                    }
                }
            } else { ChatView() }
        }
        .background(Color.sheet)
        .overlay(alignment: .top) {
            if let progress = w.importProgress {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(progress).lineLimit(1).truncationMode(.middle)
                }.padding(.horizontal, 17).padding(.vertical, 10).frame(maxWidth: 390)
                    .background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.09), radius: 7)
                    .padding(.top, 50)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            w.dropFiles(providers, attach: w.shelf == nil)
        }
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 18).strokeBorder(Color.inkBlue, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(6).allowsHitTesting(false)
            }
        }
        .tint(.inkBlue)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $w.settings) { ModelPanel().environment(workspace) }
        .sheet(item: $w.editing) { item in EditPanel(item: item).environment(workspace) }
        .alert("AI4Paper", isPresented: Binding(get: { w.error != nil }, set: { if !$0 { w.error = nil } })) {
            Button("知道了", role: .cancel) { w.error = nil }
        } message: { Text(w.error ?? "") }
    }
}

extension Workspace {
    func dropFiles(_ items: [NSItemProvider], attach: Bool) -> Bool {
        let providers = items.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !providers.isEmpty else { return false }
        Task {
            var urls: [URL] = []
            for item in providers {
                let url: URL? = await withCheckedContinuation { resume in
                    item.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                        resume.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                    }
                }
                if let url { urls.append(url) }
            }
            importPDFs(urls, attach: attach)
        }
        return true
    }

}

// Use the property wrapper explicitly. Standalone Swift 6.4 command line tools omit the SwiftUI macro plug-in.
typealias LocalState<Value> = SwiftUI.State<Value>
