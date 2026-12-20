import Testing
import CryptoKit
import Foundation
import Security
@testable import AI4Paper

@Test(.enabled(if: SecureEnclave.isAvailable))
func deviceKeySurvivesReopenAndCannotMoveBetweenEndpoints() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let vault = DeviceKeys(directory: folder)
    var api = Provider.openAI.preset
    let scope = api.credentialScope
    let value = UUID().uuidString
    let migrated = try vault.read(scope) { value }
    #expect(migrated == value)
    let file = vault.file(for: scope)
    let bytes = try Data(contentsOf: file)
    #expect(bytes.range(of: Data(value.utf8)) == nil)
    #expect(bytes.range(of: Data(api.base.utf8)) == nil)
    #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)

    api.effort = "high"
    api.model = "other-model"
    let reopened = DeviceKeys(directory: folder)
    #expect(try reopened.read(api.credentialScope) { "unexpected" } == value)
    api.base = "https://example.invalid/v1"
    #expect(reopened.hasKey(for: api.credentialScope) == nil)
    try bytes.write(to: reopened.file(for: api.credentialScope))
    #expect(throws: ReadingError.self) { try reopened.read(api.credentialScope) { "unexpected" } }

    let replacement = UUID().uuidString
    try reopened.save(replacement, for: scope)
    #expect(try vault.read(scope) { value } == replacement)
    try reopened.save("", for: scope)
    #expect(try vault.read(scope) { value } == "")
}

@Test func keychainAccessDoesNotPromptAndRestoresInteractionOnError() throws {
    var before: DarwinBoolean = false
    var during: DarwinBoolean = true
    var after: DarwinBoolean = false
    #expect(SecKeychainGetUserInteractionAllowed(&before) == errSecSuccess)
    #expect(throws: ReadingError.self) {
        try KeyStore.withoutPrompt {
            #expect(SecKeychainGetUserInteractionAllowed(&during) == errSecSuccess)
            throw ReadingError("Cancelled")
        }
    }
    #expect(SecKeychainGetUserInteractionAllowed(&after) == errSecSuccess)
    #expect(!during.boolValue)
    #expect(before.boolValue == after.boolValue)
}

@Test func projectionRetainsInitialValuesAndChangesAmongLongFollowUps() async throws {
    let attachments = [UUID(), UUID()]
    var messages = [Message]()
    for n in 1...29 {
        let question = switch n {
        case 1: "比较这两份实验记录"
        case 3: "初始 β=0.45，M=13。"
        case 6: "底稿金丝雀 G-791"
        case 11: "更正：M 改为 22。"
        default: "第 \(n) 次比较，按更正后的值概括结论"
        }
        messages.append(Message(text: question))
        messages.append(Message(text: String(repeating: "重复的实验细节与无关结论。", count: 60), model: "test"))
    }
    let projection = Prompt.history(messages[...], query: "两个实验变更前后分别是多少？", attachments: attachments)
    #expect(projection.visible.count <= 3100)
    #expect(projection.visible.contains("β=0.45") && projection.visible.contains("M=13"))
    #expect(projection.visible.contains("M 改为 22") && projection.visible.contains("第 29 次"))
    #expect(!projection.visible.contains("G-791"))
    let tools = ResearchTools(history: projection.originals)
    let result = try await tools.call("search_history", arguments: ["turn": 6])
    #expect(result.contains("底稿金丝雀 G-791") && !result.contains("第 7 次"))
    #expect(!tools.definitions.contains { $0.name == "read_chat" })
}

@Test func numberedEquationsPreserveAttachmentOrderAndAllRequestedNumbers() async throws {
    let a = Reference(id: UUID(), title: "A", page: 1, excerpt: true)
    let b = Reference(id: UUID(), title: "B", page: 2, excerpt: true)
    let dense = String(repeating: "evidence ", count: 95)
    let first = PaperText(ref: a, pages: ["(2) A-only", "(8) f(x)"])
    let second = PaperText(ref: b, pages: [dense + "\n(8) B-eight", "(2) B-two\n" + dense, "(14) B-fourteen"])
    let query = "比较式（2）、（8）和（14），以及式（2）"
    let keys = Prompt.equationKeys(query)
    #expect(keys == ["(2) ", "(8) ", "(14) "])
    let result = try await ResearchTools(papers: [first,second]).call("search_paper", arguments: ["paper": 2, "query": query])
    #expect(result.contains("附件 2") && !result.contains("A-only"))
    #expect(result.contains("B-eight") && result.contains("B-two") && result.contains("B-fourteen"))
    let bare = PaperText.search([first,second], query: "(8)", paper: 2)
    #expect(bare.contains("[第 1 页]") && !bare.contains("B-two"))
    let old = Message(text: "请读", papers: [a,b])
    let visible = Prompt.history([old][...], query: "比较", attachments: [b.id,a.id]).visible
    #expect(visible.contains("P1 A") && visible.contains("P2 B"))
}

