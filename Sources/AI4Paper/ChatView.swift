import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @Environment(Workspace.self) private var w
    @LocalState private var dropping = false
    var body: some View {
        VStack(spacing: 0) {
            TopLine {
                VStack(alignment: .leading, spacing: 1) {
                    if let paper = w.project {
                        Text(paper.title).font(.system(size: 11)).foregroundStyle(.secondary)
                            .lineLimit(1).help(paper.title)
                    }
                    Text((w.chat.archived == true ? "已归档 · " : "") + w.chat.title).font(.system(size: 15, weight: .semibold)).lineLimit(1).help(w.chat.title)
                }
                Spacer(minLength: 0)
                HStack(spacing: 3) {
                    if w.opened == nil, let paper = w.project ?? w.attachments.first {
                        IconButton("rectangle.righthalf.inset.filled", "显示原文") { w.show(paper) }
                    }
                    if w.chat.hasContent {
                        Menu { ConversationActions(item: w.chat) } label: {
                            Image(systemName: "ellipsis").frame(width: 24, height: 25)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("对话操作")
                    }
                    IconButton("square.and.pencil", w.project == nil ? "新对话  ⌘N" : "在这篇论文下新建对话  ⇧⌘N") { w.newChat(in: w.project) }
                }.padding(3).glassPlate(interactive: true)
            }
            Group {
                if w.chat.messages.isEmpty { ChatWelcome() }
                else { Transcript().id(w.chat.id) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Composer().id(w.chat.id).frame(maxWidth: 760).padding(.horizontal, 15).padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onDrop(of: [.paperQuote, .fileURL, .plainText], isTargeted: $dropping) { providers in
            if w.dropFiles(providers, attach: true) { return true }
            guard let item = providers.first else { return false }
            return w.dropSelection(item)
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 14).fill(Color.inkBlue.opacity(0.045))
                    .strokeBorder(Color.inkBlue, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(6).allowsHitTesting(false)
            }
        }
    }
}

struct ChatWelcome: View {
    @Environment(Workspace.self) private var w
    var body: some View {
        let hasPaper = w.opened != nil || !w.attachments.isEmpty
        ViewThatFits(in: .vertical) {
            VStack(spacing: 0) {
                Spacer()
                Mark(size: hasPaper ? 50 : 64).shadow(color: Color.inkBlue.opacity(0.14), radius: 10, y: 5)
                    .padding(.bottom, 14)
                Text(hasPaper ? "想先了解哪一部分？" : "今天想读什么？")
                    .font(.system(size: hasPaper ? 22 : 26, weight: .semibold))
                Text(w.opened != nil ? "划选右侧文字或公式，拖到这里提问" : hasPaper ? "点击附件可重新打开原文" : "拖入 PDF，或从书库挑选一篇论文")
                    .font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 9)
                if hasPaper {
                    VStack(spacing: 2) {
                        suggestion("概括论文的核心观点", icon: "text.alignleft", color: .inkBlue,
                                   prompt: "这篇文章要解决什么问题？请用通俗的语言概括核心观点，并标出依据所在的页码。")
                        suggestion("逐步讲解研究方法", icon: "square.3.layers.3d", color: .teal,
                                   prompt: "请一步一步解释文章的方法。用一个简单例子讲清楚输入、过程和结果。")
                        suggestion("分析结论和局限", icon: "scope", color: .orange,
                                   prompt: "文中的证据能支持哪些结论？有哪些限制和没被验证的推断？请结合原文说明。")
                    }.padding(5).frame(maxWidth: 307)
                        .glassPlate(RoundedRectangle(cornerRadius: 21, style: .continuous)).padding(.top, 24)
                } else {
                    HStack(spacing: 10) {
                        GlassAction(text: "添加 PDF", icon: "paperclip", prominent: true) { w.selectFiles() }
                        GlassAction(text: "从书库选择", icon: "books.vertical") { w.shelf = .all }
                    }.glassControls().padding(.top, 24)
                }
                Spacer()
                Spacer().frame(height: 20)
            }
            HStack { Mark(size: 30); Text("可以直接输入问题，也可以引用选段。").foregroundStyle(.secondary) }
                .frame(maxHeight: .infinity)
        }.frame(maxWidth: .infinity).padding(.horizontal, 20)
    }
    private func suggestion(_ text: String, icon: String, color: Color, prompt: String) -> some View {
        Button {
            if let paper = w.opened, !w.chat.attachments.contains(paper.id) { w.show(paper, attach: true) }
            w.chat.draft = prompt
            w.focusComposer += 1
            w.saveSoon()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 15, weight: .medium)).foregroundStyle(color).frame(width: 20)
                Text(text).font(.system(size: 14))
                Spacer()
                Image(systemName: "arrow.up.left").font(.system(size: 12)).foregroundStyle(.tertiary)
            }.padding(.horizontal, 14).frame(height: 43)
        }.buttonStyle(HoverButton(radius: 16))
    }
}

