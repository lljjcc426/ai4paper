import Testing
import Foundation
@testable import AI4Paper

@MainActor @Test func projectSurvivesRemovingAttachmentsArchivingAndBranchingInAnotherWindow() throws {
    let files = Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: files.root) }
    let first = try files.ingest(Assets.url("Example.pdf"), folder: nil)
    let second = try files.ingest(Assets.url("Example.pdf"), folder: nil)
    let original = Conversation(messages: [
        Message(text: "第一页", papers: [Reference(id: first.id, title: first.title, page: 1, excerpt: false)]),
        Message(text: "回答 A", model: "Test"), Message(text: "下一问"), Message(text: "回答 B", model: "Test")
    ], attachments: [second.id], reader: second.id, draft: "保留草稿")
    let old = Library(papers: [first, second], chats: [original])
    try JSONEncoder().encode(old).write(to: files.indexURL)
    let w = Workspace(files: files)
    #expect(w.chat.projectID == first.id)
    w.chat.attachments = []
    w.closeReader()
    w.editChat(original.id) { $0.pinned = true; $0.name = "均值" }
    w.newChat(in: first)
    let newID = w.chat.id
    #expect(newID != original.id && w.chat.messages.isEmpty)
    #expect(w.chat.attachments == [first.id] && w.chat.reader == first.id)
    w.newChat(in: first)
    #expect(w.chat.id == newID)
    let window = Workspace(sharing: w, chatID: original.id)
    window.archive(window.chat)
    #expect(w.chat.id == newID && window.chat.id == newID)
    let archived = try #require(w.library.chats.first { $0.id == original.id })
    #expect(archived.archived == true && archived.draft == "保留草稿" && archived.messages.count == 4)
    window.branch(archived, through: archived.messages[1].id)
    #expect(window.chat.branchedFrom == original.id && window.chat.projectID == first.id)
    #expect(window.chat.messages.map(\.text) == ["第一页", "回答 A"])
    #expect(window.chat.draft.isEmpty && window.chat.archived != true)
    #expect(w.chat.id == newID)
    w.show(second, attach: true)
    #expect(w.chat.projectID == first.id)
    w.show(second, attach: true, startNew: true)
    #expect(w.chat.projectID == second.id)
    #expect(window.chat.messages.count == 2)
    w.editChat(archived.id) { $0.unread = true }
    let relaunched = Workspace(files: files)
    let restored = try #require(relaunched.library.chats.first { $0.id == archived.id })
    #expect(restored.archived == true && restored.unread == true && restored.pinned == true && restored.title == "均值")
    relaunched.activate(archived.id)
    #expect(relaunched.chat.unread != true && relaunched.chat.draft == original.draft)
    relaunched.removeChat(original.id)
    #expect(!relaunched.library.chats.contains { $0.id == original.id })
    #expect(relaunched.library.papers.count == 2)
    #expect(relaunched.library.chats.contains { $0.branchedFrom == original.id })
}

@Test func memoryIsOptInAndExplicitMentionsAreScopedToASingleTurn() async throws {
    let id = UUID()
    let a = Conversation(messages: [Message(text: "青瓷 418")], draft: "未发草稿", name: "实验", projectID: id)
    let b = Conversation(messages: [Message(text: "测试位置")], name: "实验设置", projectID: id, archived: true)
    let current = Conversation(messages: [Message(text: "新问题")], projectID: id)
    let library = Library(chats: [current, a, b])
    #expect(library.memoryEnabled != true)
    #expect(library.references(to: "普通的实验设置", excluding: current.id).isEmpty)
    let blank = ChatRecord.allowed(library.chats, current: current.id, selected: [], memory: false)
    #expect(blank.isEmpty)
    let explicit = library.references(to: "请回顾会话「实验设置」和 @实验设置", excluding: current.id)
    #expect(explicit == [b.id])
    let records = ChatRecord.allowed(library.chats, current: current.id, selected: explicit, memory: false)
    let tools = ResearchTools(records: records)
    #expect(try await tools.call("read_chat", arguments: ["chat": 1]).contains("测试位置"))
    #expect(tools.definitions.map(\.name) == ["search_chats", "read_chat"])
    let all = ChatRecord.allowed(library.chats, current: current.id, selected: [], memory: true)
    #expect(all.count == 2 && !all.contains { $0.text.contains("未发草稿") || $0.explicit })
    let prompt = try Prompt.conversation(current.messages, papers: [])
    #expect(!prompt.contains("青瓷") && !prompt.contains("测试位置"))
}

@Test func attachmentToolsRetrievePagesOutsideInitialBudgetAndKeepEquations() async throws {
    let files = Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: files.root) }
    let paper = try files.ingest(Assets.url("Example.pdf"), folder: nil)
    let ref = Reference(id: paper.id, title: paper.title, page: 1, excerpt: true)
    let page = [Paragraph(original: String(repeating: "missing ", count: 600))]
    var pages = Array(repeating: page, count: 12)
    pages[8] = [Paragraph(original: "formula", role: .formula, equationNumber: "3", visual: VisualContent(latex: #"x_i+\alpha"#))]
    try files.saveReflow(pages, for: paper.id)
    let papers = try PaperText.load([ref], files: files)
    let initial = try Prompt.conversation([Message(text: "概括论文", papers: [ref])], papers: papers)
    #expect(initial.count < 25_000 && !initial.contains("alpha"))
    let tools = ResearchTools(papers: papers)
    let hits = try await tools.call("search_paper", arguments: ["query": "alpha"])
    #expect(hits.contains("[第 9 页]"))
    let read = try await tools.call("read_paper_page", arguments: ["paper": 1, "page": 9])
    #expect(read.contains(#"(3) x_i+\alpha"#))
    await #expect(throws: ReadingError.self) { try await tools.call("web_search", arguments: ["queries": ["private"]]) }
}

@Test func toolArgumentsAreReassembledByCallAndPublicSummariesStaySeparate() throws {
    var gpt = ModelResponse(claude: false)
    try gpt.consume(#"data: {"choices":[{"delta":{"reasoning_summary":"查找出处","reasoning_content":"private","tool_calls":[{"index":0,"id":"a","function":{"name":"search_paper","arguments":"{\"query\":"}},{"index":1,"id":"b","function":{"name":"read_chat","arguments":"{\"chat\":1}"}}]}}]}"#)
    try gpt.consume(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"loss\"}"}}]},"finish_reason":"tool_calls"}]}"#)
    #expect(try gpt.finish().isEmpty)
    #expect(gpt.calls.map(\.id) == ["a","b"])
    #expect(gpt.summary == "查找出处")
    #expect(try gpt.calls[0].input()["query"] as? String == "loss")
    var claude = ModelResponse(claude: true)
    try claude.consume(#"data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"a","name":"read_chat","input":{}}}"#)
    try claude.consume(#"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"chat\":1}"}}"#)
    try claude.consume(#"data: {"type":"message_stop"}"#)
    #expect(try claude.finish().isEmpty)
    #expect(try claude.calls[0].input()["chat"] as? Int == 1)
    #expect((claude.assistantTurn["content"] as? [JSONObject])?.first?["id"] as? String == "a")
}
