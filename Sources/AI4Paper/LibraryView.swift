import SwiftUI
import PDFKit

struct Sidebar: View {
    @Environment(Workspace.self) private var w
    @LocalState private var removing: Conversation?
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    private var papers: [Paper] { w.library.papers.filter { !$0.archived } }
    private var recent: [Paper] { papers.filter { $0.opened != nil }.sorted { $0.opened! > $1.opened! } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                IconButton("sidebar.left", "收起侧栏  ⌘\\") { w.sidebar = false }.foregroundStyle(.secondary)
            }.padding(.trailing, 11).frame(height: 36)
            HStack(spacing: 8) {
                Mark(size: 30)
                Text("AI4Paper").font(.system(size: 20, weight: .bold, design: .rounded))
            }.padding(.horizontal, 18).padding(.vertical, 13)
            VStack(spacing: 3) {
                row("新对话", icon: "square.and.pencil", active: w.shelf == nil && !w.chat.hasContent,
                    trailing: "⌘ N") { w.newChat() }
                row("我的书库", icon: "books.vertical", active: w.shelf == .all, trailing: "\(papers.count)") { w.shelf = .all }
                row("星标论文", icon: "star", active: w.shelf == .starred) { w.shelf = .starred }
            }.padding(.horizontal, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    section("文件夹", add: true)
                    if w.library.folders.isEmpty {
                        Button { w.editing = .newFolder } label: {
                            Label("新建文件夹", systemImage: "folder.badge.plus")
                                .font(.system(size: 13)).foregroundStyle(.secondary)
                                .padding(.leading, 11).frame(maxWidth: .infinity, alignment: .leading).frame(height: 31)
                        }.buttonStyle(HoverButton())
                    }
                    ForEach(w.library.folders) { folder in
                        row(folder.name, icon: "folder", active: w.shelf == .folder(folder.id),
                            trailing: String(papers.filter { $0.folder == folder.id }.count)) { w.shelf = .folder(folder.id) }
                            .contextMenu {
                                Button("重命名") { w.editing = .folder(folder) }
                                Button("移除文件夹，保留论文") {
                                    for i in w.library.papers.indices where w.library.papers[i].folder == folder.id {
                                        w.library.papers[i].folder = nil
                                    }
                                    w.library.folders.removeAll { $0.id == folder.id }
                                    w.shelf = .all
                                    w.save()
                                }
                            }
                    }
                    if !recent.isEmpty {
                        section("最近阅读")
                        ForEach(recent.prefix(5)) { paper in
                            row(paper.title, icon: "doc.text", active: w.shelf == nil && w.opened?.id == paper.id && w.chat.messages.isEmpty, small: true) {
                                w.show(paper, attach: true, startNew: true)
                            }.contextMenu { PaperMenu(paper: paper) }
                        }
                    }
                    let threads = w.library.chats.filter { $0.hasContent }.sorted { $0.updated > $1.updated }
                    if !threads.isEmpty {
                        section("最近对话")
                        ForEach(threads) { item in
                            let fallback = item.attachments.first.flatMap(w.library.paper)?.title ?? "未发送的引用"
                            row(item.name ?? (item.messages.isEmpty ? String(item.draft.prefix(35)).ifEmpty(fallback) : item.title),
                                icon: w.replies[item.id] != nil ? "ellipsis.message" : "bubble.left",
                                active: w.chat.id == item.id && w.shelf == nil && (!item.messages.isEmpty || w.opened == nil), small: true) { w.activate(item.id) }
                                .contextMenu {
                                    Button("重命名") { w.editing = .chat(item) }
                                    Button("删除对话", role: .destructive) { removing = item }.disabled(w.replies[item.id] != nil)
                                }
                        }
                    }
                }.padding(.horizontal, 11).padding(.bottom, 10)
            }.scrollIndicators(.hidden)
            VStack(spacing: 3) {
                if w.library.papers.contains(where: \.archived) {
                    row("已归档", icon: "archivebox", active: w.shelf == .archived, small: true) { w.shelf = .archived }
                }
                row("阅读示例", icon: "book.pages", active: w.opened?.isExample == true && w.shelf == nil, small: true) {
                    w.show(.example, attach: true, startNew: true)
                }
                Divider().padding(.vertical, 6).padding(.horizontal, 8)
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
        .alert("删除这段对话？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { conversation in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { w.removeChat(conversation.id) }
        } message: { _ in Text("对话记录会被移除，书库中的论文和译文都将保留。") }
    }

    private func section(_ text: String, add: Bool = false) -> some View {
        HStack {
            Text(text).font(.system(size: 11.5, weight: .semibold))
            Spacer()
            if add { IconButton("plus", "新建文件夹", size: 12) { w.editing = .newFolder } }
        }.foregroundStyle(.secondary).padding(.leading, 11).padding(.trailing, 4).frame(height: 24).padding(.top, 16)
    }

    private func row(_ title: String, icon: String, active: Bool, trailing: String = "", small: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: small ? 13 : 15, weight: .regular)).frame(width: 18)
                    .symbolVariant(active ? .fill : .none)
                    .foregroundStyle(active ? Color.inkBlue : small ? Color.secondary : Color.inkBlue)
                Text(title).font(.system(size: small ? 13 : 14, weight: active ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 0)
                if !trailing.isEmpty {
                    Text(trailing).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 11).frame(height: small ? 33 : 37)
            .foregroundStyle(active ? Color.inkBlue : Color.primary)
            .background(active ? Color.inkBlue.opacity(0.125) : Color.clear, in: Capsule())
        }.buttonStyle(HoverButton(radius: 19)).help(title)
            .accessibilityAddTraits(active ? .isSelected : [])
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
    @AppStorage("libraryGrid") private var grid = false
    var title: String {
        switch shelf {
        case .all: return "我的书库"
        case .starred: return "星标论文"
        case .folder(let id): return w.library.folders.first { $0.id == id }?.name ?? "文件夹"
        case .archived: return "已归档"
        }
    }
    var filtered: [Paper] {
        w.library.papers.filter { paper in
            guard search.trimmed.isEmpty || [paper.title, paper.authors, paper.filename].joined(separator: " ").localizedCaseInsensitiveContains(search.trimmed) else { return false }
            if shelf == .archived { return paper.archived }
            if paper.archived { return false }
            switch shelf {
            case .starred: return paper.starred
            case .folder(let id): return paper.folder == id
            default: return true
            }
        }.sorted { a, b in
            switch sort {
            case "标题": return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case "文件名": return a.filename.localizedStandardCompare(b.filename) == .orderedAscending
            case "最近阅读": return (a.opened ?? .distantPast) > (b.opened ?? .distantPast)
            default: return a.added > b.added
            }
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            TopLine {
                IconButton("chevron.left", "返回对话") { w.shelf = nil }
                    .padding(3).glassPlate(Circle(), interactive: true)
                Text(title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                Spacer()
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索标题、作者或文件名", text: $search).textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                    }
                }.frame(width: 216).padding(.horizontal, 10).frame(height: 31)
                    .glassPlate()
                GlassAction(text: "导入 PDF", icon: "plus", prominent: true) { w.selectFiles(attach: false) }
            }
            HStack(spacing: 12) {
                Text("\(filtered.count) 篇论文").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Picker("排序", selection: $sort) {
                        ForEach(["最近添加", "最近阅读", "标题", "文件名"], id: \.self) { Text($0) }
                    }
                } label: { Label(sort, systemImage: "arrow.up.arrow.down") }.menuStyle(.borderlessButton).fixedSize()
                Picker("书库视图", selection: $grid) {
                    Image(systemName: "list.bullet").accessibilityLabel("列表视图").tag(false)
                    Image(systemName: "square.grid.2x2").accessibilityLabel("封面视图").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 82)
            }.padding(.horizontal, 25).padding(.bottom, 10).padding(.top, 3)
            if filtered.isEmpty {
                VStack(spacing: 14) {
                    Spacer()
                    Image(systemName: search.isEmpty ? "books.vertical" : "magnifyingglass")
                        .font(.system(size: 41, weight: .light)).foregroundStyle(Color.inkBlue)
                    Text(!search.isEmpty ? "没有匹配的论文" : shelf == .starred ? "还没有星标论文" : "这里还没有论文")
                        .font(.system(size: 21, weight: .semibold))
                    Text(!search.isEmpty ? "换个标题、作者或文件名试试" : shelf == .starred ? "在书库点亮星标，常读的论文就会出现在这里。" : "将 PDF 拖到这里，或从 Mac 选择文件。")
                        .foregroundStyle(.secondary)
                    if search.isEmpty && shelf != .starred {
                        GlassAction(text: "选择 PDF 文件", icon: "doc.badge.plus") { w.selectFiles(attach: false) }
                            .padding(.top, 5)
                    }
                    Spacer()
                    Spacer()
                }.frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(grid ? .adaptive(minimum: 198, maximum: 286) : .flexible(), spacing: 20)], spacing: grid ? 26 : 0) {
                        ForEach(filtered) { paper in
                            LibraryItem(paper: paper, grid: grid)
                        }
                    }.padding(.horizontal, 26).padding(.bottom, 32)
                }
            }
        }
        .background(Color.sheet)
        .onChange(of: shelf) { search = "" }
    }
}

