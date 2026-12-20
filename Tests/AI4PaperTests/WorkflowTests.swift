import Foundation
import PDFKit
import Testing
@testable import AI4Paper

private func temporaryStore() -> Papers {
    Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent("AI4Paper-test-\(UUID())"))
}

@Test func retainShortLastLineOfTitle() {
    let title = PDFText.title([
        .init(text: "A Study of Foundation", box: CGRect(x: 87, y: 691, width: 436, height: 23)),
        .init(text: "Models", box: CGRect(x: 87, y: 672, width: 63, height: 23)),
        .init(text: "Research Group", box: CGRect(x: 87, y: 657, width: 95, height: 11))
    ])
    #expect(title == "A Study of Foundation Models")
}

@Test func promptPrioritizesExplicitPageOverOpenPage() {
    let pages = (1...12).map { "body-\($0) is on this page" }
    let result = Prompt.excerpt(pages, budget: 32, focus: [1], query: "解释第 10 页的图")
    #expect(result.contains("[第 10 页]\nbody-10"))
    let chapter = Prompt.excerpt(pages, budget: 32, focus: [2], query: "第 10 章讲了什么")
    #expect(chapter.contains("[第 2 页]\nbody-2"))
}

@Test func croppedAndRotatedPageKeepsTheSelectedDiagram() throws {
    let files = temporaryStore()
    defer { try? FileManager.default.removeItem(at: files.root) }
    try FileManager.default.createDirectory(at: files.documents, withIntermediateDirectories: true)
    let clip = CGRect(x: 47, y: 287, width: 446, height: 151)
    for rotation in [0, 90, 180, 270] {
        let id = UUID()
        let document = try #require(PDFDocument(url: Assets.url("Example.pdf")))
        let page = try #require(document.page(at: 0))
        page.setBounds(CGRect(x: 25, y: 50, width: 490, height: 590), for: .cropBox)
        page.rotation = rotation
        try #require(document.write(to: files.url(id)))
        let q = Quote(paperID: id, title: "Example", page: 1, endPage: 1, text: "Figure", imageBox: clip)
        let image = try #require(NSBitmapImageRep(data: files.image(for: q, maxEdge: 446)))
        #expect(image.pixelsWide == (rotation % 180 == 0 ? 446 : 151))
        // All four corners inside the figure's pale blue background must remain inside it.
        for x in [14, image.pixelsWide - 15] {
            for y in [14, image.pixelsHigh - 15] {
                let color = try #require(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                #expect(color.blueComponent - color.redComponent > 0.025)
            }
        }
    }
}

@MainActor @Test func multipleOpenEventsAndRepeatedAttachment() async throws {
    let store = temporaryStore()
    defer { try? FileManager.default.removeItem(at: store.root) }
    try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
    let first = Assets.url("Example.pdf")
    let second = store.root.appendingPathComponent("另一篇.pdf")
    let pdf = try #require(PDFDocument(url: first))
    pdf.removePage(at: 1)
    try #require(pdf.write(to: second))
    let app = Workspace(files: store)
    app.importPDFs([first], attach: true)
    app.importPDFs([second], attach: true)
    while app.importProgress != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(app.error == nil)
    #expect(app.attachments.map(\.pageCount) == [2, 1])
    app.importPDFs([first], attach: true)
    while app.importProgress != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(app.attachments.map(\.pageCount) == [2, 1])
    #expect(app.library.papers.count == 2)
}

@MainActor @Test func draftsAndReadingPositionSurviveSwitchAndRestart() throws {
    let store = temporaryStore()
    defer { try? FileManager.default.removeItem(at: store.root) }
    let w = Workspace(files: store)
    let a = try store.ingest(Assets.url("Example.pdf"), folder: nil)
    w.library.papers = [a]
    w.show(a, attach: true)
    w.reader.go(to: 2)
    w.updatePaper(a.id) { $0.starred = true }
    w.chat.draft = "讲解第 2 页"
    let id = w.chat.id
    w.newChat()
    w.chat.draft = "另一段对话"
    w.activate(id)
    let reopened = Workspace(files: store)
    #expect(reopened.chat.draft == "讲解第 2 页")
    #expect(reopened.reader.page == 2)
    #expect(reopened.attachments.map(\.id) == [a.id])
    #expect(reopened.opened?.starred == true)
    #expect(reopened.library.chats.last?.draft == "另一段对话")
}

