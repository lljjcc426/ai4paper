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
final class Workspace {
    let files: Papers
    var library = Library()
    var shelf: Shelf?
    var sidebar = true
    var settings = false
    var editing: EditTarget?
    var error: String?
    var importProgress: String?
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
    var reader = ReaderState()
    var partial = ""
    var answering: UUID?
    var chatTask: Task<Void, Never>?
    var translationTask: Task<Void, Never>?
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
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { save() }
        }
    }

    func save() {
        guard !readOnlyLibrary else { return }
        if let id = reader.paperID, let i = library.papers.firstIndex(where: { $0.id == id }) {
            library.papers[i].page = reader.page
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

    func newChat() {
        save()
        if chat.hasContent { library.chats.insert(Conversation(), at: 0) }
        else { chat = Conversation() }
        shelf = nil
        restoreReader()
        focusComposer += 1
        save()
    }

    func activate(_ id: UUID) {
        shelf = nil
        guard chat.id != id else { return }
        save()
        if !chat.hasContent { library.chats.removeFirst() }
        if let i = library.chats.firstIndex(where: { $0.id == id }) {
            let next = library.chats.remove(at: i)
            library.chats.insert(next, at: 0)
        }
        restoreReader()
        save()
    }

    func removeChat(_ id: UUID) {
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
        if attach && !paper.isExample && !chat.hasContent { chat.attachments.removeAll { $0 == Paper.example.id } }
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
            do { reader.pages = try files.read(paper.id) }
            catch { self.error = "无法读取排版内容。\(error.localizedDescription)" }
        }
    }

    func goTo(_ quote: Quote) {
        guard let paper = library.paper(quote.paperID) else { return }
        show(paper, at: quote.page)
        reader.reveal(quote)
    }

    func addQuote(_ quote: Quote) {
        if !chat.quotes.contains(where: { $0.paperID == quote.paperID && $0.page == quote.page && $0.text == quote.text && $0.imageBox == quote.imageBox }) {
            chat.quotes.append(quote)
        }
        focusComposer += 1
        saveSoon()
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
        guard importProgress == nil else { error = "上一批论文还在导入，请稍候。"; return }
        let folder: UUID?
        if case .folder(let id) = shelf { folder = id } else { folder = nil }
        let store = files
        if attach, chat.attachments == [Paper.example.id], !chat.hasContent { newChat() }
        let destination = chat.id
        importProgress = "正在导入…"
        Task {
            defer { importProgress = nil }
            var imported = [Paper]()
            var failures = [String]()
            for (index, url) in pdfs.enumerated() {
                importProgress = "正在导入 \(index+1) / \(pdfs.count)　\(url.lastPathComponent)"
                do {
                    let paper = try await Task.detached(priority: .userInitiated) {
                        try store.ingest(url, folder: folder)
                    }.value
                    library.papers.append(paper)
                    imported.append(paper)
                } catch { failures.append(error.localizedDescription) }
            }
            if attach, destination == chat.id, let first = imported.first {
                chat.attachments += imported.map(\.id)
                show(first)
                focusComposer += 1
            } else if !attach && folder == nil { shelf = .all }
            save()
            if !failures.isEmpty { error = failures.joined(separator: "\n") }
        }
    }

    func reference(_ paper: Paper) -> Reference {
        return Reference(id: paper.id, title: paper.title, page: paper.id == reader.paperID ? reader.page : paper.page,
                         excerpt: (paper.characters ?? 2500) > Prompt.budget(count: chat.attachments.count))
    }

    func send(retry: Bool = false) {
        guard answering == nil else { return }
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
        answering = id
        partial = ""
        chatTask = Task {
            defer { answering = nil; partial = ""; chatTask = nil }
            do {
                let (prompt, images) = try await Task.detached {
                    let prompt = try Prompt.conversation(messages, files: store)
                    let images = try (messages.last?.quotes ?? []).filter { $0.imageBox != nil }
                        .map { try store.image(for: $0) }
                    return (prompt, images)
                }.value
                try Task.checkCancellation()
                let response = try await connection.answer(system: Prompt.chat, prompt: prompt, images: images) { text in
                    await MainActor.run { self.partial = text }
                }
                try Task.checkCancellation()
                if let i = library.chats.firstIndex(where: { $0.id == id }) {
                    library.chats[i].messages.append(Message(text: response, model: connection.label, papers: messages.last?.papers ?? []))
                    save()
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func translate(paper: Paper, whole: Bool = false, paragraph: Int? = nil) {
        guard translating == nil else { return }
        var pages = reader.pages
        let current = reader.page - 1
        let indices = whole ? Array(pages.indices) : [current]
        let connection = library.connection
        translating = paper.id
        translationProgress = "准备翻译…"
        translationTask = Task {
            defer { translating = nil; translationProgress = ""; translationTask = nil }
            do {
                for index in indices {
                    var pending = pages[index].indices.filter { i in
                        if let paragraph { return i == paragraph }
                        return pages[index][i].translation == nil
                    }
                    while !pending.isEmpty {
                        try Task.checkCancellation()
                        translationProgress = "正在翻译第 \(index+1) 页" + (whole ? " / \(pages.count)" : "")
                        var group: [String: String] = [:]
                        var size = 0
                        while let i = pending.first, size + pages[index][i].original.count < 5000 || group.isEmpty {
                            let original = pages[index][i].original
                            group[String(i)] = original
                            size += original.count
                            pending.removeFirst()
                        }
                        let request = try JSONEncoder().encode(group)
                        let response = try await connection.answer(system: Prompt.translate, prompt: String(decoding: request, as: UTF8.self))
                        try Task.checkCancellation()
                        let values = try Prompt.parseTranslations(response, keys: group.keys.compactMap(Int.init))
                        for (i, text) in values { pages[index][i].translation = text }
                        try files.save(pages, for: paper.id)
                        if reader.paperID == paper.id { reader.pages = pages }
                    }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