struct Transcript: View {
    @Environment(Workspace.self) private var w
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(w.chat.messages) { message in
                        if message.isAnswer {
                            AssistantMessage(text: message.text, model: message.model ?? "", sources: message.papers,
                                             activity: message.activity, branch: { w.branch(w.chat, through: message.id) })
                        } else {
                            VStack(alignment: .trailing, spacing: 7) {
                                ForEach(message.papers) { ref in
                                    Button {
                                        if let paper = w.library.paper(ref.id) { w.show(paper, at: ref.page) }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "doc.richtext").foregroundStyle(.red)
                                            Text(ref.title).lineLimit(1).truncationMode(.middle)
                                            if ref.excerpt { Text("节选").foregroundStyle(.secondary) }
                                        }.font(.system(size: 12)).padding(6)
                                    }.buttonStyle(HoverButton())
                                }
                                ForEach(message.related ?? [], id: \.self) { id in
                                    if let chat = w.library.chats.first(where: { $0.id == id }) {
                                        Button { w.activate(id) } label: {
                                            Label(chat.title, systemImage: "at").lineLimit(1)
                                        }.buttonStyle(.link).font(.caption)
                                    }
                                }
                                ForEach(message.quotes) { quote in QuoteRow(quote: quote) }
                                Text(message.text).font(.system(size: 15)).lineSpacing(4).textSelection(.enabled)
                                    .padding(.horizontal, 14).padding(.vertical, 11)
                                    .background(Color.inkBlue.opacity(0.092), in: RoundedRectangle(cornerRadius: 15))
                            }.padding(.leading, 13).frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                    if let pending = w.reply {
                        LiveResponse(pending: pending)
                    } else if w.chat.messages.last?.isAnswer == false {
                        if let reason = w.replyErrors[w.chat.id] {
                            Text(reason).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Button { w.send(retry: true) } label: { ActionLabel(text: "重新发送", icon: "arrow.clockwise") }
                            .buttonStyle(.plain).disabled(w.attaching)
                    }
                    Color.clear.frame(height: 1).id("end")
                }.frame(maxWidth: 746, alignment: .leading).padding(.horizontal, 21).padding(.top, 10)
                    .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .onAppear { scroll.scrollTo("end") }
            .onChange(of: w.chat.messages.count) { scroll.scrollTo("end") }
            .onChange(of: w.reply?.partial) { scroll.scrollTo("end") }
        }
    }
}

struct ActivitySteps: View {
    let steps: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(steps.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "checkmark").font(.system(size: 9))
                    Text(steps[i]).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.font(.system(size: 12)).foregroundStyle(.secondary)
            .padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LiveResponse: View {
    let pending: PendingReply
    @LocalState private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Mark(size: 21)
                Text(pending.model).font(.system(size: 13, weight: .semibold))
                Spacer()
                TimelineView(.periodic(from: pending.started, by: 1)) { timeline in
                    Text("\(Int(timeline.date.timeIntervalSince(pending.started))) 秒")
                        .monospacedDigit().font(.caption).foregroundStyle(.secondary)
                }
            }
            DisclosureGroup(isExpanded: $expanded) {
                ActivitySteps(steps: pending.activity.steps)
                if !pending.summary.isEmpty {
                    Text(pending.summary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            } label: {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text(pending.status).lineLimit(2)
                }
            }.font(.system(size: 12)).foregroundStyle(.secondary)
            if !pending.partial.isEmpty { AnswerBody(text: pending.partial) }
        }
    }
}

