import SwiftUI
import UniformTypeIdentifiers

struct FloatingChatPosition {
    private var origin: CGPoint?
    private var dragStart: CGPoint?

    // Keep the handle reachable when the sidebar, composer or window changes size.
    func point(in area: CGSize, size: CGSize) -> CGPoint {
        let maxX = area.width - size.width - 12, maxY = area.height - size.height - 12
        let desired = origin ?? CGPoint(x: (area.width - size.width) / 2, y: maxY - 6)
        return CGPoint(x: min(maxX, max(12, desired.x)), y: min(maxY, max(54, desired.y)))
    }

    mutating func drag(from point: CGPoint, translation: CGSize) {
        let start = dragStart ?? point
        dragStart = start
        origin = CGPoint(x: start.x + translation.width, y: start.y + translation.height)
    }

    mutating func finish(in area: CGSize, size: CGSize) {
        origin = point(in: area, size: size)
        dragStart = nil
    }
}

struct ChatView: View {
    @Environment(Workspace.self) private var w
    let area: CGSize
    let dockWidth: CGFloat
    @LocalState private var dropping = false
    @LocalState private var composerHeight: CGFloat = 66
    @LocalState private var position = FloatingChatPosition()

    var body: some View {
        let floating = w.reader.presentation != .split && w.opened != nil
        let compact = floating && w.reader.presentation == .minimized
        let width = floating ? min(520, area.width - 24) : dockWidth
        let transcriptHeight = w.chat.messages.isEmpty ? 0 : min(252, area.height * 0.28)
        let height = floating ? min(42 + composerHeight + transcriptHeight, area.height - 108) : area.height
        let size = compact ? CGSize(width: 256, height: 42) : CGSize(width: width, height: height)
        let point = floating ? position.point(in: area, size: size) : .zero
        let shape = RoundedRectangle(cornerRadius: floating ? 20 : 0, style: .continuous)
        VStack(spacing: 0) {
            if floating {
                floatingBar(at: point, size: size, compact: compact)
                    .frame(width: size.width, height: 42)
            } else {
                titleBar
            }
            VStack(spacing: 0) {
                Group {
                    if w.chat.messages.isEmpty {
                        if !floating { ChatWelcome() }
                    } else { Transcript().id(w.chat.id) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Composer().id(w.chat.id).frame(maxWidth: 768)
                    .padding(.horizontal, floating ? 10 : 15).padding(.bottom, floating ? 10 : 16)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            }
            .frame(width: width, height: max(0, height - (floating ? 42 : 54)), alignment: .bottom)
            .opacity(compact ? 0 : 1).accessibilityHidden(compact).allowsHitTesting(!compact).disabled(compact)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipShape(shape)
        .background {
            if floating {
                shape.fill(Color.sheet)
                    .overlay { shape.strokeBorder(Color.hairline) }
                    .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
            } else { Color.sheet }
        }
        .contentShape(shape)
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
        .offset(x: point.x, y: point.y)
    }

    private func floatingBar(at point: CGPoint, size: CGSize, compact: Bool) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                Text(w.chat.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity).contentShape(Rectangle()).help("拖动对话窗口")
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { position.drag(from: point, translation: $0.translation) }
                .onEnded { _ in position.finish(in: area, size: size) })
            .allowsWindowActivationEvents(true)
            if !compact && !w.chat.untouched {
                Menu { ConversationActions(item: w.chat) } label: {
                    Image(systemName: "ellipsis").frame(width: 24, height: 25)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("对话操作")
            }
            IconButton(compact ? "chevron.up" : "minus", compact ? "展开对话" : "最小化对话", size: 12) {
                if !compact { NSApp.keyWindow?.makeFirstResponder(nil) }
                w.reader.presentation = compact ? .floating : .minimized
            }
        }
        .padding(.leading, 16).padding(.trailing, 10)
        .overlay(alignment: .bottom) { if !compact { Divider() } }
    }

    private var titleBar: some View {
        TopLine {
            VStack(alignment: .leading, spacing: 1) {
                if let paper = w.project {
                    Text(paper.title).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).help(paper.title)
                }
                Text((w.chat.archived == true ? "已归档 · " : "") + w.chat.title).font(.system(size: 15, weight: .semibold)).lineLimit(1).help(w.chat.title)
            }
            Spacer(minLength: 0)
            if !w.chat.untouched || w.paperToReopen != nil {
                HStack(spacing: 3) {
                    if let paper = w.paperToReopen {
                        IconButton("rectangle.righthalf.inset.filled", "显示原文") { w.show(paper) }
                    }
                    if !w.chat.untouched {
                        Menu { ConversationActions(item: w.chat) } label: {
                            Image(systemName: "ellipsis").frame(width: 24, height: 25)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("对话操作")
                    }
                }.padding(3).glassPlate(interactive: true)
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
    @LocalState private var position = ScrollPosition()
    @LocalState private var follow = true
    @LocalState private var editing: UUID?

    var body: some View {
        ScrollView {
            // Keep the live tail in layout. Lazy row estimates can move it out of
            // view while WebKit is measuring earlier answers and the scroll is pinned.
            VStack(alignment: .leading, spacing: 22) {
                ForEach(w.chat.messages) { message in
                    messageView(message).id(message.id)
                }
                if let pending = w.reply {
                    LiveResponse(pending: pending)
                } else if w.chat.messages.last?.isAnswer == false {
                    if let activity = w.chat.messages.last?.activity, activity.interrupted == true {
                        DisclosureGroup("处理过程 · 已中断 · \(activity.seconds) 秒") {
                            TaskProgress(activity: activity)
                        }.font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    if let reason = w.replyErrors[w.chat.id] {
                        Text(reason).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Button { w.send(retry: true) } label: { ActionLabel(text: "重新发送", icon: "arrow.clockwise") }
                        .buttonStyle(.plain).disabled(w.attaching)
                }
            }.scrollTargetLayout().frame(maxWidth: 768, alignment: .leading).padding(.horizontal, 20).padding(.top, 16)
                .padding(.bottom, 7).frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(follow ? .bottom : nil, for: .sizeChanges)
        .onChange(of: editing) {
            if let editing {
                follow = false
                position.scrollTo(id: editing, anchor: .center)
            }
        }
        .onChange(of: w.chat.messages.last?.id) {
            if w.chat.messages.last?.isAnswer == false {
                follow = true
                position.scrollTo(edge: .bottom)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _, _ in
            if follow { position.scrollTo(edge: .bottom) }
        }
        .onScrollPhaseChange { _, phase, context in
            if phase == .interacting || phase == .tracking { follow = false }
            if phase == .idle {
                let geometry = context.geometry
                follow = geometry.visibleRect.maxY >= geometry.contentSize.height - 3
            }
        }
        // Wheel and scrollbar moves can arrive without a phase change on macOS.
        // Never issue another scroll from the geometry callback.
        .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
            if new.contentSize == old.contentSize, new.containerSize == old.containerSize,
               new.visibleRect.minY != old.visibleRect.minY {
                follow = new.visibleRect.maxY >= new.contentSize.height - 3
            }
        }
        .overlay(alignment: .bottom) {
            if !follow && editing == nil {
                Button {
                    follow = true
                    position.scrollTo(edge: .bottom)
                } label: {
                    Image(systemName: "arrow.down").frame(width: 30, height: 30).glassPlate(interactive: true)
                }.buttonStyle(.plain).help("回到最新消息").accessibilityLabel("回到最新消息").padding(.bottom, 8)
            }
        }
    }

    @ViewBuilder private func messageView(_ message: Message) -> some View {
        if message.isAnswer {
            AssistantMessage(message: message, chatID: w.chat.id)
        } else {
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(message.papers) { ref in
                    let paper = w.library.paper(ref.id)
                    Button {
                        if let paper { w.show(paper, at: ref.page) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.richtext").font(.system(size: 22)).foregroundStyle(.red)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(paper?.filename ?? ref.title).lineLimit(1).truncationMode(.middle)
                                    .font(.system(size: 15, weight: .medium))
                                Text(paper.map { "PDF · \($0.pageCount) 页" + (ref.excerpt ? " · 节选" : "") } ?? "PDF · 已移出书库")
                                    .foregroundStyle(.secondary).font(.system(size: 13))
                            }
                            Spacer(minLength: 0)
                        }.padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: 320)
                            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Color.hairline) }
                    }.buttonStyle(HoverButton(radius: 15)).help(ref.title).disabled(paper == nil)
                }
                ForEach(message.related ?? [], id: \.self) { id in
                    if let chat = w.library.chats.first(where: { $0.id == id }) {
                        Button { w.activate(id) } label: {
                            Label(chat.title, systemImage: "at").lineLimit(1)
                        }.buttonStyle(.link).font(.caption)
                    }
                }
                ForEach(message.quotes) { quote in QuoteRow(quote: quote) }
                if editing == message.id {
                    PromptEditor(text: message.text, cancel: { editing = nil }) { revised in
                        if w.send(edit: (message.id, revised)) {
                            editing = nil
                            follow = true
                            position.scrollTo(edge: .bottom)
                        }
                    }
                } else {
                    QuestionBubble(message: message, editingAnother: editing != nil) { editing = message.id }
                }
            }
            .frame(maxWidth: editing == message.id ? .infinity : 540, alignment: .trailing)
            .padding(.leading, editing == message.id ? 0 : 22).frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

private struct QuestionBubble: View {
    @Environment(Workspace.self) private var w
    let message: Message
    let editingAnother: Bool
    let edit: () -> Void
    @LocalState private var expanded = false
    @LocalState private var visibleHeight: CGFloat = 0
    @LocalState private var fullHeight: CGFloat = 0

    var body: some View {
        let question = Text(verbatim: message.text).font(.system(size: 16)).lineSpacing(6)
        let busy = w.reply != nil || w.attaching || editingAnother
        VStack(alignment: .trailing, spacing: 3) {
            VStack(alignment: .leading, spacing: 8) {
                question.lineLimit(expanded ? nil : 12).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
                    .background {
                        question.fixedSize(horizontal: false, vertical: true).hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    }
                if expanded || fullHeight > visibleHeight + 1 {
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 5) {
                            Text(expanded ? "收起" : "显示更多")
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                        }.font(.system(size: 13, weight: .medium)).padding(.vertical, 2)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Color.inkBlue.opacity(0.105), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            HStack(spacing: 3) {
                CopyMessageButton(text: message.text, title: "复制提示词")
                IconButton("pencil", "编辑消息", size: 15, action: edit).disabled(busy)
                if let versions = w.chat.versions?[message.id] {
                    HStack(spacing: 0) {
                        IconButton("chevron.left", "上一个版本", size: 11) {
                            w.selectVersion(versions.active - 1, of: message.id)
                        }.disabled(versions.active == 0)
                        Text("\(versions.active + 1)/\(versions.others.count + 1)").font(.system(size: 12)).monospacedDigit()
                        IconButton("chevron.right", "下一个版本", size: 11) {
                            w.selectVersion(versions.active + 1, of: message.id)
                        }.disabled(versions.active == versions.others.count)
                    }.disabled(busy)
                }
            }.foregroundStyle(.secondary)
        }
        .onChange(of: message.text) { expanded = false }
    }
}

private struct PromptEditor: View {
    @Environment(Workspace.self) private var w
    @LocalState var text: String
    let cancel: () -> Void
    let send: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let floating = w.reader.presentation != .split && w.opened != nil
        VStack(alignment: .trailing, spacing: 8) {
            // Measure wrapped lines at the actual pane width, then scroll inside long edits.
            Text(verbatim: text + "\u{200B}").font(.system(size: 16)).lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 5)
                .frame(maxWidth: .infinity, minHeight: 54, maxHeight: floating ? 96 : 240).hidden()
                .overlay {
                    TextEditor(text: $text).font(.system(size: 16)).lineSpacing(6)
                        .scrollContentBackground(.hidden).focused($focused)
                        .accessibilityLabel("编辑提示词")
                }
            HStack(spacing: 7) {
                Button(action: cancel) {
                    Text("取消").padding(.horizontal, 14).frame(height: 36)
                        .overlay { Capsule().strokeBorder(Color.hairline) }.contentShape(Capsule())
                }.keyboardShortcut(.cancelAction)
                Button { send(text) } label: {
                    Text("发送").foregroundStyle(Color.sheet).padding(.horizontal, 14).frame(height: 36)
                        .background(Color.primary, in: Capsule())
                }.keyboardShortcut(.return, modifiers: .command)
                    .disabled(text.trimmed.isEmpty || w.reply != nil || w.attaching)
                    .help("替换这条问题并重新回答，原对话可在版本中找回（⌘↩）")
            }.buttonStyle(.plain).font(.system(size: 14))
        }
        .padding(12).background(Color.primary.opacity(0.052), in: RoundedRectangle(cornerRadius: 23))
        .task {
            await Task.yield()
            focused = true
        }
    }
}

private struct CopyMessageButton: View {
    let text: String
    let title: String
    @LocalState private var copied = false

    var body: some View {
        IconButton(copied ? "checkmark" : "doc.on.doc", copied ? "已复制" : title, size: 14) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        }
    }
}

struct LiveResponse: View {
    let pending: PendingReply

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureGroup {
                TaskProgress(activity: pending.activity, current: pending.status)
            } label: {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(pending.status).lineLimit(2)
                    Spacer(minLength: 0)
                    TimelineView(.periodic(from: pending.started, by: 1)) { timeline in
                        Text("\(Int(timeline.date.timeIntervalSince(pending.started))) 秒").monospacedDigit()
                    }
                }
            }.font(.system(size: 13)).foregroundStyle(.secondary).help(pending.model)
            if !pending.partial.isEmpty { AnswerBody(text: pending.partial, streaming: true) }
        }
    }
}