@Test func ligaturesKeepScientificNotation() {
    #expect(PDFText.normalize("ﬁt  x² + CO₂") == "fit x² + CO₂")
    #expect(PDFText.normalize("ﬁt\u{0}x²") == "fit�x²")
    #expect(PDFText.hasMissingGlyphs("v = \u{F8EE}"))
    #expect(!PDFText.hasMissingGlyphs("x² + CO₂"))
}

@MainActor @Test func droppedTranslationReturnsToItsParagraphAfterDeselection() async throws {
    let store = temporaryStore()
    defer { try? FileManager.default.removeItem(at: store.root) }
    let w = Workspace(files: store)
    let quote = Quote(paperID: Paper.example.id, title: Paper.example.title, page: 2, endPage: 2,
                      text: "中文引文", paragraph: 1, translated: true)
    w.selection = quote
    let item = w.dragProvider(for: quote)
    w.selection = nil
    w.reader.presentation = .minimized
    try #require(w.dropSelection(item))
    for _ in 0..<100 where w.chat.quotes.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(w.chat.quotes == [quote])
    #expect(w.reader.presentation == .floating)
    #expect(w.chat.draft.isEmpty)
    w.addQuote(quote)
    #expect(w.chat.quotes.count == 1)
    w.goTo(quote)
    #expect(w.reader.bilingual && w.reader.page == 2 && w.reader.paragraphTarget == 1)
    #expect(quote.location.contains("译文"))
    w.closeReader()
    #expect(w.reader.presentation == .split)
}

@MainActor @Test func switchingChatsDuringImportPreservesTheTarget() async throws {
    let store = temporaryStore()
    defer { try? FileManager.default.removeItem(at: store.root) }
    let w = Workspace(files: store)
    let id = w.chat.id
    w.importPDFs([Assets.url("Example.pdf")], attach: true)
    w.newChat()
    while w.importProgress != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(w.attachments.isEmpty && w.opened == nil)
    let target = try #require(w.library.chats.first { $0.id == id })
    #expect(target.hasContent)
    w.activate(id)
    #expect(w.attachments.count == 1)
    #expect(w.opened?.filename == "Example.pdf")
}

@MainActor @Test func independentRepliesAndCancellation() async throws {
    let store = temporaryStore()
    defer { try? FileManager.default.removeItem(at: store.root) }
    let w = Workspace(files: store)
    // An empty model name gives a deterministic local error without an external request.
    w.library.provider = .custom
    let first = w.chat.id
    w.chat.draft = "A"
    w.send()
    let pendingA = try #require(w.reply?.task)
    w.newChat()
    #expect(w.reply == nil)
    w.chat.draft = "B"
    w.send()
    let pendingB = try #require(w.reply?.task)
    pendingB.cancel()
    await pendingB.value
    await pendingA.value
    #expect(w.replyErrors[first]?.contains("模型 ID") == true)
    #expect(w.replyErrors[w.chat.id] == nil)
    #expect(w.chat.messages.map(\.text) == ["B"])
    #expect(w.replies.isEmpty)
}

@MainActor @Test func differentVersionsWithTheSameNameStaySeparate() async throws {
    let store = temporaryStore()
    defer { try? FileManager.default.removeItem(at: store.root) }
    try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
    let source = Assets.url("Example.pdf")
    let revised = store.root.appendingPathComponent(source.lastPathComponent)
    let pdf = try #require(PDFDocument(url: source))
    pdf.removePage(at: 0)
    try #require(pdf.write(to: revised))
    let w = Workspace(files: store)
    let folder = Folder(name: "测试")
    w.library.folders = [folder]
    w.shelf = .folder(folder.id)
    w.importPDFs([source, revised], attach: false)
    while w.importProgress != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(w.library.papers.map(\.pageCount) == [2, 1])
    #expect(w.library.papers.allSatisfy { $0.folder == folder.id })
    #expect(w.attachments == [.example])
}