struct AssistantMessage: View {
    let text: String
    let model: String
    var sources: [Reference] = []
    var activity: AnswerActivity?
    var branch: (() -> Void)?
    @LocalState private var copied = false
    @Environment(Workspace.self) private var w
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Mark(size: 21)
                Text(model).font(.system(size: 13, weight: .semibold))
                Spacer()
                if let branch {
                    IconButton("arrow.triangle.branch", "从这条回答分叉", size: 13, action: branch).foregroundStyle(.secondary)
                    IconButton(copied ? "checkmark" : "doc.on.doc", "复制回答", size: 12) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    }.foregroundStyle(.secondary)
                }
            }
            if let activity {
                DisclosureGroup {
                    ActivitySteps(steps: activity.steps)
                    if let usage = activity.usage {
                        Text("输入 \(usage.input) · 缓存命中 \(usage.cached) · 输出 \(usage.output) tokens")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } label: {
                    Text("处理过程 · \(activity.seconds) 秒")
                }.font(.system(size: 12)).foregroundStyle(.secondary)
            }
            AnswerBody(text: text)
            let options = sources.compactMap { w.library.paper($0.id) }
            let pages = Set(text.matches(of: #/\[第\s*(\d+)(?:\s*[-–—至]\s*(\d+))?\s*页\]/#).flatMap {
                [Int($0.output.1), $0.output.2.flatMap { Int($0) }].compactMap { $0 }
            }).sorted()
            if !options.isEmpty && !pages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(pages, id: \.self) { page in
                            let choices = options.filter { page > 0 && page <= $0.pageCount }
                            if choices.count == 1, let paper = choices.first {
                                Button("第 \(page) 页") { w.show(paper, at: page) }
                                    .buttonStyle(.link).help(paper.title)
                            } else if !choices.isEmpty {
                                Menu("第 \(page) 页") {
                                    ForEach(choices) { paper in
                                        Button(paper.title) { w.show(paper, at: page) }
                                    }
                                }.menuStyle(.borderlessButton).fixedSize()
                            }
                        }
                    }
                }
            }
        }
    }
}

struct QuoteRow: View {
    let quote: Quote
    var remove: (() -> Void)?
    @Environment(Workspace.self) private var w
    @LocalState private var preview: NSImage?
    // A saved citation can predate equation metadata. Resolve it against the
    // original crop without changing the message or reading another document.
    private var sourceBlock: Paragraph? {
        guard quote.equation == nil, let box = quote.imageBox, quote.paragraph != nil,
              w.reader.paperID == quote.paperID, w.reader.pages.indices.contains(quote.page-1) else { return nil }
        return w.reader.pages[quote.page-1].first { $0.role == .formula && $0.box == box }
    }
    var body: some View {
        let original = sourceBlock
        let equation = quote.equation ?? original?.visual?.latex
        let number = quote.equationNumber ?? original?.equationNumber
        HStack(spacing: 6) {
            Button { w.goTo(quote) } label: {
                HStack(spacing: 9) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.inkBlue).frame(width: 3)
                    if let preview, equation == nil {
                        Image(nsImage: preview).resizable().scaledToFit().frame(width: 60, height: 39)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(quote.location).foregroundStyle(Color.inkBlue).fixedSize()
                            if let number { Text("公式 (\(number))").foregroundStyle(Color.inkBlue).fixedSize() }
                            Text(quote.title).lineLimit(1).foregroundStyle(.secondary)
                        }.font(.system(size: 11, weight: .medium))
                        if equation == quote.text, let preview {
                            Image(nsImage: preview).resizable().interpolation(.high).scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: remove == nil ? 54 : 32, alignment: .leading)
                        } else {
                            Text(quote.text.oneLine).lineLimit(2)
                                .font(equation != nil && quote.text.count == 1 ? .system(size: 20, design: .serif) : .system(size: 12))
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 0)
                }.padding(9)
            }.buttonStyle(HoverButton(radius: 13)).help(quote.text)
                .accessibilityLabel("\(quote.location)、\(quote.title)、\(quote.text.oneLine)")
            if let remove { IconButton("xmark", "移除引用", size: 10, action: remove) }
        }.fixedSize(horizontal: false, vertical: true)
            .background(Color.inkBlue.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.inkBlue.opacity(0.12)).allowsHitTesting(false) }
            .task(id: quote.id) {
                guard quote.imageBox != nil else { return }
                let files = w.files
                let edge: CGFloat = equation == quote.text ? 960 : 540
                let png = await Task.detached { try? files.image(for: quote, maxEdge: edge) }.value
                preview = png.flatMap(NSImage.init(data:))
            }
    }
}

