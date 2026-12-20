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
    let reading = w.reader
    w.closeReader()
    #expect(w.opened == nil && w.paperToReopen?.id == second.id)
    w.show(try #require(w.paperToReopen))
    #expect(w.reader === reading && w.opened?.id == second.id)
    #expect(w.chat.draft == original.draft && w.chat.attachments.isEmpty)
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
    #expect(try await tools.call("search_paper", arguments: ["query": "α"]).contains("[第 9 页]"))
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

@Test func naturalRecallRequiresOneTargetAndARequestForOtherChats() {
    let parent = Conversation(messages: [Message(text: "only in the message")], name: "Vision-X 的损失权重讨论", archived: true)
    let branch = Conversation(messages: parent.messages, name: "分叉 · " + parent.title, branchedFrom: parent.id)
    let other = Conversation(messages: [Message(text: "Vision-X 的损失权重讨论")], name: "关系矩阵消融", archived: true)
    var library = Library(chats: [parent, branch, other])
    let current = UUID()
    let query = "还记得之前归档的那次聊 Vision-X 损失权重的对话吗？帮我查当时的代号。"
    #expect(library.references(to: query, excluding: current) == [parent.id])
    #expect(library.references(to: "帮我查找上次那条关系矩阵消融的归档会话", excluding: current) == [other.id])
    #expect(library.references(to: "上次讨论 Vision-X 损失权重的分叉会话", excluding: current) == [branch.id])
    for plain in ["Vision-X 的损失权重讨论", "我之前在本会话里讨论过 Vision-X 的损失权重吗？",
                  "不要读取归档会话「关系矩阵消融」", "别读取 @关系矩阵消融", "之前归档的那次聊文本损失权重的对话",
                  "在归档会话里帮我找代号", "请看 @关系矩阵消融实验"] {
        #expect(library.references(to: plain, excluding: current).isEmpty)
    }
    var duplicate = parent
    duplicate.id = UUID()
    library.chats.append(duplicate)
    #expect(library.references(to: query, excluding: current).isEmpty)
    #expect(library.references(to: "@Vision-X 的损失权重讨论", excluding: current).isEmpty)
}

@Test func searchableHistoryRestoresOmittedEvidenceWithoutOpeningOtherChats() async throws {
    let turns = (1...10).flatMap { i in
        [Message(text: "question \(i)"), Message(text: "answer \(i) " + String(repeating: "普通句子。", count: 185) +
            (i == 4 ? "local-marker 517" : ""), model: "Test")]
    }
    let history = Prompt.history(turns[...], query: "继续")
    #expect(history.visible.contains("question 1\n") && history.visible.contains("question 10"))
    #expect(!history.visible.contains("local-marker") && history.visible.count < 6400)
    let tools = ResearchTools(history: history.omitted)
    #expect(tools.definitions.map(\.name) == ["search_history"])
    let result = try await tools.call("search_history", arguments: ["query": "local-marker"])
    #expect(result.contains("517") && result.contains("第 4 轮"))
}

@Test func paperSearchKeepsCrossPageSectionsTableHeadersAndBilingualMatches() async throws {
    let ref = Reference(id: UUID(), title: "Test", page: 2, excerpt: true)
    let pages = ["A METHODS\nPreliminary results.", "B INFERENCE DETAILS\nTwo stages.", "A final step.\nC RESULTS\nUnrelated."]
    let paper = PaperText(ref: ref, pages: pages, translations: [[], ["推理细节", "两个阶段"], ["最后一步"]], headings: ["B INFERENCE DETAILS", "C RESULTS"])
    var run = ToolRun(ResearchTools(papers: [paper]))
    let result = try await run.call("search_paper", arguments: ["query": "Inference Details"])
    #expect(result.contains("[第 2 页]") && result.contains("[第 3 页]") && result.contains("A final step.") && !result.contains("Unrelated"))
    let duplicate = try await run.call("search_paper", arguments: ["query": "Inference Details"])
    #expect(duplicate.contains("#1") && !duplicate.contains("Two stages"))
    let chinese = try await run.call("search_paper", arguments: ["query": "两个阶段"])
    #expect(chinese.contains("Two stages.") && !chinese.contains("两个阶段"))
    let table = PaperText(ref: ref, pages: ["[表头] 方法 | 准确率\n[表格转写] XModel | 92.7"], translations: [["", "方法 | 准确率"]])
    let row = PaperText.search([table], query: "XModel")
    #expect(row.contains("准确率") && row.contains("92.7"))
}

@MainActor @Test func readChatLinksToTheReferencedPaperAndRecordsRealUsage() throws {
    let cited = Reference(id: UUID(), title: "Source", page: 6, excerpt: true)
    let current = Reference(id: UUID(), title: "Open PDF", page: 6, excerpt: true)
    let record = ChatRecord(title: "Archive", text: "Previous text", explicit: true, sources: [cited])
    let question = Message(text: "翻一下归档的会话", papers: [current])
    let tools = ResearchTools(records: [record])
    let pending = PendingReply(model: "Model")
    let item: JSONObject = ["type": "mcp_tool_call", "tool": "read_chat", "arguments": ["chat": 1]]
    let read = try #require(Codex.progress(["type": "item.started", "item": item], tools: tools))
    pending.receive(read)
    #expect(pending.citationSources(for: question).map(\.id) == [cited.id])
    pending.receive(tools.activity("search_paper", ["query": "figure"]))
    #expect(pending.citationSources(for: question).map(\.id) == [cited.id, current.id])
    #expect(!tools.action("list_resources", [:]).contains("网页"))
    let usage = ["input_tokens": 700, "cached_input_tokens": 500, "output_tokens": 60]
    pending.receive(try #require(Codex.progress(["type": "turn.completed", "usage": usage], tools: tools)))
    #expect(pending.activity.usage?.cached == 500 && pending.activity.usage?.input == 700)
}

@Test func formulaQuestionFindsTheNumberBeyondAPagePrefix() throws {
    let padding = String(repeating: "other text ", count: 850)
    let paper = PaperText(ref: Reference(id: UUID(), title: "X", page: 1, excerpt: true),
                          pages: ["Start", padding + "\n(12) a=b+c\nwhere b is a coefficient."])
    let prompt = try Prompt.conversation([Message(text: "第 2 页公式（12）的 b 是什么？")], papers: [paper])
    #expect(prompt.contains("(12) a=b+c") && prompt.contains("coefficient") && prompt.count < 1200)
}

@MainActor @Test func readingDoesNotCreateTasksOrReorderProjects() throws {
    let files = Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: files.root) }
    var first = try files.ingest(Assets.url("Example.pdf"), folder: nil)
    let second = try files.ingest(Assets.url("Example.pdf"), folder: nil)
    first.added = second.added.addingTimeInterval(-60)
    let blanks = [first, second].map { Conversation(attachments: [$0.id], reader: $0.id) }
    try JSONEncoder().encode(Library(papers: [first, second], chats: blanks)).write(to: files.indexURL)
    let w = Workspace(files: files)
    #expect(w.opened?.id == first.id && w.library.chats.isEmpty)
    w.show(second, attach: true, startNew: true)
    w.show(first, attach: true, startNew: true)
    #expect(w.library.projects.map(\.id) == [second.id, first.id])
    #expect(w.library.chats.isEmpty)
    w.library.moveProject(first.id, to: second.id, after: false)
    w.newChat(in: second)
    #expect(w.library.chats.isEmpty)
    w.chat.draft = "要保留的草稿"
    w.show(first, attach: true, startNew: true)
    w.save()
    let restored = Workspace(files: files)
    #expect(restored.library.projects.map(\.id) == [first.id, second.id])
    #expect(restored.library.chats.map(\.draft) == ["要保留的草稿"])
    #expect(restored.opened?.id == first.id)
    restored.show(second, attach: true, startNew: true)
    #expect(restored.chat.draft == "要保留的草稿")
    #expect(restored.library.chats.count == 1)
}
