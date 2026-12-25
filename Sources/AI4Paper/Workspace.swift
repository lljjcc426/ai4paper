import Observation
import AppKit
import PDFKit
import UniformTypeIdentifiers

enum Shelf: Equatable {
    case all, starred, unfiled, folder(UUID), archived, trash
}

enum EditTarget: Identifiable {
    case newFolder(parent: UUID? = nil, papers: Set<UUID> = []), folder(Folder), paper(Paper), chat(Conversation)
    var id: String {
        switch self {
        case .newFolder: return "new"
        case .folder(let folder): return folder.id.uuidString
        case .paper(let paper): return paper.id.uuidString
        case .chat(let chat): return chat.id.uuidString
        }
    }
}

@Observable @MainActor
final class PendingReply {
    let model: String
    var partial = ""
    let started = Date()
    var status = "整理上下文"
    var activity = AnswerActivity()
    private var recalled: [Reference]?
    private var usedAttachment = false

    func citationSources(for question: Message) -> [Reference] {
        guard let recalled else { return question.answerSources }
        var sources = recalled
        if usedAttachment || !question.quotes.isEmpty || question.text.contains(#/附件|本篇|本文|当前论文/#) {
            for ref in question.answerSources where !sources.contains(where: { $0.id == ref.id }) {
                sources.append(ref)
            }
        }
        return sources
    }

    func receive(_ event: AnswerEvent) {
        switch event {
        case .plan(let tasks):
            guard !tasks.isEmpty, tasks != activity.plan else { return }
            activity.plan = tasks
            let change = PlanChange(second: Int(Date().timeIntervalSince(started)), tasks: tasks)
            activity.planChanges = (activity.planChanges ?? []) + [change]
        case .usage(let usage): activity.usage = usage
        case .searchUsage(let usage):
            let prev = activity.searchUsage
            activity.searchUsage = ModelUsage(input: usage.input + (prev?.input ?? 0), cached: usage.cached + (prev?.cached ?? 0),
                                              output: usage.output + (prev?.output ?? 0))
        case .tool(let label, let sources):
            var found = recalled ?? []
            for source in sources where !found.contains(where: { $0.id == source.id }) { found.append(source) }
            recalled = found
            receive(.status(label))
        case .attachment(let label):
            usedAttachment = true
            receive(.status(label))
        case .status(let label):
            if label != status {
                activity.steps.append(status)
                status = label
            }
        case .summary(let value):
            activity.summary = value
        case .text(let text):
            if !text.isEmpty && activity.firstTextMS == nil { activity.firstTextMS = Int(Date().timeIntervalSince(started) * 1000) }
            if !text.isEmpty, status != "正在生成回答" { receive(.status("正在生成回答")) }
            partial = text
        }
    }

    func finish(interrupted: Bool = false) -> AnswerActivity {
        if interrupted { activity.interrupted = true }
        if status != "正在生成回答" || interrupted { activity.steps.append(status) }
        activity.seconds = Int(Date().timeIntervalSince(started))
        return activity
    }
    var task: Task<Void, Never>?

    init(model: String) { self.model = model }
}

@Observable @MainActor
private final class SharedLibrary {
    var data = Library(browsing: Conversation(attachments: [Paper.example.id], reader: Paper.example.id))
    var replies: [UUID: PendingReply] = [:]
    var replyErrors: [UUID: String] = [:]
    var readOnly = false
    var imports: [(urls: [URL], folder: UUID?, target: UUID?)] = []
    var importProgress: String?
    var loginState: Bool?
    var models: [ChatModel] = []
    var translationTask: Task<Void, Never>?
    var translating: UUID?
    var translationProgress = ""
    var layouts = [UUID: Task<Void, Never>]()
    var layoutProgress = [UUID: Int]()
}