struct AssistantMessage: View {
    let message: Message
    let chatID: UUID
    @Environment(Workspace.self) private var w
    @LocalState private var editingNote = false
    @LocalState private var draftNote = ""

    private func update(_ edit: (inout Message) -> Void) {
        w.editChat(chatID) { chat in
            if let i = chat.messages.firstIndex(where: { $0.id == message.id }) {
                edit(&chat.messages[i])
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let activity = message.activity {
                DisclosureGroup {
                    TaskProgress(activity: activity)
                } label: {
                    Text("处理过程 · \(activity.seconds) 秒")
                }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.bottom, 4)
            }
            let sources = message.papers
            AnswerBody(text: message.text, deferOffscreen: true, checkedTasks: message.checkedTasks,
                       note: message.readingNote, pages: sources.map { w.library.paper($0.id)?.pageCount ?? 0 },
                       onNote: { text in
                           draftNote = text
                           editingNote = true
                       }, onPage: { index, page in
                           if sources.indices.contains(index), let paper = w.library.paper(sources[index].id) {
                               w.show(paper, at: page)
                           }
                       }, onCheck: { indices in update { $0.checkedTasks = indices } })
            let links = PageCitation.parse(message.text)
            if !sources.isEmpty && !links.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(links, id: \.self) { link in
                            let page = link.page
                            let choices = sources.enumerated().compactMap { index, ref -> Paper? in
                                guard link.paper == nil || link.paper == index + 1,
                                      let paper = w.library.paper(ref.id), page <= paper.pageCount else { return nil }
                                return paper
                            }
                            if choices.count == 1, let paper = choices.first {
                                Button { w.show(paper, at: page) } label: {
                                    Text(link.label).font(.system(size: 12, weight: .medium))
                                        .padding(.horizontal, 9).frame(height: 23)
                                        .background(Color.primary.opacity(0.055), in: Capsule())
                                }.buttonStyle(HoverButton(radius: 12)).help(paper.title)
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
            HStack(spacing: 3) {
                CopyMessageButton(text: message.text, title: "复制回答")
                IconButton("arrow.triangle.branch", "从这条回答分叉", size: 13) {
                    w.branch(w.chat, through: message.id)
                }
                Spacer(minLength: 4)
                Text(message.model ?? "").font(.system(size: 12)).lineLimit(1)
            }.foregroundStyle(.secondary)
        }
        .sheet(isPresented: $editingNote) {
            VStack(alignment: .leading, spacing: 14) {
                Text("编辑阅读笔记").font(.title3.bold())
                TextEditor(text: $draftNote)
                    .font(.system(size: 15)).lineSpacing(5).padding(10)
                    .scrollContentBackground(.hidden).background(.background, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("阅读笔记正文")
                HStack {
                    Text("支持 Markdown，修改只保存在本机。").foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") { editingNote = false }.keyboardShortcut(.cancelAction)
                    Button("保存笔记") {
                        update { $0.readingNote = draftNote }
                        editingNote = false
                    }.keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                }
            }.padding(22).frame(minWidth: 500, idealWidth: 660, minHeight: 360, idealHeight: 540)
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
    @LocalState private var height: CGFloat = 23
    @LocalState private var rowWidth: CGFloat = 0
    @LocalState private var actionsWidth: CGFloat = 230
    @LocalState private var focused = false
    @LocalState private var choosingChat = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    // Base the decision on the width of a single line, not the height of the
    // wrapping editor. Otherwise the controls jump back and forth at the cutoff.
    private var inline: Bool {
        let room = rowWidth - actionsWidth - 72
        let draft = w.chat.draft
        guard room >= 170, draft.utf16.count < 160, !draft.contains("\n") else { return false }
        return (draft as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 16)]).width < room
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let pending = w.reply, let tasks = pending.activity.plan {
                PlanPanel(tasks: tasks).id(ObjectIdentifier(pending))
            }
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
                        ForEach(Array(w.attachments.enumerated()), id: \.element.id) { index, paper in
                            HStack(spacing: 2) {
                                Button { w.show(paper) } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: "doc.richtext.fill").font(.system(size: 17)).foregroundStyle(Color.red.opacity(0.78))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(paper.title).lineLimit(1).truncationMode(.middle).font(.system(size: 12, weight: .medium))
                                            let kind = w.attachments.count > 1 ? "P\(index + 1)" : (paper.isExample ? "示例" : "PDF")
                                            Text(kind + " · \(paper.pageCount) 页" + (w.reference(paper).excerpt ? " · 节选" : "")).lineLimit(1)
                                                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                                        }.frame(maxWidth: .infinity, alignment: .leading)
                                    }.padding(.leading, 9).padding(.vertical, 7)
                                }.buttonStyle(HoverButton()).help(paper.title + "。发送时将附上可提取的正文。")
                                IconButton("xmark", "移除附件，保留阅读窗口", size: 10) {
                                    w.chat.attachments.removeAll { $0 == paper.id }
                                    w.save()
                                }.foregroundStyle(.secondary)
                            }.containerRelativeFrame(.horizontal) { length, _ in
                                w.attachments.count == 1 ? min(250, length) : min(245, (length - 7) / 2)
                            }.overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.hairline).allowsHitTesting(false) }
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
            let compact = inline
            ZStack(alignment: .bottom) {
                // The same NSTextView stays mounted through line wraps and pane changes.
                ZStack(alignment: .topLeading) {
                    if w.chat.draft.isEmpty {
                        Text(w.chat.quotes.isEmpty ? (w.attachments.isEmpty ? "输入问题或添加论文…" : "针对论文提问…") : "针对引用内容提问…")
                            .font(.system(size: 16)).foregroundStyle(.secondary).lineLimit(1)
                            .padding(.leading, 2).allowsHitTesting(false)
                    }
                    QuestionField(workspace: w, text: w.chat.draft, focus: w.focusComposer, height: $height, focused: $focused)
                        .frame(height: height)
                }
                .padding(.leading, compact ? 41 : 9).padding(.trailing, compact ? actionsWidth + 10 : 9)
                .padding(.top, 7).padding(.bottom, compact ? 3 : 41)
                HStack(spacing: 0) {
                    Menu {
                        Button("从 Mac 添加 PDF…") { w.selectFiles() }
                        if let opened = w.opened, !w.chat.attachments.contains(opened.id) {
                            Button("附上正在阅读的论文") { w.show(opened, attach: true) }
                        }
                        Button("打开书库") { w.shelf = .all }
                        let choices = w.library.papers.filter { $0.inLibrary && !w.chat.attachments.contains($0.id) }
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
                            .frame(width: 29, height: 29)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(.primary).help("添加论文").accessibilityLabel("添加论文")
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        ModelMenu().tint(.secondary)
                        Button { choosingChat = true } label: {
                            Image(systemName: "at").frame(width: 27, height: 28)
                        }.buttonStyle(HoverButton(radius: 14)).foregroundStyle(.secondary)
                            .accessibilityLabel("引用其他会话").help("引用其他会话，包括已归档会话")
                            .popover(isPresented: $choosingChat) { ChatChooser().environment(w) }
                        ContextIndicator()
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
                    }.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { actionsWidth = $0 }
                }
            }.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        }
        .padding(10)
        .background(Color.sheet, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(focused ? 0.09 : 0.06), radius: 9, y: 3)
        .animation(reduced ? nil : .snappy(duration: 0.2), value: focused)
        .animation(reduced ? nil : .snappy(duration: 0.22), value: w.chat.attachments)
        .animation(reduced ? nil : .snappy(duration: 0.22), value: w.chat.quotes.count)
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.primary.opacity(focused ? 0.20 : 0.12))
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
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        input.defaultParagraphStyle = paragraph
        input.font = .systemFont(ofSize: 16)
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
            input.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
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
        override func setFrameSize(_ newSize: NSSize) {
            let changed = newSize.width != frame.width
            super.setFrameSize(newSize)
            if changed && newSize.width > 0 { resizeInput() }
        }
        func resizeInput() {
            guard let manager = layoutManager, let container = textContainer else { return }
            manager.ensureLayout(for: container)
            let bottom = max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY)
            let h = min(155, max(23, ceil(bottom + 3)))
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