struct Composer: View {
    @Environment(Workspace.self) private var w
    @LocalState private var height: CGFloat = 45
    @LocalState private var focused = false
    @LocalState private var choosingChat = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let related = w.chat.related, !related.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(related, id: \.self) { id in
                            if let item = w.library.chats.first(where: { $0.id == id }) {
                                HStack(spacing: 4) {
                                    Label(item.title, systemImage: "at").lineLimit(1).frame(maxWidth: 198)
                                    IconButton("xmark", "移除会话引用", size: 10) {
                                        w.chat.related?.removeAll { $0 == id }
                                        w.saveSoon()
                                    }
                                }.padding(.leading, 10).font(.caption).foregroundStyle(Color.inkBlue)
                                    .background(Color.inkBlue.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
            if !w.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(w.attachments) { paper in
                            HStack(spacing: 2) {
                                Button { w.show(paper) } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: "doc.richtext.fill").font(.system(size: 17)).foregroundStyle(Color.red.opacity(0.78))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(paper.title).lineLimit(1).truncationMode(.middle).font(.system(size: 12, weight: .medium))
                                            Text((paper.isExample ? "示例 · " : "") + "PDF · \(paper.pageCount) 页" + (w.reference(paper).excerpt ? " · 节选" : ""))
                                                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                                        }.frame(maxWidth: 185, alignment: .leading)
                                    }.padding(.leading, 9).padding(.vertical, 7)
                                }.buttonStyle(HoverButton()).help(paper.title + "。发送时将附上可提取的正文。")
                                IconButton("xmark", "移除附件，保留阅读窗口", size: 10) {
                                    w.chat.attachments.removeAll { $0 == paper.id }
                                    w.save()
                                }.foregroundStyle(.secondary)
                            }.background(Color.inkBlue.opacity(0.075), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
            if !w.chat.quotes.isEmpty {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(w.chat.quotes) { q in
                            QuoteRow(quote: q) {
                                w.chat.quotes.removeAll { $0.id == q.id }
                                w.saveSoon()
                            }
                        }
                    }
                }.frame(height: min(150, CGFloat(w.chat.quotes.count) * 75))
            }
            ZStack(alignment: .topLeading) {
                if w.chat.draft.isEmpty {
                    Text(w.chat.quotes.isEmpty ? (w.attachments.isEmpty ? "输入问题或添加论文…" : "针对论文提问…") : "针对引用内容提问…")
                        .font(.system(size: 15)).foregroundStyle(.tertiary).padding(.leading, 2).allowsHitTesting(false)
                }
                QuestionField(workspace: w, text: w.chat.draft, focus: w.focusComposer, height: $height, focused: $focused)
                    .frame(height: height)
            }.padding(.horizontal, 3).padding(.top, 3)
            HStack(spacing: 9) {
                Menu {
                    Button("从 Mac 添加 PDF…") { w.selectFiles() }
                    if let opened = w.opened, !w.chat.attachments.contains(opened.id) {
                        Button("附上正在阅读的论文") { w.show(opened, attach: true) }
                    }
                    Button("打开书库") { w.shelf = .all }
                    let choices = w.library.papers.filter { !$0.archived && !w.chat.attachments.contains($0.id) }
                    if !choices.isEmpty {
                        Divider()
                        Section("从书库添加") {
                            ForEach(choices.prefix(20)) { paper in
                                Button(String(paper.title.prefix(48))) { w.show(paper, attach: true) }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: 15, weight: .medium))
                        .frame(width: 29, height: 29).background(Color.primary.opacity(0.05), in: Circle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("添加论文").accessibilityLabel("添加论文")
                Menu {
                    ForEach(Provider.allCases.filter { $0 == .chatGPT || w.library.settings[$0.id] != nil }) { provider in
                        Button {
                            w.library.provider = provider
                            w.save()
                        } label: {
                            if w.library.provider == provider { Label(provider.rawValue, systemImage: "checkmark") }
                            else { Text(provider.rawValue) }
                        }
                    }
                    Divider()
                    Button("配置模型…") { w.settings = true }
                } label: {
                    HStack(spacing: 6) {
                        Text(w.library.connection.label).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }.foregroundStyle(.secondary)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(maxWidth: 142, alignment: .leading)
                Button { choosingChat = true } label: {
                    Image(systemName: "at").frame(width: 27, height: 28)
                }.buttonStyle(HoverButton(radius: 14)).foregroundStyle(.secondary)
                    .accessibilityLabel("引用其他会话").help("引用其他会话，包括已归档会话")
                    .popover(isPresented: $choosingChat) { ChatChooser().environment(w) }
                let online = w.chat.online == true
                Button {
                    w.chat.online = !online
                    w.saveSoon()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "globe")
                        if online { Text("联网").font(.system(size: 11.5, weight: .medium)) }
                    }.frame(height: 28).padding(.horizontal, 7)
                        .background(online ? Color.inkBlue.opacity(0.12) : Color.clear, in: Capsule())
                        .foregroundStyle(online ? Color.inkBlue : .secondary)
                }.buttonStyle(HoverButton(radius: 14)).fixedSize()
                    .accessibilityLabel(online ? "关闭联网搜索" : "开启联网搜索")
                    .help(online ? "已启用联网，可向检索服务发送查询词。点击关闭" : "允许模型按需联网检索，向外部服务发送查询词")
                Spacer(minLength: 0)
                let sending = w.reply != nil
                let canSend = !w.attaching && (!w.chat.draft.trimmed.isEmpty || !w.chat.quotes.isEmpty || !w.attachments.isEmpty)
                Button {
                    if sending { w.reply?.task?.cancel() } else { w.send() }
                } label: {
                    Image(systemName: sending ? "stop.fill" : "arrow.up").font(.system(size: sending ? 12 : 16, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(.white).frame(width: 33, height: 33)
                        .background(canSend || sending ? Color.inkBlue : Color.secondary.opacity(0.4), in: Circle())
                }.buttonStyle(.plain).disabled(!canSend && !sending)
                    .help(sending ? "停止生成" : "发送  ↩︎    换行  ⇧↩︎").accessibilityLabel(sending ? "停止生成" : "发送")
            }
        }
        .padding(12)
        .glassPlate(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: Color.inkBlue.opacity(focused ? 0.10 : 0), radius: 12, y: 3)
        .animation(reduced ? nil : .snappy(duration: 0.2), value: focused)
        .animation(reduced ? nil : .snappy(duration: 0.22), value: w.chat.attachments)
        .animation(reduced ? nil : .snappy(duration: 0.22), value: w.chat.quotes.count)
        .animation(reduced ? nil : .snappy(duration: 0.22), value: w.chat.online)
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(focused ? Color.inkBlue.opacity(0.43) : Color.hairline.opacity(0.6))
                .allowsHitTesting(false)
        }
    }
}

