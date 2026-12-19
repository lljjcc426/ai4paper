import SwiftUI

struct ReaderView: View {
    let paper: Paper
    @Bindable var reader: ReaderState
    @Environment(Workspace.self) private var w
    @LocalState private var confirmAll = false
    @LocalState private var number = ""
    @FocusState private var focusSearch: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "doc.richtext").font(.system(size: 16)).foregroundStyle(.red.opacity(0.8))
                Text(paper.title).lineLimit(1).font(.system(size: 14, weight: .medium)).help(paper.title)
                if paper.isExample {
                    Text("示例").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.inkBlue)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(Color.inkBlue.opacity(0.095), in: Capsule())
                }
                Spacer(minLength: 0)
                if !paper.isExample {
                    IconButton(paper.starred ? "star.fill" : "star", "切换星标") { w.updatePaper(paper.id) { $0.starred.toggle() } }
                        .foregroundStyle(paper.starred ? Color.orange : Color.secondary)
                }
                Menu {
                    Button("添加到对话") { w.show(paper, attach: true) }.disabled(w.chat.attachments.contains(paper.id))
                    if !paper.isExample {
                        Divider()
                        PaperMenu(paper: paper)
                    }
                    Button("用预览打开") { NSWorkspace.shared.open([w.files.url(paper.id)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Preview.app"), configuration: .init()) }
                } label: { Image(systemName: "ellipsis").frame(width: 23, height: 26) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                IconButton("xmark", "收起原文", size: 12) { w.closeReader() }
            }.padding(.horizontal, 15).frame(height: 54)
            Color.hairline.frame(height: 1)
            controls
            if reader.searchOpen && !reader.bilingual { searchBar }
            if reader.bilingual && !paper.isExample { translateBar }
            Color.hairline.frame(height: 1)
            ZStack(alignment: .bottom) {
                if reader.bilingual {
                    BilingualPage(paper: paper, reader: reader).id(reader.page)
                } else {
                    PDFSurface(paper: paper, workspace: w, reader: reader)
                        .overlay {
                            if reader.clipping { ClipOverlay(paper: paper, reader: reader) }
                        }
                }
                if let quote = w.selection { quoteBar(quote).padding(.bottom, 17) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.sheet)
        .onChange(of: reader.bilingual) {
            w.selection = nil
            if reader.bilingual { reader.searchOpen = false; reader.matches = []; reader.clipping = false }
        }
        .onChange(of: reader.page) {
            number = ""
            if reader.bilingual { w.selection = nil }
            w.saveSoon()
        }
        .alert("翻译剩余全文？", isPresented: $confirmAll) {
            Button("取消", role: .cancel) {}
            Button("开始翻译") { w.translate(paper: paper, whole: true) }
        } message: {
            Text("将按页向 \(w.library.connection.label) 发送未翻译的段落，使用订阅额度或产生 API 费用。可随时停止，已完成的译文保存在本机。")
        }
    }

    private var controls: some View {
        HStack(spacing: 1) {
            IconButton("chevron.left", "上一页", size: 12) { reader.go(to: reader.page - 1) }.disabled(reader.page <= 1)
            TextField("", text: $number)
                .textFieldStyle(.plain).multilineTextAlignment(.center)
                .frame(width: 31, height: 23)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 5))
                .overlay { if number.isEmpty { Text("\(reader.page)").allowsHitTesting(false) } }
                .onSubmit {
                    if let page = Int(number) { reader.go(to: page) }
                    number = ""
                }.accessibilityLabel("跳转到页码")
            Text("/  \(reader.count)").foregroundStyle(.secondary).padding(.leading, 4).fixedSize()
            IconButton("chevron.right", "下一页", size: 12) { reader.go(to: reader.page + 1) }.disabled(reader.page >= reader.count)
            Divider().frame(height: 16).padding(.horizontal, 6)
            IconButton("minus", "缩小", size: 13) { reader.zoom(-1) }
            IconButton("plus", "放大", size: 13) { reader.zoom(1) }
            IconButton("arrow.left.and.right.square", "重置缩放  ⌘0", size: 14) { reader.zoom(0) }
            if !reader.bilingual {
                IconButton("magnifyingglass", "查找  ⌘F") { reader.searchOpen.toggle() }
                IconButton("viewfinder", "框选图表或公式") {
                    reader.view?.clearSelection()
                    w.selection = nil
                    reader.clipping.toggle()
                }.foregroundStyle(reader.clipping ? Color.inkBlue : Color.primary)
                    .background(reader.clipping ? Color.inkBlue.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
            }
            Spacer(minLength: 1)
            HStack(spacing: 1) {
                mode("原文", false)
                mode("双语", true)
            }.padding(3).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
        }.font(.system(size: 12.5).monospacedDigit()).padding(.horizontal, 12).frame(height: 46)
    }
    private func mode(_ label: String, _ dual: Bool) -> some View {
        let chosen = reader.bilingual == dual
        return Button { reader.bilingual = dual } label: {
            HStack(spacing: 5) {
                if dual { Image(systemName: "translate").font(.system(size: 12)) }
                Text(label).font(.system(size: 12.5, weight: .medium))
            }.foregroundStyle(chosen ? Color.inkBlue : Color.secondary)
                .padding(.horizontal, 12).frame(height: 25)
                .background {
                    if chosen { RoundedRectangle(cornerRadius: 7).fill(Color.sheet).shadow(color: .black.opacity(0.09), radius: 2, y: 1) }
                }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("在论文中查找", text: $reader.search).textFieldStyle(.plain).focused($focusSearch)
                .onSubmit { reader.find(reader.matches.isEmpty ? 0 : 1) }
                .onChange(of: reader.search) { reader.didSearch = false; reader.matches = []; reader.view?.highlightedSelections = nil }
                .onExitCommand { reader.searchOpen = false }
            if !reader.search.isEmpty {
                Text(reader.matches.isEmpty ? (reader.didSearch ? "没有匹配项" : "按回车查找") : "\(reader.match + 1) / \(reader.matches.count)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            IconButton("chevron.up", "上一个", size: 12) { reader.find(-1) }
            IconButton("chevron.down", "下一个", size: 12) { reader.find(1) }
            IconButton("xmark", "关闭查找", size: 12) { reader.searchOpen = false }
        }.padding(.horizontal, 16).padding(.bottom, 8)
            .task { await Task.yield(); focusSearch = true }
            .onDisappear { reader.view?.highlightedSelections = nil; reader.matches = []; reader.didSearch = false }
    }
    private var translateBar: some View {
        HStack(spacing: 10) {
            if w.translating != nil {
                ProgressView().controlSize(.small)
                if w.translating == paper.id {
                    Text(w.translationProgress).lineLimit(1)
                } else if let title = w.translating.flatMap(w.library.paper)?.title {
                    Text("正在翻译《" + title + "》").lineLimit(1).truncationMode(.middle).help(title)
                }
                Spacer()
                Button("停止") { w.translationTask?.cancel() }
            } else {
                Text(reader.pageTranslated && !reader.paragraphs.isEmpty ? "本页已翻译" : w.library.connection.label)
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if !reader.allTranslated {
                    Button("翻译全文…") { confirmAll = true }.buttonStyle(.link)
                }
                if !reader.pageTranslated {
                    Button("翻译本页") { w.translate(paper: paper) }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
        }.font(.system(size: 12)).padding(.horizontal, 18).padding(.bottom, 8)
    }

    private func quoteBar(_ q: Quote) -> some View {
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "circle.grid.2x2.fill").font(.system(size: 11))
                Text(q.location).font(.system(size: 12))
                Text(q.imageBox == nil ? "· \(q.text.count) 字符" : "· 图片").font(.system(size: 12))
            }.foregroundStyle(.secondary).padding(.horizontal, 6)
                .onDrag { w.dragProvider(for: q) }.help("拖到对话中")
            Button { w.addQuote(q) } label: {
                Label("引用到对话", systemImage: "quote.opening").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white).padding(.horizontal, 11).frame(height: 29)
                    .background(Color.inkBlue, in: Capsule())
            }.buttonStyle(.plain).help("引用到对话  ⌘J")
            IconButton("xmark", "取消选择", size: 10) {
                w.selection = nil
                reader.view?.clearSelection()
            }
        }.padding(.horizontal, 7).padding(.vertical, 6).background(.regularMaterial, in: Capsule())
            .overlay { Capsule().stroke(Color.hairline) }.shadow(color: .black.opacity(0.15), radius: 12, y: 3)
    }
}

struct BilingualPage: View {
    let paper: Paper
    let reader: ReaderState
    @Environment(Workspace.self) private var w
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if reader.paragraphs.contains(where: { PDFText.hasMissingGlyphs($0.original) }) {
                        Label("本页有符号无法准确提取。可切回原文，框选公式或图表提问。", systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if reader.paragraphs.isEmpty {
                        ContentUnavailableView("本页没有可提取的文字", systemImage: "doc.viewfinder",
                                               description: Text("请切回原文查看图片或扫描页。"))
                    }
                    ForEach(Array(reader.paragraphs.enumerated()), id: \.offset) { index, paragraph in
                        VStack(alignment: .leading, spacing: 11) {
                            let title = paragraph.original.count < 78 && !paragraph.original.hasSuffix(".")
                            SelectableParagraph(value: paragraph.original,
                                                font: NSFont(name: title ? "Georgia-Bold" : "Georgia", size: reader.textSize + (title ? 1 : 0))!,
                                                translation: false) { select($0, index: index) }
                            if let translation = paragraph.translation {
                                SelectableParagraph(value: translation, font: .systemFont(ofSize: reader.textSize - 1, weight: title ? .semibold : .regular),
                                                    translation: true) { select($0, index: index, translated: true) }
                            } else if w.translating == nil {
                                Button { w.translate(paper: paper, paragraph: index) } label: {
                                    Label("翻译本段", systemImage: "translate").font(.system(size: 12))
                                }.buttonStyle(.link)
                            }
                        }.id(index).contextMenu {
                            Button("引用本段原文") { select(paragraph.original, index: index); if let q = w.selection { w.addQuote(q) } }
                            if !paper.isExample {
                                Button("重新翻译本段") { w.translate(paper: paper, paragraph: index) }.disabled(w.translating != nil)
                            }
                        }
                    }
                    HStack {
                        Button("上一页") { reader.go(to: reader.page - 1) }.disabled(reader.page <= 1)
                        Spacer()
                        Text("第 \(reader.page) / \(reader.count) 页").foregroundStyle(.secondary)
                        Spacer()
                        Button("下一页") { reader.go(to: reader.page + 1) }.disabled(reader.page >= reader.count)
                    }.buttonStyle(.link).padding(.top, 5)
                }.frame(maxWidth: 750).padding(.horizontal, 33).padding(.top, 28).padding(.bottom, 78)
                    .frame(maxWidth: .infinity)
            }
            .task(id: reader.paragraphTarget) {
                if let index = reader.paragraphTarget {
                    scroll.scrollTo(index, anchor: .center)
                    reader.paragraphTarget = nil
                }
            }
        }
    }
    private func select(_ text: String, index: Int, translated: Bool = false) {
        guard !text.isEmpty else {
            if w.selection?.paragraph == index { w.selection = nil }
            return
        }
        w.selection = Quote(paperID: paper.id, title: paper.title, page: reader.page, endPage: reader.page,
                            text: text, paragraph: index, translated: translated)
    }
}

