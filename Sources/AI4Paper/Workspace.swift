import Observation
import AppKit
import PDFKit
import UniformTypeIdentifiers

enum Shelf: Equatable {
    case all, starred, folder(UUID), archived
}

enum EditTarget: Identifiable {
    case newFolder, folder(Folder), paper(Paper), chat(Conversation)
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
    var task: Task<Void, Never>?

    init(model: String) { self.model = model }
}

@Observable @MainActor
final class Workspace {
    let files: Papers
    var library = Library()
    var shelf: Shelf?
    var sidebar = true
    var settings = false
    var editing: EditTarget?
    var error: String?
    var importProgress: String?
    private var imports: [(urls: [URL], folder: UUID?, target: UUID?)] = []
    var loginState: Bool?
    var focusComposer = 0

    // The active conversation is always first. Only user-initiated sends call the model.
    var chat: Conversation {
        get { library.chats[0] }
        set { library.chats[0] = newValue }
    }
    var opened: Paper? { chat.reader.flatMap(library.paper) }
    var attachments: [Paper] { chat.attachments.compactMap(library.paper) }
    var selection: Quote?
    var draggedQuote: Quote?
    var articleDrag: Quote?
    var reader = ReaderState()
    private(set) var replies: [UUID: PendingReply] = [:]
    private(set) var replyErrors: [UUID: String] = [:]
    var reply: PendingReply? { replies[chat.id] }
    var attaching: Bool { imports.contains { $0.target == chat.id } }
    var translationTask: Task<Void, Never>?
    private var layouts = [UUID: Task<Void, Never>]()
    var layoutProgress = [UUID: Int]()
    var translating: UUID?
    var translationProgress = ""
    private var saveTask: Task<Void, Never>?
    private var readOnlyLibrary = false

    init(files: Papers = Papers()) {
        self.files = files
        if FileManager.default.fileExists(atPath: files.indexURL.path) {
            do {
                library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: files.indexURL))
            } catch {
                readOnlyLibrary = true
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
        guard !readOnlyLibrary else { return }
        if let id = reader.paperID, let i = library.papers.firstIndex(where: { $0.id == id }) {
            library.papers[i].page = reader.page
            library.papers[i].readingStyle = reader.bilingual ? reader.style : nil
        }
        do {
            try FileManager.default.createDirectory(at: files.root, withIntermediateDirectories: true)
            try JSONEncoder().encode(library).write(to: files.indexURL, options: .atomic)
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

    func newChat() {
        save()
        if keepCurrentChat { library.chats.insert(Conversation(), at: 0) }
        else { chat = Conversation() }
        shelf = nil
        restoreReader()
        focusComposer += 1
        save()
    }

    func activate(_ id: UUID) {
        shelf = nil
        guard chat.id != id, let i = library.chats.firstIndex(where: { $0.id == id }) else { return }
        save()
        let next = library.chats.remove(at: i)
        if !keepCurrentChat { library.chats.removeFirst() }
        library.chats.insert(next, at: 0)
        restoreReader()
        save()
    }

    func removeChat(_ id: UUID) {
        replyErrors[id] = nil
        if chat.id == id { newChat() }
        library.chats.removeAll { $0.id == id }
        save()
    }

    func show(_ paper: Paper, attach: Bool = false, startNew: Bool = false, at page: Int? = nil) {
        if startNew && !chat.attachments.contains(paper.id) {
            if let prior = library.chats.first(where: { $0.hasContent && $0.attachments == [paper.id] }) {
                activate(prior.id)
            } else {
                newChat()
            }
        }
        if attach && !paper.isExample && chat.messages.isEmpty && chat.quotes.isEmpty { chat.attachments.removeAll { $0 == Paper.example.id } }
        shelf = nil
        if attach && !chat.attachments.contains(paper.id) { chat.attachments.append(paper.id) }
        if chat.reader != paper.id {
            save()
            chat.reader = paper.id
            restoreReader()
        }
        if let page { reader.go(to: page) }
        updatePaper(paper.id) { $0.opened = Date() }
        if paper.isExample { saveSoon() }
    }

    func closeReader() {
        save()
        chat.reader = nil
        restoreReader()
        save()
    }

    func restoreReader() {
        selection = nil
        reader = ReaderState()
        if let paper = opened {
            reader.paperID = paper.id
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
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.prompt = attach ? "添加论文" : "导入书库"
        panel.begin { result in
            if result == .OK { self.importPDFs(panel.urls, attach: attach) }
        }
    }

    func importPDFs(_ urls: [URL], attach: Bool) {
        let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        guard !pdfs.isEmpty else { error = "请拖入 PDF 文件。"; return }
        let folder: UUID?
        if case .folder(let id) = shelf { folder = id } else { folder = nil }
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
                            if let folder = batch.folder { library.papers[i].folder = folder }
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

    func send(retry: Bool = false) {
        guard reply == nil, !attaching, !retry || chat.messages.last?.isAnswer == false else { return }
        if !retry {
            var question = chat.draft.trimmed
            if question.isEmpty && !chat.quotes.isEmpty { question = "请用通俗的中文解释引用的内容。" }
            if question.isEmpty && !attachments.isEmpty { question = "请概括论文的核心问题、方法、主要结论和局限，并注明页码。" }
            guard !question.isEmpty else { return }
            let item = Message(text: question, quotes: chat.quotes, papers: attachments.map(reference))
            chat.messages.append(item)
            chat.draft = ""
            chat.quotes = []
        }
        chat.updated = Date()
        save()
        let id = chat.id
        let messages = chat.messages
        let connection = library.connection
        let store = files
        let pending = PendingReply(model: connection.label)
        replyErrors[id] = nil
        replies[id] = pending
        pending.task = Task {
            defer { replies[id] = nil }
            do {
                let (prompt, images) = try await Task.detached {
                    let prompt = try Prompt.conversation(messages, files: store)
                    let images = try (messages.last?.quotes ?? []).filter { $0.imageBox != nil }
                        .map { try store.image(for: $0) }
                    return (prompt, images)
                }.value
                try Task.checkCancellation()
                let response = try await connection.answer(system: Prompt.chat, prompt: prompt, images: images) { text in
                    await MainActor.run { pending.partial = text }
                }
                try Task.checkCancellation()
                if let i = library.chats.firstIndex(where: { $0.id == id }) {
                    library.chats[i].messages.append(Message(text: response, model: connection.label, papers: messages.last?.answerSources ?? []))
                    save()
                }
            } catch {
                if !Task.isCancelled { replyErrors[id] = error.localizedDescription }
            }
        }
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