@Test func comparisonIncludesEquationsAndTheRightTableInEachPaper() {
    let long = String(repeating: "Introduction ", count: 150)
    let table = "TABLE IV ABLATION STUDY\n[表头] Method | Score\n[表格转写] Fixed | 42.1\n[表格转写] Tuned | 44.5"
    let pages = [long, "(9) -D(x) = E(y)", "Table 4: Another dataset\n[表头] Rate\n[表格转写] 98.7", table]
    let excerpt = Prompt.excerpt(pages, budget: 650, focus: [1], query: "核对式（9）与表 IV 的数据")
    #expect(excerpt.contains("[第 2 页]\n(9) -D(x)") && excerpt.contains("[第 4 页]\nTABLE IV"))
    #expect(excerpt.contains("Method|Score") && excerpt.contains("Tuned|44.5") && !excerpt.contains("98.7"))
}

@Test func pageLinksRetainSamePageInTwoFilesAndSupportOlderAnswers() {
    let links = PageCitation.parse("[ P2 第6页] [P1 第 6 页] [附件 2，第 6 页] [第 4–5 页]")
    #expect(links == [.init(paper: 2, page: 6), .init(paper: 1, page: 6),
                      .init(paper: nil, page: 4), .init(paper: nil, page: 5)])
}

@Test func modelPreferencesRespectProviderEffortsAndWindows() {
    let option = ChatModel(id: "demo", name: "Demo", efforts: ["low","medium"], recommended: "medium",
                           isDefault: true, window: 80000, maximum: 120000, effectivePercent: 95)
    var choice = Provider.chatGPT.preset
    #expect(choice.resolved([option]).model == "demo")
    choice.effort = "high"
    choice.window = 180000
    #expect(choice.resolved([option]).effort == "medium")
    #expect(choice.resolved([option]).window == nil)
    choice.effort = "low"
    choice.window = 120000
    #expect(choice.resolved([option]).window == 120000)
    #expect(choice.resolved([option]).effort == "low")
    #expect(Provider.custom.preset.resolved([option]) == Provider.custom.preset)
}

@Test func apiEffortFollowsTheConnectionAndUsesTheProvidersRequestFormat() throws {
    var api = Provider.openAI.preset
    api.model = "gpt-6-demo"
    #expect(api.apiEfforts == ["low", "medium", "high", "xhigh", "max"])
    #expect(api.apiPayload["reasoning_effort"] == nil)
    api.effort = "high"
    let saved = try JSONDecoder().decode(Connection.self, from: JSONEncoder().encode(api))
    #expect(saved.resolved([]).apiPayload["reasoning_effort"] as? String == "high")
    #expect(Provider.chatGPT.preset.apiEfforts.isEmpty)

    for provider in [Provider.custom, .gemini, .deepSeek, .anthropic, .openRouter] {
        var connection = provider.preset
        #expect(connection.apiEfforts.contains("high"))
        connection.effort = "high"
        let payload = connection.apiPayload
        if provider == .openRouter || provider == .anthropic {
            let field = provider == .openRouter ? "reasoning" : "output_config"
            #expect((payload[field] as? [String: String])?["effort"] == "high")
            #expect(payload["reasoning_effort"] == nil)
        } else {
            #expect(payload["reasoning_effort"] as? String == "high")
        }
    }
}

@Test func webAccessFollowsThisQuestionNotLastTurnOrEffort() {
    #expect(WebPolicy("解释这一页", fastest: true).enabled)
    #expect(WebPolicy("解释这一页", fastest: false) == .automatic)
    for request in ["请联网核对", "只根据论文解释图一，再上网查官网", "search the web for a source"] {
        #expect(WebPolicy(request, fastest: true) == .required)
    }
    for request in ["不要联网", "不需要联网，帮我找附件", "仅根据两份附件回答", "Do not browse the web"] {
        #expect(WebPolicy(request, fastest: false) == .offline)
        #expect(!WebPolicy(request, fastest: true).enabled)
    }
    let offline = ResearchTools(planning: true)
    #expect(ResearchTools.external.isDisjoint(with: offline.definitions.map(\.name)))
}

@MainActor @Test func checklistKeepsModelUpdatesAndDoesNotMarkInterruptedTasksDone() throws {
    let run = PendingReply(model: "Test")
    let tools = ResearchTools(planning: true)
    run.receive(tools.activity("update_plan", ["tasks": [["title": "读取原文", "state": "completed"],
                                                         ["title": "核验数值", "state": "running"]]]))
    let live = ReadingProgress(run.activity, current: run.status)
    run.receive(.plan(live.tasks)) // Redelivery of the same snapshot.
    #expect(run.activity.planChanges?.count == 1)
    #expect(live.completed == 1 && live.tasks.last?.state == .running)
    let saved = try JSONEncoder().encode(run.finish(interrupted: true))
    let restored = ReadingProgress(try JSONDecoder().decode(AnswerActivity.self, from: saved))
    #expect(restored.tasks.last == ReadingTask("核验数值", .unfinished))
    let old = AnswerActivity(steps: ["整理上下文","模型思考中","搜索网页 · source","工具未完成 · 超时","模型正在整理资料"])
    let trace = ReadingProgress(old)
    #expect(trace.tasks.isEmpty && trace.failed.contains(.web))
    #expect(trace.traces[.web]?.first == "搜索网页 · source")
}