struct ClipOverlay: View {
    let paper: Paper
    let reader: ReaderState
    @Environment(Workspace.self) private var w
    @LocalState private var region = CGRect.zero
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.065)
            if !region.isEmpty {
                Rectangle().fill(Color.inkBlue.opacity(0.10)).strokeBorder(Color.inkBlue, lineWidth: 1.5)
                    .frame(width: region.width, height: region.height).offset(x: region.minX, y: region.minY)
            } else {
                HStack(spacing: 14) {
                    Text("拖动框选图表或公式")
                    Button("取消  Esc") { reader.clipping = false }.buttonStyle(.link).keyboardShortcut(.cancelAction)
                }.font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 15).padding(.vertical, 9).background(.regularMaterial, in: Capsule())
                    .frame(maxWidth: .infinity).padding(.top, 14)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover in if hover { NSCursor.crosshair.push() } else { NSCursor.pop() } }
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { value in
                region = CGRect(origin: value.startLocation, size: value.translation).standardized
            }
            .onEnded { _ in
                guard let view = reader.view, let document = view.document else { return }
                var rect = region
                if !view.isFlipped { rect.origin.y = view.bounds.height - region.maxY }
                guard let page = view.page(for: CGPoint(x: rect.midX, y: rect.midY), nearest: true) else { return }
                let box = view.convert(rect, to: page).intersection(page.bounds(for: .cropBox))
                region = .zero
                guard box.width > 5 && box.height > 5 else { return }
                let number = document.index(for: page) + 1
                let quote = Quote(paperID: paper.id, title: paper.title, page: number, endPage: number,
                                  text: "框选区域（见附图）", imageBox: box)
                reader.clipping = false
                w.addQuote(quote)
            })
    }
}
