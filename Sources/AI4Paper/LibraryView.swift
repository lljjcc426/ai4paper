import SwiftUI
import PDFKit

private struct ProjectDrag: Equatable {
    let source: UUID
    let target: UUID
    let after: Bool
    let distance: CGFloat
}

struct Sidebar: View {
    @Environment(Workspace.self) private var w
    @LocalState private var archived = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    private var papers: [Paper] { w.library.papers.filter(\.inLibrary) }
    @LocalState private var expanded: Set<UUID> = []
    @LocalState private var collapsed: Set<UUID> = []
    @LocalState private var query = ""
    private var search: String { query.trimmed }
    private var projects: [Paper] { w.library.projects }
    @LocalState private var centers: [UUID: CGFloat] = [:]
    @GestureState private var drag: ProjectDrag?

    private func projectDrag(_ source: UUID) -> some Gesture {
        func placement(_ value: DragGesture.Value) -> ProjectDrag? {
            let y = value.location.y
            guard let start = centers[source], abs(y - start) > 15,
                  let row = centers.min(by: { abs($0.value - y) < abs($1.value - y) }),
                  row.key != source, value.location.x > -12, value.location.x < 225 else { return nil }
            let after = abs(y - row.value) < 8 ? start < row.value : y > row.value
            return ProjectDrag(source: source, target: row.key, after: after, distance: value.translation.height)
        }
        return DragGesture(minimumDistance: 5, coordinateSpace: .named("projectList"))
            .updating($drag) { value, state, _ in state = placement(value) }
            .onEnded { value in
                guard let row = placement(value) else { return }
                withAnimation(reducedMotion ? nil : .snappy(duration: 0.2)) {
                    w.library.moveProject(source, to: row.target, after: row.after)
                }
                w.save()
            }
    }