struct ChatChooser: View {
    @Environment(Workspace.self) private var w
    @Environment(\.dismiss) private var dismiss
    @LocalState private var search = ""

    var body: some View {
        let items = w.library.chats.filter { item in
            item.id != w.chat.id && !item.messages.isEmpty && item.matches(search.trimmed)
        }
        VStack(alignment: .leading, spacing: 9) {
            TextField("搜索会话，包括已归档", text: $search)
            if items.isEmpty { Text("没有可引用的会话").foregroundStyle(.secondary) }
            else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(items) { item in
                            Button {
                                w.referenceChat(item.id)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: item.archived == true ? "archivebox" : "bubble.left")
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.title).lineLimit(1)
                                        Text(item.projectID.flatMap(w.library.paper)?.title ?? "其他对话")
                                            .foregroundStyle(.secondary).lineLimit(1).font(.caption)
                                    }
                                    Spacer()
                                }.padding(6)
                            }.buttonStyle(HoverButton())
                        }
                    }
                }.frame(height: min(220, CGFloat(items.count * 48)))
            }
            Text("仅本轮允许模型读取所选会话的消息和引文。").font(.caption).foregroundStyle(.secondary)
        }.padding(12).frame(width: 300)
    }
}

struct QuestionField: NSViewRepresentable {
    let workspace: Workspace
    let text: String
    let focus: Int
    @Binding var height: CGFloat
    @Binding var focused: Bool

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let input = Input(frame: .zero)
        input.workspace = workspace
        input.isRichText = false
        input.allowsUndo = true
        input.font = .systemFont(ofSize: 15)
        input.textColor = .labelColor
        input.drawsBackground = false
        input.textContainerInset = .zero
        input.textContainer?.lineFragmentPadding = 2
        input.textContainer?.widthTracksTextView = true
        input.isHorizontallyResizable = false
        input.isVerticallyResizable = true
        input.autoresizingMask = [.width]
        input.setAccessibilityLabel("输入问题")
        input.registerForDraggedTypes([.paperQuote, .fileURL, .string])
        input.onSize = { height = $0 }
        input.onFocus = { focused = $0 }
        scroll.documentView = input
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let input = view.documentView as? Input else { return }
        if !input.hasMarkedText(), input.string != text {
            input.string = text
            input.undoManager?.removeAllActions(withTarget: input)
            input.resizeInput()
        }
        if input.focus != focus {
            input.focus = focus
            DispatchQueue.main.async {
                if input.workspace?.shelf == nil { input.window?.makeFirstResponder(input) }
            }
        }
    }

    final class Input: NSTextView {
        weak var workspace: Workspace?
        var focus = -1
        var onSize: ((CGFloat) -> Void)?
        var onFocus: ((Bool) -> Void)?
        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { DispatchQueue.main.async { self.onFocus?(true) } }
            return accepted
        }
        override func resignFirstResponder() -> Bool {
            let result = super.resignFirstResponder()
            if result { DispatchQueue.main.async { self.onFocus?(false) } }
            return result
        }
        override func didChangeText() {
            super.didChangeText()
            workspace?.chat.draft = string
            workspace?.saveSoon()
            resizeInput()
        }
        func resizeInput() {
            guard let manager = layoutManager, let container = textContainer else { return }
            manager.ensureLayout(for: container)
            let h = min(135, max(45, ceil(manager.usedRect(for: container).height + 5)))
            DispatchQueue.main.async { self.onSize?(h) }
        }
        override func keyDown(with event: NSEvent) {
            if [36,76].contains(event.keyCode), !hasMarkedText(), !event.modifierFlags.contains(.shift) {
                workspace?.send()
            } else { super.keyDown(with: event) }
        }
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let pb = sender.draggingPasteboard
            if let id = pb.string(forType: .paperQuote), let quote = workspace?.draggedQuote, quote.id.uuidString == id {
                workspace?.addQuote(quote)
                return true
            }
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
                workspace?.importPDFs(urls, attach: true)
                return true
            }
            if let value = pb.string(forType: .string) { workspace?.dropText(value, selection: workspace?.selection); return true }
            return false
        }
    }
}