struct PaperMenu: View {
    @Environment(Workspace.self) private var w
    let paper: Paper
    var body: some View {
        Button("打开论文") { w.show(paper, attach: true, startNew: true) }
        Button("添加到当前对话") { w.show(paper, attach: true) }
        Button(paper.starred ? "取消星标" : "添加星标") { w.updatePaper(paper.id) { $0.starred.toggle() } }
        Divider()
        Button("编辑题录…") { w.editing = .paper(paper) }
        Menu("移到文件夹") {
            Button("未分类") { w.updatePaper(paper.id) { $0.folder = nil } }
            ForEach(w.library.folders) { folder in
                Button(folder.name) { w.updatePaper(paper.id) { $0.folder = folder.id } }
            }
        }
        Button("在访达中显示副本") { NSWorkspace.shared.activateFileViewerSelecting([w.files.url(paper.id)]) }
        Button(paper.archived ? "移回书库" : "归档") { w.updatePaper(paper.id) { $0.archived.toggle() } }
    }
}

struct LibraryItem: View {
    @Environment(Workspace.self) private var w
    let paper: Paper
    let grid: Bool
    @LocalState private var thumb: NSImage?
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if grid {
                Button { open() } label: {
                    preview.frame(height: 199).padding(.vertical, 14).frame(maxWidth: .infinity)
                        .background(LinearGradient(colors: [Color.inkBlue.opacity(0.045),Color.rail], startPoint: .topLeading, endPoint: .bottomTrailing),
                                    in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain)
            }
            HStack(spacing: 12) {
                Button { open() } label: {
                    HStack(spacing: 17) {
                        if !grid { preview.frame(width: 50, height: 64) }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(paper.title).font(.system(size: 14, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                            if !grid { Text(paper.authors.ifEmpty(paper.filename)).lineLimit(1).foregroundStyle(.secondary) }
                            HStack(spacing: 8) {
                                if let folder = w.library.folders.first(where: { $0.id == paper.folder }) {
                                    Label(folder.name, systemImage: "folder").lineLimit(1).foregroundStyle(Color.inkBlue)
                                }
                                Text(paper.opened == nil ? "\(paper.pageCount) 页" : "读至 \(paper.page) / \(paper.pageCount) 页").lineLimit(1)
                                if !grid { Text(paper.added, style: .date) }
                            }.font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if !grid {
                    IconButton("plus.bubble", "添加到当前对话") { w.show(paper, attach: true) }
                    IconButton(paper.starred ? "star.fill" : "star", "切换星标") { w.updatePaper(paper.id) { $0.starred.toggle() } }
                        .foregroundStyle(paper.starred ? Color.orange : Color.secondary)
                }
                Menu { PaperMenu(paper: paper) } label: { Image(systemName: "ellipsis").frame(width: 22, height: 26) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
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
            if !grid { Divider().offset(y: 9) }
        }.padding(.horizontal, 7).padding(.vertical, 10)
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
    private func open() { w.show(paper, attach: true, startNew: true) }
}
