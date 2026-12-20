import SwiftUI
import WebKit

struct ReaderView: View {
    let paper: Paper
    @Bindable var reader: ReaderState
    @Environment(Workspace.self) private var w
    @LocalState private var confirmRebuild = false
    @LocalState private var confirmVisuals = false
    @LocalState private var confirmAll = false
    @LocalState private var appearance = false
    @LocalState private var number = ""
    @FocusState private var focusSearch: Bool
    @Namespace private var modeLens
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "doc.richtext").font(.system(size: 15)).foregroundStyle(.secondary)
                Text(paper.title).lineLimit(1).font(.system(size: 14, weight: .medium)).help(paper.title)
                if paper.isExample {
                    Text("示例").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.inkBlue)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(Color.inkBlue.opacity(0.095), in: Capsule())
                }
                Spacer(minLength: 0)
                if reader.bilingual {
                    Text("\(reader.page) / \(reader.count)").monospacedDigit().font(.caption)
                        .foregroundStyle(.secondary).fixedSize().accessibilityLabel("第 \(reader.page) 页，共 \(reader.count) 页")
                }
                HStack(spacing: 3) {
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
                }.padding(.horizontal, 5).padding(.vertical, 2).glassPlate()
            }.padding(.horizontal, 16).frame(height: 50)
            HStack(spacing: 7) {
                modePicker
                Spacer(minLength: 0)
                if reader.bilingual {
                    ViewThatFits(in: .horizontal) {
                        articleTools(.full)
                        articleTools(.menus)
                        articleTools(.icons)
                    }
                } else { controls }
            }.glassControls().frame(height: 34).padding(.horizontal, 13).padding(.bottom, 10)
            if reader.bilingual && w.translating == paper.id {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text(w.translationProgress).font(.system(size: 12))
                    Spacer()
                    Button("停止翻译") { w.translationTask?.cancel() }.buttonStyle(.link)
                }.padding(.horizontal, 16).padding(.bottom, 8)
            } else if !reader.bilingual && reader.searchOpen { searchBar }
            Color.hairline.frame(height: 1)
            ZStack(alignment: .bottom) {
                if reader.bilingual {
                    if reader.layoutReady {
                        ArticleView(paper: paper, workspace: w, reader: reader)
                    } else {
                        let done = w.layoutProgress[paper.id] ?? 0
                        VStack(spacing: 14) {
                            Image(systemName: "wand.and.stars").font(.system(size: 26)).foregroundStyle(Color.inkBlue)
                            Text("正在重排全文").font(.headline)
                            ProgressView(value: Double(done), total: Double(paper.pageCount)).frame(width: 180)
                            Text("本机识别图文与段落  \(done) / \(paper.pageCount)").font(.callout).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    PDFSurface(paper: paper, workspace: w, reader: reader)
                        .overlay {
                            if reader.clipping { ClipOverlay(paper: paper, reader: reader) }
                        }
                }
                if let quote = w.selection {
                    quoteBar(quote).padding(.bottom, 17)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.91, anchor: .bottom).combined(with: .opacity))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: w.selection != nil)
        }
        .background(Color.sheet)
        .onChange(of: reader.bilingual, initial: true) {
            w.selection = nil
            if reader.bilingual {
                reader.searchOpen = false
                reader.matches = []
                reader.clipping = false
                w.prepareArticle(paper)
            } else { reader.requestTranslation = false }
            w.saveSoon()
        }
        .onChange(of: reader.layoutReady, initial: true) { offerTranslation() }
        .onChange(of: reader.requestTranslation) { offerTranslation() }
        .onChange(of: reader.style) { w.saveSoon() }
        .onChange(of: reader.page) {
            number = ""
            w.saveSoon()
        }
        .alert("重新识别全文排版？", isPresented: $confirmRebuild) {
            Button("取消", role: .cancel) {}
            Button("重新识别") { w.prepareArticle(paper, rebuild: .keepTranslations) }
            if reader.summary.translated > 0 {
                Button("从原 PDF 重排并重新翻译…") { w.prepareArticle(paper, rebuild: .fresh) }
            }
        } message: {
            Text(reader.summary.translated > 0
                 ? "「重新识别」会沿用相同段落的译文。「重新翻译」会备份上一版，重新生成不含旧译文的排版，再询问是否调用模型。"
                 : "在本机从原 PDF 重新识别全文，不使用模型额度。")
        }
        .alert("AI 翻译全文？", isPresented: $confirmAll) {
            Button("取消", role: .cancel) {}
            Button("正文与图表") { w.translate(paper: paper) }
            Button("仅翻译文字") { w.translate(paper: paper, includeVisuals: false) }
        } message: {
            Text("将向 \(w.library.connection.label) 发送标题、待译段落、摘要片段、章节和少量前文译法，使用订阅额度或产生 API 费用。选择「正文与图表」还会发送图表和公式的原图及其文字，需要支持图片的模型。结果逐批保存，可停止并续译。")
        }
        .alert("翻译图表并重排公式？", isPresented: $confirmVisuals) {
            Button("取消", role: .cancel) {}
            Button("开始处理") { w.translate(paper: paper, visualsOnly: true) }
        } message: {
            Text("将向 \(w.library.connection.label) 发送尚未处理的插图、表格、公式及相应文字，使用订阅额度或产生 API 费用。保留现有正文译文。")
        }
    }

    private var modePicker: some View {
        let current = reader.bilingual ? reader.style : nil
        return HStack(spacing: 0) {
            modeButton("PDF", nil, current)
            modeButton("重排", .original, current)
            modeButton("双语", .parallel, current)
            if reader.summary.translated > 0 || current == .chinese {
                modeButton("译文", .chinese, current)
            }
        }
        .padding(3).fixedSize().glassPlate()
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: current)
    }

    private func modeButton(_ title: String, _ mode: ArticleStyle?, _ current: ArticleStyle?) -> some View {
        let selected = current == mode
        return Button {
            if let mode {
                reader.style = mode
                reader.bilingual = true
                if mode == .parallel { reader.requestTranslation = true }
            } else { reader.bilingual = false }
        } label: {
            Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                .frame(width: 43, height: 28)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background {
                    if selected {
                        Capsule().fill(Color(nsColor: .systemBlue).gradient)
                            .matchedGeometryEffect(id: "current", in: modeLens)
                    }
                }
        }.buttonStyle(HoverButton(radius: 14))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(mode?.rawValue ?? "原 PDF 第 \(reader.page) 页")
    }

    private var controls: some View {
        HStack(spacing: 0) {
            IconButton("chevron.left", "上一页", size: 11) { reader.go(to: reader.page - 1) }.disabled(reader.page <= 1)
            TextField("", text: $number)
                .textFieldStyle(.plain).multilineTextAlignment(.center)
                .frame(width: 28, height: 22)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
                .overlay { if number.isEmpty { Text("\(reader.page)").allowsHitTesting(false) } }
                .onSubmit {
                    if let page = Int(number) { reader.go(to: page) }
                    number = ""
                }.accessibilityLabel("跳转到页码")
            Text("/ \(reader.count)").foregroundStyle(.secondary).padding(.leading, 3).fixedSize()
            IconButton("chevron.right", "下一页", size: 11) { reader.go(to: reader.page + 1) }.disabled(reader.page >= reader.count)
            Divider().frame(height: 14)
            IconButton("magnifyingglass", "查找  ⌘F") { reader.searchOpen.toggle() }
            IconButton("viewfinder", "框选图表或公式") {
                reader.view?.clearSelection()
                w.selection = nil
                reader.screenshotTranslation = false
                reader.clipping.toggle()
            }.foregroundStyle(reader.clipping ? Color.inkBlue : Color.primary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    IconButton("minus", "缩小", size: 13) { reader.zoom(-1) }
                    IconButton("plus", "放大", size: 13) { reader.zoom(1) }
                    IconButton("arrow.left.and.right.square", "重置缩放  ⌘0", size: 14) { reader.zoom(0) }
                }.fixedSize()
                Menu {
                    Button("放大") { reader.zoom(1) }
                    Button("缩小") { reader.zoom(-1) }
                    Button("适合宽度") { reader.zoom(0) }
                } label: { Image(systemName: "plus.magnifyingglass").frame(width: 24) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("缩放")
            }
        }.font(.system(size: 12).monospacedDigit()).padding(.horizontal, 4).frame(height: 34).glassPlate()
    }

    private func offerTranslation() {
        guard reader.bilingual && reader.layoutReady && reader.requestTranslation else { return }
        reader.requestTranslation = false
        if !paper.isExample, reader.summary.translated == 0, reader.summary.total > 0, w.translating == nil {
            confirmAll = true
        }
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
    private enum ToolLabels { case full, menus, icons }

    private func articleTools(_ labels: ToolLabels) -> some View {
        let compact = labels != .full
        return HStack(spacing: compact ? 2 : 6) {
            outline(compact: labels == .icons)
            Menu {
                if !paper.isExample && !reader.summary.complete {
                    Button(reader.summary.translated > 0 ? "继续翻译全文…" : "AI 翻译全文…") { confirmAll = true }
                        .disabled(w.translating != nil || !reader.layoutReady || reader.summary.total == 0)
                    Divider()
                }
                if !paper.isExample && reader.pages.joined().contains(where: { $0.isVisual && $0.visual == nil }) {
                    Button("翻译图表与重排公式…") { confirmVisuals = true }
                        .disabled(w.translating != nil || !reader.layoutReady)
                    Divider()
                }
                ForEach(ArticleStyle.allCases, id: \.self) { mode in
                    Button {
                        reader.style = mode
                    } label: {
                        if reader.style == mode { Label(mode.rawValue, systemImage: "checkmark") }
                        else { Text(mode.rawValue) }
                    }.disabled(mode != .original && reader.summary.translated == 0 &&
                                  !reader.pages.joined().contains(where: { $0.visual != nil }))
                }
                if !paper.isExample {
                    Divider()
                    Button("重新识别排版…") { confirmRebuild = true }
                        .disabled(!reader.layoutReady || w.translating == paper.id)
                }
            } label: { toolLabel("translate", "全文翻译", compact: labels == .icons) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(reader.style != .original && reader.summary.translated > 0 ? Color.inkBlue : Color.primary)
            Button {
                reader.screenshotTranslation = true
                reader.bilingual = false
                reader.clipping = true
            } label: { toolLabel("viewfinder", "截图翻译", compact: compact) }
                .help("框选 PDF，并将图片和翻译要求添加到对话")
            Button { reader.emphasis.toggle() } label: { toolLabel("lightbulb", "重点高亮", compact: compact) }
                .foregroundStyle(reader.emphasis ? Color.inkBlue : Color.primary).help("按关键词高亮方法与结果句")
            Button { appearance.toggle() } label: { toolLabel("textformat.size", "文字", compact: compact) }
                .help("文字设置").popover(isPresented: $appearance, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("字号")
                            Spacer()
                            IconButton("minus", "缩小") { reader.zoom(-1) }
                            Text("\(Int(reader.textSize))").monospacedDigit()
                            IconButton("plus", "放大") { reader.zoom(1) }
                        }
                        HStack { Text("行距"); Slider(value: $reader.leading, in: 1.2...2, step: 0.1) }
                        HStack { Text("栏宽"); Slider(value: $reader.columnWidth, in: 400...950, step: 10) }
                        Button("恢复默认") { reader.zoom(0); reader.leading = 1.4; reader.columnWidth = 684 }
                            .buttonStyle(.link)
                    }.padding(18).frame(width: 235)
                }
        }
        .buttonStyle(HoverButton(radius: 14)).fixedSize().padding(.horizontal, 7).frame(height: 34).glassPlate()
    }

    @ViewBuilder private func outline(compact: Bool) -> some View {
        let sections = reader.pages.indices.flatMap { page in
            reader.pages[page].indices.compactMap { index -> TranslationBatch.Position? in
                let role = reader.pages[page][index].role
                guard role == .heading || role == .subheading else { return nil }
                return .init(page: page, block: index)
            }
        }
        if !sections.isEmpty {
            Menu {
                ForEach(sections.indices, id: \.self) { i in
                    let position = sections[i]
                    let item = reader.pages[position.page][position.block]
                    let label = reader.style == .original ? item.original : item.translation ?? item.original
                    Button((item.role == .subheading ? "　" : "") + label + "　·　\(position.page + 1)") {
                        reader.page = position.page + 1
                        reader.paragraphTarget = position.block
                        reader.jump += 1
                    }
                }
            } label: { toolLabel("list.bullet", "目录", compact: compact) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("跳转到章节")
        }
    }

    private func toolLabel(_ icon: String, _ title: String, compact: Bool = false) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 14))
            if !compact { Text(title).font(.system(size: 13, weight: .medium)) }
        }.fixedSize().padding(.horizontal, compact ? 6 : 5).frame(height: 28).accessibilityLabel(title).help(title)
    }

    private func quoteBar(_ q: Quote) -> some View {
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "circle.grid.2x2.fill").font(.system(size: 11))
                Text(q.location).font(.system(size: 12))
                Text(q.imageBox == nil ? "· \(q.text.count) 字符" : (q.paragraph == nil ? "· 图片" : "· 选文与原图")).font(.system(size: 12))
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
                reader.article?.evaluateJavaScript("getSelection().removeAllRanges()")
            }
        }.padding(.horizontal, 7).padding(.vertical, 6).glassPlate()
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
                    Text(reader.screenshotTranslation ? "框选要翻译的内容，添加到对话" : "拖动框选图表或公式")
                    Button("取消  Esc") { reader.clipping = false; reader.screenshotTranslation = false }.buttonStyle(.link).keyboardShortcut(.cancelAction)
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
                if reader.screenshotTranslation {
                    w.chat.draft += (w.chat.draft.isEmpty ? "" : "\n") + "请把框选内容逐段翻译成中文，保留公式和术语。"
                    reader.screenshotTranslation = false
                }
            })
    }
}