@Observable @MainActor
final class Workspace {
    let files: Papers
    private let shared: SharedLibrary
    private weak var primary: Workspace?
    private(set) var windowChat: UUID?
    var library: Library {
        get { shared.data }
        set { shared.data = newValue }
    }
    var shelf: Shelf?
    var sidebar = true
    var settings = false
    var editing: EditTarget?
    var removing: Conversation?
    var libraryRemoval: LibraryRemoval?
    var filing: Folder?
    var error: String?
    private(set) var choosingPDF = false
    var importProgress: String? {
        get { shared.importProgress }
        set { shared.importProgress = newValue }
    }
    private var imports: [(urls: [URL], folder: UUID?, target: UUID?)] {
        get { shared.imports }
        set { shared.imports = newValue }
    }
    var loginState: Bool? {
        get { shared.loginState }
        set { shared.loginState = newValue }
    }
    var models: [ChatModel] { shared.models }
    var connection: Connection { library.connection.resolved(models) }
    var selectedModel: ChatModel? {
        let active = connection
        return active.provider == .chatGPT ? models.first { $0.id == active.model } : nil
    }
    func refreshModels() async {
        if let list = try? await DesktopSession.models(), !list.isEmpty { shared.models = list }
    }
    func configure(_ body: (inout Connection) -> Void) {
        var active = connection
        body(&active)
        library.settings[active.provider.id] = active
        save()
    }
    var focusComposer = 0 {
        didSet {
            if reader.presentation == .minimized { reader.presentation = .floating }
        }
    }
    var focusLibrarySearch = 0

    // Only the main window orders the list for restoration. Detached windows
    // select by ID and share saved edits, pending replies and background work.
    private var activeIndex: Int? {
        if let windowChat, let index = library.chats.firstIndex(where: { $0.id == windowChat }) { return index }
        return library.browsing == nil ? 0 : nil
    }
    var chat: Conversation {
        get {
            if let activeIndex { return library.chats[activeIndex] }
            return library.browsing!
        }
        set {
            if let activeIndex { library.chats[activeIndex] = newValue }
            else if newValue.hasContent {
                library.chats.insert(newValue, at: 0)
                library.browsing = nil
            } else { library.browsing = newValue }
        }
    }
    var project: Paper? { chat.projectID.flatMap(library.paper) }
    var opened: Paper? { chat.reader.flatMap(library.paper) }
    var loadedPaper: Paper? { reader.paperID.flatMap(library.paper) }
    var paperToReopen: Paper? { opened == nil ? loadedPaper ?? project ?? attachments.first : nil }
    var attachments: [Paper] { chat.attachments.compactMap(library.paper) }
    var selection: Quote?
    var draggedQuote: Quote?
    var articleDrag: Quote?
    var reader = ReaderState()
    private(set) var replies: [UUID: PendingReply] {
        get { shared.replies }
        set { shared.replies = newValue }
    }
    private(set) var replyErrors: [UUID: String] {
        get { shared.replyErrors }
        set { shared.replyErrors = newValue }
    }
    var reply: PendingReply? { replies[chat.id] }
    var attaching: Bool { imports.contains { $0.target == chat.id } }
    var translationTask: Task<Void, Never>? {
        get { shared.translationTask }
        set { shared.translationTask = newValue }
    }
    private var layouts: [UUID: Task<Void, Never>] {
        get { shared.layouts }
        set { shared.layouts = newValue }
    }
    var layoutProgress: [UUID: Int] {
        get { shared.layoutProgress }
        set { shared.layoutProgress = newValue }
    }
    var translating: UUID? {
        get { shared.translating }
        set { shared.translating = newValue }
    }
    var translationProgress: String {
        get { shared.translationProgress }
        set { shared.translationProgress = newValue }
    }
    private var saveTask: Task<Void, Never>?
    init(sharing other: Workspace, chatID: UUID) {
        shared = other.shared
        primary = other
        files = other.files
        windowChat = chatID
        sidebar = false
        restoreReader()
    }

