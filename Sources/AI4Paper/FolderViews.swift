import SwiftUI

struct FolderLine: View {
    @Environment(Workspace.self) private var w
    let row: Library.FolderRow
    @Binding var collapsed: Set<UUID>
    @LocalState private var targeted = false
    @LocalState private var hover = false

    var body: some View {
        let active = w.shelf == .folder(row.id)
        let count = w.library.papers.filter(Shelf.folder(row.id).contains).count
        HStack(spacing: 0) {
            if row.hasChildren {
                Button {
                    if collapsed.contains(row.id) { collapsed.remove(row.id) } else { collapsed.insert(row.id) }
                } label: {
                    Image(systemName: collapsed.contains(row.id) ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .medium)).frame(width: 19, height: 28)
                }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("展开或收起子文件夹")
            } else { Spacer().frame(width: 19) }
            Button { w.shelf = .folder(row.id) } label: {
                HStack(spacing: 7) {
                    Image(systemName: active || targeted ? "folder.fill" : "folder").foregroundStyle(Color.inkBlue)
                    Text(row.folder.name).lineLimit(1)
                    Spacer(minLength: 0)
                }.font(.system(size: 13, weight: active ? .semibold : .regular))
                    .frame(height: 31).contentShape(Rectangle())
            }.buttonStyle(.plain).help(row.path + " · 拖入论文即可添加")
            if active || hover {
                Menu { FolderActions(folder: row.folder) } label: {
                    Image(systemName: "ellipsis").frame(width: 27, height: 26)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("管理文件夹")
            } else {
                Text(String(count)).font(.caption).foregroundStyle(.secondary).frame(width: 27)
            }
        }
        .padding(.leading, CGFloat(min(row.depth, 5)) * 12).padding(.trailing, 3)
        .background(Color.inkBlue.opacity(active || targeted ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 9))
        .background(.primary.opacity(hover ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 9))
        .onHover { hover = $0 }
        .contextMenu { FolderActions(folder: row.folder) }
        .folderDrop(row.id, targeted: $targeted)
    }
}

extension View {
    func folderDrop(_ id: UUID, targeted: Binding<Bool>) -> some View {
        modifier(FolderDrop(id: id, targeted: targeted))
    }
}

private struct FolderDrop: ViewModifier {
    @Environment(Workspace.self) private var w
    let id: UUID
    @Binding var targeted: Bool
    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .overlay { if targeted { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.inkBlue, lineWidth: 1.5) } }
            .dropDestination(for: PaperDrag.self) { items, _ in
                let ids = Set(items.flatMap(\.ids))
                guard !ids.isEmpty else { return false }
                w.file(ids, in: id)
                return true
            } isTargeted: { targeted = $0 }
    }
}

struct FolderActions: View {
    @Environment(Workspace.self) private var w
    let folder: Folder
    var body: some View {
        Button("从书库添加论文…", systemImage: "books.vertical") { w.filing = folder }
        Button("新建子文件夹…", systemImage: "folder.badge.plus") { w.editing = .newFolder(parent: folder.id) }
        Button("重命名或移动…", systemImage: "pencil") { w.editing = .folder(folder) }
        Divider()
        Button("删除文件夹…", systemImage: "trash", role: .destructive) { w.libraryRemoval = .folder(folder) }
    }
}

struct FolderChip: View {
    @Environment(Workspace.self) private var w
    let folder: Folder
    @LocalState private var targeted = false
    var body: some View {
        Button { w.shelf = .folder(folder.id) } label: {
            HStack(spacing: 7) {
                Image(systemName: "folder.fill").foregroundStyle(Color.inkBlue.opacity(0.8))
                Text(folder.name).lineLimit(1).frame(maxWidth: 145, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                Text(String(w.library.papers.filter(Shelf.folder(folder.id).contains).count))
                    .foregroundStyle(.secondary).monospacedDigit()
            }.padding(.horizontal, 10).frame(height: 32)
                .background(targeted ? Color.inkBlue.opacity(0.12) : Color.rail, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(HoverButton(radius: 9)).contextMenu { FolderActions(folder: folder) }
            .help("打开「" + folder.name + "」或拖入论文")
            .folderDrop(folder.id, targeted: $targeted)
    }
}

struct FilingMenu: View {
    @Environment(Workspace.self) private var w
    let ids: Set<UUID>
    var body: some View {
        Menu {
            Button("新建文件夹…", systemImage: "folder.badge.plus") {
                w.editing = .newFolder(parent: w.shelf?.folderID, papers: ids)
            }
            if !w.library.folders.isEmpty {
                Divider()
                ForEach(w.library.folderRows()) { row in
                    let included = w.library.papers.filter { ids.contains($0.id) }.allSatisfy { $0.folderIDs.contains(row.id) }
                    Button {
                        w.file(ids, in: row.id)
                    } label: {
                        Label(row.path, systemImage: included ? "checkmark" : "folder")
                    }.disabled(included)
                }
            }
        } label: { Label("添加到文件夹", systemImage: "folder.badge.plus") }
    }
}

struct FolderPicker: View {
    @Environment(Workspace.self) private var w
    @Environment(\.dismiss) private var dismiss
    let folder: Folder
    @LocalState private var search = ""
    @LocalState private var selected = Set<UUID>()

    var body: some View {
        let items = w.library.papers.filter {
            $0.inLibrary && !$0.folderIDs.contains(folder.id) && $0.matches(search)
        }
        VStack(alignment: .leading, spacing: 14) {
            Text("添加到「\(folder.name)」").font(.title3.bold()).lineLimit(1)
            TextField("搜索标题、作者或文件名", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(items) { paper in
                        Button {
                            if selected.contains(paper.id) { selected.remove(paper.id) }
                            else { selected.insert(paper.id) }
                        } label: {
                            HStack(spacing: 11) {
                                Image(systemName: selected.contains(paper.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(paper.id) ? Color.inkBlue : .secondary)
                                Text(paper.title).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer()
                            }.padding(9)
                        }.buttonStyle(HoverButton())
                    }
                }
            }.overlay {
                if items.isEmpty { Text(search.isEmpty ? "没有可添加的论文" : "没有匹配的论文").foregroundStyle(.secondary) }
            }
            Divider()
            HStack {
                Text("不会影响其他文件夹").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加 \(selected.count) 篇") { w.file(selected, in: folder.id); dismiss() }
                    .disabled(selected.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.frame(width: 475, height: 396).padding(22)
    }
}

extension Paper {
    func matches(_ search: String) -> Bool {
        search.trimmed.isEmpty || [title, authors, filename].joined(separator: " ").localizedCaseInsensitiveContains(search.trimmed)
    }
}