    private var groups: [UUID?: [Conversation]] {
        let items = w.library.chats.filter {
            !$0.untouched && (archived ? $0.archived == true : $0.archived != true || !search.isEmpty)
        }.sorted {
            if ($0.pinned == true) != ($1.pinned == true) { return $0.pinned == true }
            return $0.updated > $1.updated
        }
        let available = Set(projects.map(\.id))
        return Dictionary(grouping: items) { $0.projectID.flatMap { available.contains($0) ? $0 : nil } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Mark(size: 25)
                Text("AI4Paper").font(.system(size: 17, weight: .bold, design: .rounded))
            }.padding(.horizontal, 17).padding(.top, 46).padding(.bottom, 11)
            VStack(spacing: 1) {
                row("新对话", icon: "square.and.pencil", active: w.shelf == nil && w.opened == nil && !w.chat.hasContent,
                    trailing: "⌘ N") { w.newChat() }
                row("我的书库", icon: "books.vertical", active: w.shelf == .all, trailing: "\(papers.count)") { w.shelf = .all }
                row("星标论文", icon: "star", active: w.shelf == .starred) { w.shelf = .starred }
            }.padding(.horizontal, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    section("文件夹", add: true)
                    if w.library.folders.isEmpty {
                        row("新建文件夹", icon: "folder.badge.plus", active: false, small: true) { w.editing = .newFolder() }
                    }
                    ForEach(w.library.folderRows(collapsed: collapsed)) { folder in
                        FolderLine(row: folder, collapsed: $collapsed)
                    }
                    row("未分类", icon: "tray", active: w.shelf == .unfiled,
                        trailing: String(papers.filter { $0.folder == nil }.count), small: true) { w.shelf = .unfiled }
                    HStack(spacing: 3) {
                        Text(archived ? "已归档会话" : "论文项目").font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                        IconButton(archived ? "arrow.uturn.backward" : "archivebox", archived ? "返回论文项目" : "已归档会话", size: 12) {
                            archived.toggle()
                            query = ""
                        }
                    }.foregroundStyle(.secondary).padding(.leading, 11).padding(.top, 10)
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索论文或对话", text: $query).textFieldStyle(.plain)
                            .onExitCommand { query = "" }
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除搜索")
                        }
                    }.font(.system(size: 12)).padding(.horizontal, 10).frame(height: 29)
                        .background(.primary.opacity(0.055), in: Capsule()).padding(.bottom, 4)
                    let groups = self.groups
                    ForEach(projects) { paper in
                        let all = groups[paper.id] ?? []
                        let entries = search.isEmpty || paper.title.localizedCaseInsensitiveContains(search)
                            ? all : all.filter { $0.matches(search) }
                        if !entries.isEmpty || (!archived && (search.isEmpty || paper.title.localizedCaseInsensitiveContains(search))) {
                            projectRow(paper, entries).zIndex(drag?.source == paper.id ? 1 : 0)
                        }
                    }
                    let general = (groups[nil] ?? []).filter { $0.matches(search) }
                    if !general.isEmpty {
                        section("其他对话")
                        ForEach(general) { item in thread(item) }
                    } else if archived && groups.isEmpty {
                        Text("暂无已归档会话").foregroundStyle(.secondary).padding(8)
                    } else if projects.isEmpty && search.isEmpty {
                        Text("添加论文后，在这里查看对话").font(.caption).foregroundStyle(.secondary).padding(8)
                    }
                }.padding(.horizontal, 11).padding(.bottom, 10)
                    .coordinateSpace(name: "projectList")
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.97), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            Divider().padding(.horizontal, 16).padding(.vertical, 6)
            VStack(spacing: 1) {
                if w.library.papers.contains(where: Shelf.archived.contains) {
                    row("已归档论文", icon: "archivebox", active: w.shelf == .archived, small: true) { w.shelf = .archived }
                }
                let trashed = w.library.papers.filter(Shelf.trash.contains).count
                row("回收站", icon: "trash", active: w.shelf == .trash,
                    trailing: trashed == 0 ? "" : String(trashed), small: true) { w.shelf = .trash }
                row("阅读示例", icon: "book.pages", active: w.opened?.isExample == true && w.shelf == nil, small: true) {
                    w.show(.example, attach: true, startNew: true)
                }
                Button { w.settings = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "gearshape").font(.system(size: 15))
                        Text("模型设置").font(.system(size: 13, weight: .medium))
                        Spacer()
                        if w.library.provider == .chatGPT, let state = w.loginState {
                            Circle().fill(state ? Color.green : Color.orange).frame(width: 7, height: 7)
                                .help(state ? "ChatGPT 已登录" : "尚未登录 ChatGPT")
                        }
                        Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
                    }.padding(.horizontal, 12).frame(height: 35)
                }.buttonStyle(HoverButton())
            }.padding(.horizontal, 11).padding(.bottom, 13)
        }
        .animation(reducedMotion ? nil : .snappy(duration: 0.2), value: w.shelf)
        .onChange(of: w.shelf) {
            var parent = w.shelf?.folderID
            while let id = parent {
                collapsed.remove(id)
                parent = w.library.folders.first(where: { $0.id == id })?.parent
            }
        }
        .onChange(of: w.chat.projectID, initial: true) {
            if let id = w.chat.projectID { expanded.insert(id) }
        }
        .onChange(of: w.chat.id, initial: true) {
            archived = w.chat.archived == true
            if let id = w.chat.projectID { expanded.insert(id) }
        }
    }

    private func projectRow(_ paper: Paper, _ threads: [Conversation]) -> some View {
        let open = expanded.contains(paper.id) || !search.isEmpty || archived
        let selected = w.chat.projectID == paper.id && w.shelf == nil
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Button {
                    withAnimation(reducedMotion ? nil : .snappy(duration: 0.2)) {
                        if open { expanded.remove(paper.id) } else { expanded.insert(paper.id) }
                    }
                } label: {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 19, height: 28)
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel((open ? "收起" : "展开") + paper.title)
                    .disabled(!search.isEmpty || threads.isEmpty || archived)
                Button {
                    expanded.insert(paper.id)
                    if archived, let first = threads.first { w.activate(first.id) }
                    else { w.show(paper, attach: true, startNew: true) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: paper.archived ? "archivebox" : "doc.text")
                        Text(paper.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        if !threads.isEmpty {
                            Text(String(threads.count)).font(.caption).foregroundStyle(.secondary)
                        }
                    }.font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color.inkBlue : .primary)
                        .frame(height: 29).padding(.horizontal, 3)
                }.buttonStyle(HoverButton()).help(paper.title + " · 拖动排序")
                    .highPriorityGesture(projectDrag(paper.id))
                IconButton("plus", "新建论文对话 · " + paper.title, size: 11) { w.newChat(in: paper) }
            }
            .overlay(alignment: drag?.after == true ? .bottom : .top) {
                if drag?.target == paper.id { Capsule().fill(Color.inkBlue).frame(height: 2) }
            }
            .background {
                if drag?.source == paper.id { RoundedRectangle(cornerRadius: 9).fill(.regularMaterial).shadow(radius: 3) }
            }
            .offset(y: drag?.source == paper.id ? drag?.distance ?? 0 : 0)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("projectList")).midY } action: { centers[paper.id] = $0 }
            .onDisappear { centers[paper.id] = nil }
            .contextMenu {
                PaperMenu(paper: paper)
                if w.library.projectOrder != nil {
                    Divider()
                    Button("恢复按添加时间排序") { w.library.projectOrder = nil; w.save() }
                }
            }
            if open && !threads.isEmpty {
                VStack(spacing: 1) {
                    ForEach(threads) { item in thread(item) }
                }.padding(.leading, 7)
                    .overlay(alignment: .leading) { Color.secondary.opacity(0.19).frame(width: 1) }
                    .padding(.leading, 10)
            }
        }
    }

    private func thread(_ item: Conversation) -> some View {
        let icon = w.replies[item.id] != nil ? "ellipsis.message" :
            item.archived == true ? "archivebox" : item.pinned == true ? "pin.fill" :
            item.branchedFrom != nil ? "arrow.triangle.branch" : "bubble.left"
        return row(item.threadName, icon: icon, active: w.chat.id == item.id && w.shelf == nil,
                   trailing: item.unread == true ? "●" : "", small: true) { w.activate(item.id) }
            .contextMenu { ConversationActions(item: item) }
    }

    private func section(_ text: String, add: Bool = false) -> some View {
        HStack {
            Text(text).font(.system(size: 11.5, weight: .semibold))
            Spacer()
            if add { IconButton("plus", "新建文件夹", size: 12) { w.editing = .newFolder() } }
        }.foregroundStyle(.secondary).padding(.leading, 11).padding(.trailing, 4).frame(height: 24).padding(.top, 16)
    }

    private func row(_ title: String, icon: String, active: Bool, trailing: String = "", small: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: small ? 13 : 15, weight: .regular)).frame(width: 18)
                    .symbolVariant(active ? .fill : .none)
                    .foregroundStyle(active ? Color.inkBlue : small ? Color.secondary : Color.primary)
                Text(title).font(.system(size: 13, weight: active ? .medium : .regular)).lineLimit(1)
                Spacer(minLength: 0)
                if !trailing.isEmpty {
                    Text(trailing).font(.system(size: 11, weight: .medium)).foregroundStyle(trailing == "●" ? Color.inkBlue : Color.secondary)
                }
            }
            .padding(.horizontal, 11).frame(height: small ? 30 : 33)
            .foregroundStyle(Color.primary)
            .background(active ? Color.inkBlue.opacity(0.135) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .animation(reducedMotion ? nil : .easeOut(duration: 0.16), value: active)
        }.buttonStyle(HoverButton(radius: 10)).help(title)
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct ConversationActions: View {
    let item: Conversation
    @Environment(Workspace.self) private var w
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(item.archived == true ? "取消归档" : "归档", systemImage: "archivebox") { w.archive(item) }
        Button(item.pinned == true ? "取消置顶" : "置顶", systemImage: "pin") {
            w.editChat(item.id) { $0.pinned = $0.pinned != true }
        }
        Button("重命名", systemImage: "pencil") { w.editing = .chat(item) }
        Button(item.unread == true ? "标记已读" : "标记未读", systemImage: "circle.fill") {
            w.editChat(item.id) { $0.unread = $0.unread != true }
        }
        Divider()
        Button("分叉", systemImage: "arrow.triangle.branch") { w.branch(item) }.disabled(item.messages.isEmpty)
        if w.chat.id != item.id && !item.messages.isEmpty {
            Button("引用到当前对话", systemImage: "at") { w.referenceChat(item.id) }
        }
        Button("在新窗口打开", systemImage: "macwindow.badge.plus") {
            w.editChat(item.id) { $0.unread = nil }
            openWindow(id: "conversation", value: item.id)
        }
        Divider()
        Button("删除对话", systemImage: "trash", role: .destructive) { w.removing = item }
            .disabled(w.replies[item.id] != nil)
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

struct LibraryView: View {
    let shelf: Shelf
    @Environment(Workspace.self) private var w
    @LocalState private var search = ""
    @LocalState private var sort = "最近添加"
    @LocalState private var selecting = false
    @LocalState private var selection = Set<UUID>()
    @AppStorage("libraryGrid") private var grid = false
    @FocusState private var searching: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var title: String {
        switch shelf {
        case .all: return "我的书库"
        case .starred: return "星标论文"
        case .unfiled: return "未分类"
        case .trash: return "回收站"
        case .folder(let id): return w.library.folders.first { $0.id == id }?.name ?? "文件夹"
        case .archived: return "已归档"
        }
    }
    var filtered: [Paper] {
        w.library.papers.filter { paper in
            shelf.contains(paper) && paper.matches(search)
        }.sorted { a, b in
            switch sort {
            case "标题": return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case "文件名": return a.filename.localizedStandardCompare(b.filename) == .orderedAscending
            case "最近阅读": return (a.opened ?? .distantPast) > (b.opened ?? .distantPast)
            default: return a.added > b.added
            }
        }
    }
    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("标题、作者或文件名", text: $search)
                .textFieldStyle(.plain).focused($searching).accessibilityLabel("搜索书库")
                .onExitCommand {
                    if search.isEmpty { searching = false } else { search = "" }
                }
            if !search.isEmpty {
                Button { search = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 11).frame(minWidth: 157, idealWidth: 190, maxWidth: searching ? 266 : 207)
        .frame(height: 34).glassPlate()
        .overlay { Capsule().strokeBorder(searching ? Color.accentColor.opacity(0.58) : .clear, lineWidth: 2)
            .allowsHitTesting(false) }
        .animation(reduced ? nil : .snappy(duration: 0.23), value: searching)
        .onChange(of: w.focusLibrarySearch) { searching = true }
    }

    var body: some View {
        let papers = filtered
        VStack(spacing: 0) {
            TopLine {
                IconButton("chevron.left", "返回对话") { w.shelf = nil }
                    .padding(3).glassPlate(Circle(), interactive: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text("\(papers.count) 篇论文").font(.caption).foregroundStyle(.secondary)
                        .monospacedDigit().contentTransition(.numericText())
                }.frame(minWidth: 62, alignment: .leading)
                Spacer(minLength: 0)
                Menu {
                    Picker("排序", selection: $sort) {
                        ForEach(["最近添加", "最近阅读", "标题", "文件名"], id: \.self) { Text($0) }
                    }
                } label: {
                    Label(sort, systemImage: "arrow.up.arrow.down").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                }.menuStyle(.borderlessButton).fixedSize()
                    .padding(.horizontal, 10).frame(height: 34).glassPlate().help("排序")
                GlassSegments(items: [.init("列表视图", symbol: "list.bullet"), .init("封面视图", symbol: "square.grid.2x2")],
                              index: grid ? 1 : 0, width: 35) { grid = $0 == 1 }
                searchBar
                if shelf != .trash {
                    GlassAction(text: w.choosingPDF ? "选择中…" : "导入 PDF", icon: "plus", prominent: true) {
                        w.selectFiles(attach: false)
                    }.fixedSize().disabled(w.choosingPDF)
                }
            }
            Divider().opacity(0.6)
            organizationBar(papers)
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 5)
            if papers.isEmpty {
                VStack(spacing: 14) {
                    Spacer()
                    Image(systemName: !search.isEmpty ? "magnifyingglass" : shelf == .trash ? "trash" : shelf.folderID == nil ? "books.vertical" : "folder")
                        .font(.system(size: 41, weight: .light)).foregroundStyle(Color.inkBlue)
                    Text(!search.isEmpty ? "没有匹配的论文" : emptyTitle)
                        .font(.system(size: 21, weight: .semibold))
                    if !search.isEmpty {
                        Text("换个标题、作者或文件名试试").foregroundStyle(.secondary)
                    } else if let folder = currentFolder {
                        Text("从现有书库挑选论文，或将 PDF 拖到这里。").foregroundStyle(.secondary)
                        GlassAction(text: "从书库添加", icon: "books.vertical", prominent: true) { w.filing = folder }
                    } else if shelf == .all {
                        Text("将 PDF 拖到这里，或从 Mac 选择文件。").foregroundStyle(.secondary)
                        GlassAction(text: "选择 PDF 文件", icon: "doc.badge.plus") { w.selectFiles(attach: false) }
                    }
                    Spacer()
                    Spacer()
                }.frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(grid ? .adaptive(minimum: 198, maximum: 286) : .flexible(), spacing: 20)], spacing: grid ? 26 : 0) {
                        ForEach(papers) { paper in
                            LibraryItem(paper: paper, grid: grid, selecting: selecting, selected: $selection)
                        }
                    }.padding(.horizontal, 18).padding(.top, grid ? 12 : 3).padding(.bottom, 24)
                        .animation(reduced ? nil : .snappy(duration: 0.28), value: grid)
                }
            }
        }
        .background(Color.sheet)
        .onChange(of: shelf) { search = ""; selecting = false; selection.removeAll() }
        .onChange(of: papers.map(\.id)) { _, visible in
            selection.formIntersection(visible)
            if visible.isEmpty { selecting = false }
        }
        .onChange(of: selecting) { if !selecting { selection.removeAll() } }
    }

    private var currentFolder: Folder? { w.library.folders.first { $0.id == shelf.folderID } }

    private var emptyTitle: String {
        switch shelf {
        case .trash: return "回收站为空"
        case .starred: return "还没有星标论文"
        case .unfiled: return "没有未分类的论文"
        case .archived: return "没有已归档的论文"
        default: return "这里还没有论文"
        }
    }

    @ViewBuilder private func organizationBar(_ papers: [Paper]) -> some View {
        HStack(spacing: 12) {
            if selecting {
                let all = selection.count == papers.count
                Button(all ? "取消全选" : "全选") {
                    selection = all ? [] : Set(papers.map(\.id))
                }
                Text("已选 \(selection.count) 篇").foregroundStyle(.secondary).monospacedDigit()
                Divider().frame(height: 17)
                Group {
                    if shelf == .trash {
                        Button("恢复", systemImage: "arrow.uturn.backward") { w.editPapers(selection) { $0.trashedAt = nil } }
                        Button("彻底移除", systemImage: "trash", role: .destructive) { w.libraryRemoval = .purge(selection) }
                    } else {
                        FilingMenu(ids: selection).menuStyle(.borderlessButton).fixedSize()
                        if let folder = currentFolder {
                            Button("移出文件夹", systemImage: "folder.badge.minus") {
                                w.editPapers(selection) { $0.folderIDs.removeAll { $0 == folder.id } }
                            }
                        }
                        Button("删除", systemImage: "trash", role: .destructive) { w.libraryRemoval = .trash(selection) }
                            .tint(.red)
                    }
                }.disabled(selection.isEmpty)
                Spacer(minLength: 0)
            } else if shelf == .trash {
                Text("恢复后论文会回到原来的位置，彻底移除后无法在应用内恢复。").foregroundStyle(.secondary)
                Spacer()
                if !papers.isEmpty && search.isEmpty {
                    Button("清空回收站…", role: .destructive) { w.libraryRemoval = .purge(Set(papers.map(\.id))) }
                }
            } else {
                if let folder = currentFolder {
                    Button("从书库添加", systemImage: "books.vertical") { w.filing = folder }
                    Menu { FolderActions(folder: folder) } label: { Label("管理", systemImage: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize()
                }
                Button(currentFolder == nil ? "新建文件夹" : "新建子文件夹", systemImage: "folder.badge.plus") {
                    w.editing = .newFolder(parent: shelf.folderID)
                }
                if shelf == .all || currentFolder != nil {
                    Divider().frame(height: 19)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            if shelf == .all {
                                Button { w.shelf = .unfiled } label: {
                                    Label("未分类 \(w.library.papers.filter(Shelf.unfiled.contains).count)", systemImage: "tray")
                                        .padding(.horizontal, 10).frame(height: 32)
                                        .background(Color.rail, in: RoundedRectangle(cornerRadius: 9))
                                }.buttonStyle(HoverButton(radius: 9))
                            }
                            ForEach(w.library.folders.filter { $0.parent == shelf.folderID }) { folder in
                                FolderChip(folder: folder)
                            }
                            if w.library.folders.isEmpty {
                                Text("新建后，可拖入论文或多选整理").font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(height: 34)
                }
                Spacer(minLength: 0)
            }
            if selecting || !papers.isEmpty {
                Button(selecting ? "完成" : "多选整理", systemImage: selecting ? "checkmark" : "checkmark.circle") {
                    selecting.toggle()
                }
            }
        }.buttonStyle(.borderless).frame(height: 34)
    }
}

struct PaperMenu: View {
    @Environment(Workspace.self) private var w
    let paper: Paper
    var body: some View {
        if paper.trashedAt != nil {
            Button("恢复论文", systemImage: "arrow.uturn.backward") { w.updatePaper(paper.id) { $0.trashedAt = nil } }
            Button("彻底移除…", systemImage: "trash", role: .destructive) { w.libraryRemoval = .purge([paper.id]) }
        } else {
            Button("新建论文对话", systemImage: "plus.bubble") { w.newChat(in: paper) }
            Button("打开论文", systemImage: "doc.richtext") { w.show(paper, attach: true, startNew: true) }
            Button("添加到当前对话") { w.show(paper, attach: true) }
            Button(paper.starred ? "取消星标" : "添加星标", systemImage: "star") { w.updatePaper(paper.id) { $0.starred.toggle() } }
            Divider()
            FilingMenu(ids: [paper.id])
            if let id = w.shelf?.folderID, paper.folderIDs.contains(id) {
                Button("移出当前文件夹", systemImage: "folder.badge.minus") {
                    w.updatePaper(paper.id) { $0.folderIDs.removeAll { $0 == id } }
                }
            }
            if !w.library.folders.isEmpty {
                Menu("移到单个文件夹") {
                    Button("未分类") { w.updatePaper(paper.id) { $0.folderIDs = [] } }
                    ForEach(w.library.folderRows()) { row in
                        Button(row.path) { w.updatePaper(paper.id) { $0.folderIDs = [row.id]; $0.archived = false } }
                    }
                }
            }
            Button("编辑题录…", systemImage: "pencil") { w.editing = .paper(paper) }
            Button("在访达中显示副本") { NSWorkspace.shared.activateFileViewerSelecting([w.files.url(paper.id)]) }
            Divider()
            Button(paper.archived ? "移回书库" : "归档", systemImage: "archivebox") { w.updatePaper(paper.id) { $0.archived.toggle() } }
            Button("删除论文…", systemImage: "trash", role: .destructive) { w.libraryRemoval = .trash([paper.id]) }
        }
    }
}

struct LibraryItem: View {
    @Environment(Workspace.self) private var w
    let paper: Paper
    let grid: Bool
    let selecting: Bool
    @Binding var selected: Set<UUID>
    private var chosen: Bool { selected.contains(paper.id) }
    @LocalState private var thumb: NSImage?
    @LocalState private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if grid {
                Button { open() } label: {
                    preview.frame(height: 193).scaleEffect(hover && !reduced ? 1.03 : 1).padding(.vertical, 14).frame(maxWidth: .infinity)
                        .background(LinearGradient(colors: [Color.inkBlue.opacity(0.045),Color.rail], startPoint: .topLeading, endPoint: .bottomTrailing),
                                    in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain).disabled(!selecting && paper.trashedAt != nil)
            }
            HStack(spacing: 12) {
                if selecting && !grid { selectButton }
                Button { open() } label: {
                    HStack(spacing: 17) {
                        if !grid { preview.frame(width: 50, height: 64) }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(paper.title).font(.system(size: 14, weight: .semibold))
                                .lineLimit(2, reservesSpace: grid).multilineTextAlignment(.leading)
                            if !grid { Text(paper.authors.ifEmpty(paper.filename)).lineLimit(1).foregroundStyle(.secondary) }
                            HStack(spacing: 8) {
                                if let folder = w.library.folders.first(where: { $0.id == paper.folder }) {
                                    let extra = paper.folderIDs.count - 1
                                    Label(folder.name + (extra == 0 ? "" : " +\(extra)"), systemImage: "folder")
                                        .lineLimit(1).foregroundStyle(Color.inkBlue)
                                        .help(w.library.folderRows().filter { paper.folderIDs.contains($0.id) }.map(\.path).joined(separator: "\n"))
                                }
                                Text(paper.opened == nil ? "\(paper.pageCount) 页" : "读至 \(paper.page) / \(paper.pageCount) 页").lineLimit(1)
                                if !grid { Text(paper.added, style: .date) }
                            }.font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!selecting && paper.trashedAt != nil).help(paper.title)
                if !grid && paper.trashedAt == nil && !selecting {
                    IconButton("trash", "删除论文", size: 13) { w.libraryRemoval = .trash([paper.id]) }
                        .foregroundStyle(.secondary)
                    IconButton("plus.bubble", "添加到当前对话") { w.show(paper, attach: true) }
                    IconButton(paper.starred ? "star.fill" : "star", "切换星标") { w.updatePaper(paper.id) { $0.starred.toggle() } }
                        .foregroundStyle(paper.starred ? Color.orange : Color.secondary)
                }
                if !selecting {
                    Menu { PaperMenu(paper: paper) } label: {
                        Image(systemName: "ellipsis").frame(width: 26, height: 28).accessibilityLabel("论文操作")
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
            if selecting {
                if grid { Text(chosen ? "已选择" : "点击选择").font(.caption).foregroundStyle(.secondary) }
            } else if paper.trashedAt != nil {
                Button("恢复论文", systemImage: "arrow.uturn.backward") { w.updatePaper(paper.id) { $0.trashedAt = nil } }
                    .buttonStyle(.borderless).padding(.leading, grid ? 0 : 67)
            } else {
                HStack(spacing: grid ? 3 : 12) {
                    edition("PDF", "doc.richtext", style: nil, saved: true)
                    edition(w.layoutProgress[paper.id] != nil ? "重排中" : "AI 重排", "wand.and.stars",
                            style: .original, saved: paper.reflow != nil)
                    edition("AI 翻译", "translate", style: .parallel, saved: (paper.reflow?.translated ?? 0) > 0)
                    if !grid, let summary = paper.reflow, summary.translated > 0 || w.translating == paper.id {
                        Label(summary.complete ? "已译全文" : "已译 \(summary.translated) / \(summary.total) 段",
                              systemImage: summary.complete ? "checkmark.circle" : "circle.dashed")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.padding(.leading, grid ? 0 : 67)
            }
        }.padding(.horizontal, 9).padding(.vertical, 10)
            .background(chosen ? Color.inkBlue.opacity(0.07) : hover && !grid ? Color.primary.opacity(0.045) : .clear,
                        in: RoundedRectangle(cornerRadius: 13))
            .overlay { if chosen { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.inkBlue, lineWidth: 1.5).allowsHitTesting(false) } }
            .overlay(alignment: .topLeading) { if selecting && grid { selectButton.padding(13) } }
            .overlay(alignment: .topTrailing) {
                if grid && hover && !selecting && paper.trashedAt == nil {
                    IconButton("trash", "删除论文", size: 13) { w.libraryRemoval = .trash([paper.id]) }
                        .background(Color.sheet, in: Circle()).padding(14)
                }
            }
            .draggable(PaperDrag(ids: paper.trashedAt != nil ? [] : chosen ? selected : [paper.id])) {
                Label(chosen && selected.count > 1 ? "\(selected.count) 篇论文" : paper.title, systemImage: "doc.richtext")
                    .lineLimit(1).padding(10).frame(maxWidth: 240).background(Color.sheet, in: RoundedRectangle(cornerRadius: 10))
            }
            .onHover { hover = $0 }
            .animation(reduced ? nil : .easeOut(duration: 0.16), value: hover)
            .overlay(alignment: .bottom) {
                if !grid && !hover { Divider().padding(.leading, 75).opacity(0.6) }
            }
            .contextMenu { PaperMenu(paper: paper) }
            .task(id: paper.id) {
                let url = w.files.url(paper.id)
                thumb = await Task.detached(priority: .utility) {
                    PDFDocument(url: url)?.page(at: 0)?.thumbnail(of: CGSize(width: 324, height: 420), for: .cropBox)
                }.value
            }
    }

    private func edition(_ title: String, _ icon: String, style: ArticleStyle?, saved: Bool) -> some View {
        Button {
            w.openEdition(paper, style: style)
            if style == .parallel { w.reader.requestTranslation = true }
        } label: {
            HStack(spacing: 4) {
                if !grid || title == "PDF" { Image(systemName: icon) }
                Text(title)
            }.font(.system(size: 11.5, weight: .medium)).fixedSize()
                .padding(.horizontal, grid ? 5 : 7).frame(height: 23)
                .foregroundStyle(saved ? Color.inkBlue : Color.secondary)
                .background((saved ? Color.inkBlue : Color.primary).opacity(saved ? 0.075 : 0.045), in: Capsule())
        }.buttonStyle(HoverButton(radius: 12)).help(saved ? "打开已保存的" + title : "生成" + title)
    }
    private var preview: some View {
        Group {
            if let thumb { Image(nsImage: thumb).resizable().scaledToFit().shadow(color: .black.opacity(0.16), radius: 3, y: 1) }
            else { Image(systemName: "doc.text").foregroundStyle(.secondary) }
        }
    }
    private var selectButton: some View {
        Button { open() } label: {
            Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.system(size: 19))
                .foregroundStyle(chosen ? Color.inkBlue : .secondary).background(Color.sheet, in: Circle()).frame(width: 25,height: 25)
        }.buttonStyle(.plain).accessibilityLabel(chosen ? "取消选择" : "选择论文")
    }

    private func open() {
        if selecting {
            if chosen { selected.remove(paper.id) } else { selected.insert(paper.id) }
        } else if paper.trashedAt == nil { w.show(paper, attach: true, startNew: true) }
    }
}