    init(files: Papers = Papers()) {
        self.files = files
        shared = SharedLibrary()
        if FileManager.default.fileExists(atPath: files.indexURL.path) {
            do {
                library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: files.indexURL))
                library.groupLegacyChats()
            } catch {
                shared.readOnly = true
                self.error = "书库索引读取失败，已暂停写入。\(error.localizedDescription)"
            }
        }
        restoreReader()
    }

    func saveSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { self?.save() }
        }
    }

    func save() {
        guard !shared.readOnly else { return }
        if let id = reader.paperID, let i = library.papers.firstIndex(where: { $0.id == id }) {
            library.papers[i].page = reader.page
            library.papers[i].readingStyle = reader.bilingual ? reader.style : nil
        }
        do {
            try FileManager.default.createDirectory(at: files.root, withIntermediateDirectories: true)
            var snapshot = library
            if let first = snapshot.chats.first, !first.hasContent && snapshot.browsing == nil { snapshot.browsing = first }
            snapshot.chats.removeAll { !$0.hasContent }
            try JSONEncoder().encode(snapshot).write(to: files.indexURL, options: .atomic)
        } catch { self.error = "无法保存书库。\(error.localizedDescription)" }
    }

    func updatePaper(_ id: UUID, change: (inout Paper) -> Void) {
        if let i = library.papers.firstIndex(where: { $0.id == id }) {
            change(&library.papers[i])
            save()
        }
    }

    private var keepCurrentChat: Bool {
        chat.hasContent || attaching
    }

    func newChat(in paper: Paper? = nil) {
        if let paper, chat.projectID == paper.id, !keepCurrentChat {
            show(paper, attach: true)
            focusComposer += 1
            return
        }
        save()
        selection = nil
        let next = Conversation()
        if windowChat != nil {
            library.chats.append(next)
            windowChat = next.id
        } else {
            if library.browsing == nil && !keepCurrentChat { library.chats.removeFirst() }
            library.browsing = next
        }
        shelf = nil
        if let paper { show(paper, attach: true) }
        else { restoreReader() }
        focusComposer += 1
        save()
    }

    func activate(_ id: UUID) {
        shelf = nil
        guard let i = library.chats.firstIndex(where: { $0.id == id }) else { return }
        library.chats[i].unread = nil
        guard chat.id != id else { saveSoon(); return }
        save()
        if windowChat != nil {
            let old = chat.id
            if !keepCurrentChat { library.chats.removeAll { $0.id == old } }
            windowChat = id
        } else {
            let keep = keepCurrentChat
            let next = library.chats.remove(at: i)
            if library.browsing == nil && !keep { library.chats.removeFirst() }
            library.browsing = nil
            library.chats.insert(next, at: 0)
        }
        restoreReader()
        save()
    }

    func editChat(_ id: UUID, _ edit: (inout Conversation) -> Void) {
        guard let i = library.chats.firstIndex(where: { $0.id == id }) else { return }
        edit(&library.chats[i])
        save()
    }

    func archive(_ item: Conversation) {
        let archive = item.archived != true
        editChat(item.id) { $0.archived = archive }
        if archive && item.id == chat.id {
            if let next = library.chats.first(where: { $0.projectID == item.projectID && $0.archived != true }) {
                activate(next.id)
            } else if windowChat != nil, let preview = library.browsing, preview.projectID == item.projectID {
                windowChat = preview.id
                restoreReader()
            } else { newChat() }
        }
    }

    func branch(_ item: Conversation, through messageID: UUID? = nil) {
        var copy = item
        copy.id = UUID()
        copy.name = "分叉 · " + item.title
        copy.branchedFrom = item.id
        copy.versions = nil
        copy.unread = nil
        copy.pinned = nil
        copy.archived = nil
        copy.draft = ""
        copy.quotes = []
        copy.related = nil
        copy.updated = Date()
        if let messageID, let i = item.messages.firstIndex(where: { $0.id == messageID }) {
            copy.messages = Array(item.messages.prefix(i+1))
        }
        library.chats.append(copy)
        activate(copy.id)
        focusComposer += 1
    }

    func referenceChat(_ id: UUID) {
        if chat.related?.contains(id) != true { chat.related = (chat.related ?? []) + [id] }
        shelf = nil
        focusComposer += 1
        saveSoon()
    }

    func removeChat(_ id: UUID) {
        replyErrors[id] = nil
        if chat.id == id { newChat() }
        if primary?.chat.id == id { primary?.newChat() }
        library.chats.removeAll { $0.id == id }
        for index in library.chats.indices where library.chats[index].related?.contains(id) == true {
            library.chats[index].related?.removeAll { $0 == id }
        }
        save()
    }

    func show(_ paper: Paper, attach: Bool = false, startNew: Bool = false, at page: Int? = nil) {
        if startNew && (chat.archived == true || (paper.isExample ? !chat.attachments.contains(paper.id) : chat.projectID != paper.id)) {
            if let prior = library.chats.first(where: { $0.archived != true && $0.hasContent && (paper.isExample ? $0.attachments == [paper.id] : $0.projectID == paper.id) }) {
                activate(prior.id)
            } else {
                newChat()
            }
        }
        if startNew { chat.unread = nil }
        if attach && !paper.isExample && chat.projectID == nil { chat.projectID = paper.id }
        if attach && !paper.isExample && chat.messages.isEmpty && chat.quotes.isEmpty { chat.attachments.removeAll { $0 == Paper.example.id } }
        shelf = nil
        if attach && !chat.attachments.contains(paper.id) { chat.attachments.append(paper.id) }
        if chat.reader != paper.id {
            save()
            chat.reader = paper.id
            if reader.paperID != paper.id { restoreReader() }
        }
        if let page { reader.go(to: page) }
        updatePaper(paper.id) { $0.opened = Date() }
        if paper.isExample { saveSoon() }
    }

    func closeReader() {
        // Collapse this pane without tearing down the document and its reading position.
        selection = nil
        reader.target = nil
        reader.clipping = false
        reader.screenshotTranslation = false
        reader.searchOpen = false
        reader.presentation = .split
        chat.reader = nil
        save()
    }

    func restoreReader() {
        selection = nil
        reader = ReaderState()
        if let paper = opened {
            reader.paperID = paper.id
            reader.marks = library.highlights?[paper.id] ?? []
            reader.page = paper.page
            reader.count = paper.pageCount
            reader.bilingual = paper.readingStyle != nil
            reader.style = paper.readingStyle ?? .parallel
            do {
                let url = files.reflowURL(paper.id)
                if FileManager.default.fileExists(atPath: url.path) {
                    reader.pages = try JSONDecoder().decode([[Paragraph]].self, from: Data(contentsOf: url))
                    reader.layoutReady = true
                    // The last batch may have reached disk before the library index was saved.
                    let summary = reader.summary
                    if paper.reflow != summary { updatePaper(paper.id) { $0.reflow = summary } }
                } else { reader.pages = try files.read(paper.id) }
            } catch { self.error = "无法读取排版内容。\(error.localizedDescription)" }
        }
    }

    func goTo(_ quote: Quote) {
        guard let paper = library.paper(quote.paperID) else { return }
        show(paper, at: quote.page)
        reader.reveal(quote)
    }

    func addQuote(_ quote: Quote) {
        if chat.projectID == nil, quote.paperID != Paper.example.id { chat.projectID = quote.paperID }
        let duplicate = chat.quotes.contains {
            $0.paperID == quote.paperID && $0.page == quote.page && $0.text == quote.text &&
            $0.imageBox == quote.imageBox && $0.paragraph == quote.paragraph && $0.translated == quote.translated
        }
        if !duplicate { chat.quotes.append(quote) }
        focusComposer += 1
        saveSoon()
    }

    // Keep the citation in this process, exposing only plain text to other apps.
    func dragProvider(for quote: Quote) -> NSItemProvider {
        draggedQuote = quote
        let item = NSItemProvider(object: quote.text as NSString)
        item.registerDataRepresentation(forTypeIdentifier: UTType.paperQuote.identifier, visibility: .ownProcess) { finish in
            finish(Data(quote.id.uuidString.utf8), nil)
            return nil
        }
        return item
    }

    func dropSelection(_ item: NSItemProvider) -> Bool {
        let target = chat.id
        if item.hasItemConformingToTypeIdentifier(UTType.paperQuote.identifier), let quote = draggedQuote {
            item.loadDataRepresentation(forTypeIdentifier: UTType.paperQuote.identifier) { data, _ in
                Task { @MainActor in
                    if self.chat.id == target && data == Data(quote.id.uuidString.utf8) { self.addQuote(quote) }
                }
            }
            return true
        }
        guard item.canLoadObject(ofClass: NSString.self) else { return false }
        let selected = articleDrag ?? selection
        item.loadObject(ofClass: NSString.self) { string, _ in
            guard let text = string as? String else { return }
            Task { @MainActor in
                if self.chat.id == target { self.dropText(text, selection: selected) }
            }
        }
        return true
    }

    func dropText(_ value: String, selection: Quote?) {
        if let quote = selection ?? articleDrag, quote.text.oneLine == value.oneLine { addQuote(quote) }
        else { chat.draft += value; focusComposer += 1; saveSoon() }
    }

    func selectFiles(attach: Bool = true) {
        guard !choosingPDF else { return }
        // An update can unlink the running binary even though a new file exists at
        // Bundle.main.executableURL. AppKit stalls connecting to the picker in that case.
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if proc_pidpath(getpid(), &path, UInt32(path.count)) <= 0, errno == ENOENT {
            error = "macOS 找不到当前运行的 AI4Paper 程序文件。请按 ⌘Q 退出后重新打开，或将 PDF 直接拖入窗口。"
            return
        }

        choosingPDF = true
        Task {
            defer { choosingPDF = false }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.pdf]
            panel.allowsMultipleSelection = true
            panel.prompt = attach ? "添加论文" : "导入书库"
            let result = await panel.begin()
            if result == .OK {
                importPDFs(panel.urls, attach: attach)
            } else if result != .cancel {
                error = "无法打开文件选择窗口。请重试，或将 PDF 直接拖入窗口。"
            }
        }
    }

    func importPDFs(_ urls: [URL], attach: Bool) {
        let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        guard !pdfs.isEmpty else { error = "请拖入 PDF 文件。"; return }
        let folder: UUID?
        if case .folder(let id) = shelf { folder = id } else { folder = nil }
        if attach, library.browsing?.id == chat.id {
            library.chats.insert(chat, at: 0)
            library.browsing = nil
        }
        imports.append((pdfs, folder, attach ? chat.id : nil))
        guard importProgress == nil else { return }
        importProgress = "正在导入…"
        Task {
            let store = files
            var failures = [String]()
            // Finder delivers one open event per file. Keep the original conversation for each batch.
            while let batch = imports.first {
                var imported = [UUID]()
                for (index, url) in batch.urls.enumerated() {
                    importProgress = "正在导入 \(index+1) / \(batch.urls.count)　\(url.lastPathComponent)"
                    let candidates = library.papers.filter { $0.filename == url.lastPathComponent || store.url($0.id) == url }
                    do {
                        let paper = try await Task.detached(priority: .userInitiated) {
                            if let existing = candidates.first(where: {
                                FileManager.default.contentsEqual(atPath: url.path, andPath: store.url($0.id).path)
                            }) { return existing }
                            return try store.ingest(url, folder: batch.folder)
                        }.value
                        if let i = library.papers.firstIndex(where: { $0.id == paper.id }) {
                            library.papers[i].archived = false
                            library.papers[i].trashedAt = nil
                            if let folder = batch.folder, !library.papers[i].folderIDs.contains(folder) {
                                library.papers[i].folderIDs.append(folder)
                            }
                        } else {
                            library.papers.append(paper)
                        }
                        if !imported.contains(paper.id) { imported.append(paper.id) }
                        save()
                    } catch { failures.append(error.localizedDescription) }
                }
                if let id = batch.target, let i = library.chats.firstIndex(where: { $0.id == id }),
                   let first = imported.first.flatMap(library.paper) {
                    var thread = library.chats[i]
                    if thread.messages.isEmpty && thread.quotes.isEmpty {
                        thread.attachments.removeAll { $0 == Paper.example.id }
                    }
                    if thread.projectID == nil { thread.projectID = first.id }
                    thread.attachmentDraft = true
                    thread.attachments += imported.filter { !thread.attachments.contains($0) }
                    library.chats[i] = thread
                    if id == chat.id {
                        show(first)
                        focusComposer += 1
                    } else { library.chats[i].reader = first.id }
                } else if batch.target == nil && batch.folder == nil && shelf != nil { shelf = .all }
                imports.removeFirst()
                save()
            }
            importProgress = nil
            if !failures.isEmpty { error = failures.joined(separator: "\n") }
        }
    }

    func reference(_ paper: Paper) -> Reference {
        return Reference(id: paper.id, title: paper.title, page: paper.id == reader.paperID ? reader.page : paper.page,
                         excerpt: (paper.characters ?? 2500) > Prompt.budget(count: chat.attachments.count))
    }

    func selectVersion(_ version: Int, of id: UUID) {
        guard reply == nil else { return }
        chat.selectVersion(version, of: id)
        replyErrors[chat.id] = nil
        save()
    }

    // Editing and retrying both reuse the original paper scope. Never consume
    // or append to the independent draft at the bottom of the transcript.
    @discardableResult
    func send(retry: Bool = false, edit: (id: UUID, text: String)? = nil) -> Bool {
        guard reply == nil, !attaching else { return false }
        if retry || edit != nil {
            guard let id = edit?.id ?? chat.messages.last?.id,
                  let index = chat.messages.lastIndex(where: { $0.id == id }), !chat.messages[index].isAnswer else { return false }
            let original = chat.messages[index]
            if original.answerSources.contains(where: { library.paper($0.id) == nil }) {
                error = "这条消息引用的论文已移除，请先从回收站恢复或重新提问。"
                return false
            }
            if let edit {
                let text = edit.text.trimmed
                guard !text.isEmpty else { return false }
                chat.replaceQuestion(at: index, with: text)
            }
        } else {
            var question = chat.draft.trimmed
            if question.isEmpty && !chat.quotes.isEmpty { question = "请用通俗的中文解释引用的内容。" }
            if question.isEmpty && !attachments.isEmpty { question = "请概括论文的核心问题、方法、主要结论和局限，并注明页码。" }
            guard !question.isEmpty else { return false }
            var related = chat.related ?? []
            if related.isEmpty { related = library.references(to: question, excluding: chat.id) }
            let item = Message(text: question, quotes: chat.quotes, papers: attachments.map(reference),
                               related: related.isEmpty ? nil : related)
            chat.related = nil
            chat.messages.append(item)
            chat.draft = ""
            chat.quotes = []
        }
        chat.unread = nil
        chat.updated = Date()
        save()
        let id = chat.id
        let messages = chat.messages
        let memory = library.memoryEnabled == true
        let selected = messages.last?.related ?? []
        let chats = library.chats
        let projects = memory || !selected.isEmpty ? Dictionary(uniqueKeysWithValues: library.papers.map { ($0.id, $0.title) }) : [:]
        let connection = self.connection
        let contextWindow = connection.window ?? selectedModel?.window ?? (connection.provider == .custom ? 24_000 : 120_000)
        let fastest = connection.effort.map { effort in
            if let first = selectedModel?.efforts.first { return first == effort }
            return ["none", "minimal", "low"].contains(effort)
        } ?? false
        let policy = WebPolicy(messages.last?.text ?? "", fastest: fastest)
        let online = policy.enabled
        let endpoint = online ? library.searchEndpoint : nil
        let proxyPort = online ? library.literatureProxyPort : nil
        let store = files
        let label = (selectedModel?.name ?? connection.label) + (connection.effort.map { " · " + ChatModel.effortName($0) } ?? "")
        let pending = PendingReply(model: label)
        pending.activity.modelID = connection.model
        pending.activity.requestedWindow = connection.window
        pending.activity.effort = connection.effort
        replyErrors[id] = nil
        replies[id] = pending
        pending.task = Task {
            defer { replies[id] = nil }
            do {
                let (prompt, images, tools, omitted, excerpts) = try await Task.detached {
                    let papers = try PaperText.load(messages.last?.papers ?? [], files: store, identify: online)
                    let query = messages.last?.text ?? ""
                    let records = ChatRecord.allowed(chats, current: id, selected: selected, memory: memory, projects: projects)
                    let history = Prompt.history(messages.dropLast(), query: query, attachments: papers.map(\.ref.id))
                    let tools = ResearchTools(papers: papers, records: records, history: history.originals, online: online, endpoint: endpoint,
                                              literatureProxyPort: proxyPort, required: policy == .required,
                                              planning: !papers.isEmpty || !history.omitted.isEmpty || query.contains("任务清单"),
                                              answerFormats: true)
                    var refs = records.enumerated().compactMap { i, item in
                        item.explicit ? "用户指定的会话 \(i + 1)《\(item.label)》，可用 read_chat 读取。" : nil
                    }
                    if records.isEmpty {
                        refs.append("本轮可读范围仅限当前会话与本轮附件。没有其他历史记录接口，需要引用时可用 @ 选择会话。")
                    } else if refs.isEmpty {
                        refs.append("跨会话记忆已开启，search_chats 可查历史。")
                    }
                    if !policy.guidance.isEmpty { refs.append(policy.guidance) }
                    var excerpts = [String]()
                    let body = try Prompt.conversation(messages, papers: papers, previous: history, window: contextWindow) { excerpts.append($0) }
                    let prompt = (refs + [body]).joined(separator: "\n\n")
                    let images = try (messages.last?.quotes ?? []).filter { $0.imageBox != nil }
                        .map { try store.image(for: $0) }
                    return (prompt, images, tools, history.omitted.count, excerpts)
                }.value
                try Task.checkCancellation()
                if !tools.papers.isEmpty {
                    pending.receive(.status("已准备 \(tools.papers.count) 篇论文 · 可按页查找"))
                }
                for line in excerpts { pending.receive(.status(line)) }
                pending.activity.promptCharacters = prompt.count + Prompt.chat.count
                pending.activity.omittedTurns = omitted
                if omitted > 0 { pending.receive(.status("压缩了 \(omitted) 轮历史 · 可回查原文")) }
                let response = try await connection.answer(system: Prompt.chat, prompt: prompt, images: images, tools: tools) { event in
                    await MainActor.run { pending.receive(event) }
                }
                try Task.checkCancellation()
                if let i = library.chats.firstIndex(where: { $0.id == id }) {
                    let sources: [Reference] = messages.last.map { question in
                        if PageCitation.parse(response).contains(where: { $0.paper != nil }) { return question.answerSources }
                        return pending.citationSources(for: question)
                    } ?? []
                    library.chats[i].messages.append(Message(text: response, model: label, papers: sources, activity: pending.finish()))
                    if chat.id != id { library.chats[i].unread = true }
                    save()
                }
            } catch {
                if let i = library.chats.firstIndex(where: { $0.id == id }), let last = library.chats[i].messages.indices.last {
                    library.chats[i].messages[last].activity = pending.finish(interrupted: true)
                    save()
                }
                if !Task.isCancelled { replyErrors[id] = error.localizedDescription }
            }
        }
        return true
    }

    func openEdition(_ paper: Paper, style: ArticleStyle?) {
        show(paper, attach: true, startNew: true)
        reader.style = style ?? .parallel
        reader.bilingual = style != nil
        saveSoon()
    }

    enum Rebuild { case keepTranslations, fresh }

    func prepareArticle(_ paper: Paper, rebuild: Rebuild? = nil) {
        let refresh = rebuild != nil
        let id = paper.id
        guard reader.paperID == id, layouts[id] == nil, translating != id,
              refresh || !reader.layoutReady else { return }
        let previous = refresh ? reader.pages : nil
        let store = files
        if refresh {
            selection = nil
            reader.layoutReady = false
        }
        layoutProgress[id] = 0
        layouts[id] = Task {
            defer { layouts[id] = nil; layoutProgress[id] = nil }
            do {
                let pages = try await Task.detached(priority: .userInitiated) {
                    let result = try await Reflow.build(paper, files: store, reusing: rebuild == .fresh ? [] : previous) { number in
                        await MainActor.run { self.layoutProgress[id] = number }
                    }
                    if let previous, ReflowSummary(previous).translated > ReflowSummary(result).translated {
                        try JSONEncoder().encode(previous).write(to: store.url(id, type: "previous.reflow.json"), options: .atomic)
                    }
                    try store.saveReflow(result, for: id)
                    return result
                }.value
                if reader.paperID == id {
                    reader.pages = pages
                    if rebuild == .fresh { reader.requestTranslation = true }
                    reader.layoutReady = true
                }
                updatePaper(id) { $0.reflow = ReflowSummary(pages) }
            } catch {
                if reader.paperID == id {
                    reader.layoutReady = previous != nil
                    if previous == nil { reader.bilingual = false }
                }
                self.error = "重排失败。\(error.localizedDescription)"
            }
        }
    }

    func translate(paper: Paper, only: TranslationBatch.Position? = nil,
                   includeVisuals: Bool = true, visualsOnly: Bool = false) {
        guard translating == nil, paper.id == reader.paperID, reader.layoutReady, !paper.isExample else { return }
        var pages = reader.pages
        let batches = visualsOnly ? [] : TranslationBatch.plan(pages, only: only)
        let visuals = includeVisuals ? VisualBatch.plan(pages, only: only) : []
        guard !batches.isEmpty || !visuals.isEmpty else { return }
        let connection = library.connection
        if reader.style == .original { reader.style = .parallel }
        translating = paper.id
        translationProgress = "准备翻译…"
        translationTask = Task {
            defer { translating = nil; translationProgress = ""; translationTask = nil }
            do {
                @MainActor func persist(_ snapshot: [[Paragraph]]) async throws {
                    let store = files
                    try await Task.detached { try store.saveReflow(snapshot, for: paper.id) }.value
                    if reader.paperID == paper.id { reader.pages = snapshot }
                    updatePaper(paper.id) { $0.reflow = ReflowSummary(snapshot) }
                }
                var missing = 0
                for batch in batches {
                    try Task.checkCancellation()
                    let count = ReflowSummary(pages)
                    translationProgress = only == nil ? "翻译中  \(count.translated) / \(count.total) 段" : "正在翻译选段…"
                    let values = try await batch.translate(using: connection, title: paper.title, pages: pages)
                    missing += batch.apply(values, to: &pages)
                    try await persist(pages)
                }
                let total = visuals.reduce(0) { $0 + $1.positions.count }
                var completed = 0, unread = 0
                for job in visuals {
                    try Task.checkCancellation()
                    translationProgress = "图表与公式  \(completed) / \(total)"
                    let results = try await job.translate(using: connection, paper: paper, files: files, pages: pages)
                    try Task.checkCancellation()
                    for (pos, value) in zip(job.positions, results) {
                        if let value { pages[pos.page][pos.block].visual = value }
                        else { unread += 1 }
                    }
                    completed += job.positions.count
                    try await persist(pages)
                }
                if missing + unread > 0 {
                    self.error = "有 \(missing + unread) 处未能完成，已保留原文与已完成的内容。可在「全文翻译」菜单中继续。"
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

extension UTType {
    static let paperQuote = UTType(exportedAs: "com.lljjcc426.ai4paper.quote", conformingTo: .data)
}

extension NSPasteboard.PasteboardType {
    static let paperQuote = Self(UTType.paperQuote.identifier)
}
