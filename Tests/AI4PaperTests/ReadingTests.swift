import Testing
import Foundation
@testable import AI4Paper

@Test func paragraphBoundariesAndHyphenation() {
    func row(_ value: String, _ y: CGFloat, _ width: CGFloat, h: CGFloat = 10) -> PDFText.Line {
        PDFText.Line(text: value, box: CGRect(x: 60, y: y, width: width, height: h))
    }
    let lines = [row("Abstract", 500, 47, h: 12), row("Our experi-", 486, 320),
                 row("ment has two conditions.", 474, 177), row("They are equally likely.", 462, 220)]
    #expect(PDFText.paragraphs(lines) == ["Abstract", "Our experiment has two conditions.", "They are equally likely."])
}

@Test func selectedPageIsRetainedInLongPapers() {
    let sample = ["introduction", "motivation", "other examples", "figure", "summary"]
    let context = Prompt.excerpt(sample, budget: 13, focus: [4], query: "figure")
    #expect(context.contains("[第 4 页]\nfigure"))
    #expect(!context.contains("other examples"))
}

@Test func translationOrderAndMissingParagraphs() throws {
    let response = "上文\n{\"2\":\"结论\",\"1\":\"方法\"}\n"
    let parsed = try Prompt.parseTranslations(response, keys: [1, 2])
    #expect(parsed[1] == "方法")
    // A partial response keeps the valid pairs for the retry.
    #expect(try Prompt.parseTranslations(response, keys: [1, 2, 3]) == parsed)
    #expect(throws: ReadingError.self) { try Prompt.parseTranslations("not JSON", keys: [0]) }
}

@Test func messageReferencesStayLocalToTheQuestion() throws {
    let source = Paper.example
    let quote = Quote(paperID: source.id, title: source.title, page: 2, endPage: 2, text: "A simple control")
    let message = Message(text: "解释一下", quotes: [quote])
    let context = try Prompt.conversation([message], files: Papers())
    #expect(context.contains("第 2 页\nA simple control"))
    #expect(!context.contains("checkerboard"))
    #expect(message.answerSources.map(\.id) == [source.id])
}

@Test func selectedSymbolIsDistinctFromItsEquationAndPreviousTurn() throws {
    let source = Paper.example
    let equation = #"L=a+\alpha b"#
    var selection = Quote(paperID: source.id, title: source.title, page: 2, endPage: 2, text: equation,
                          imageBox: CGRect(x: 10, y: 45, width: 100, height: 40), equation: equation, equationNumber: "3")
    let previous = Message(text: "解释整式", quotes: [selection])
    selection.text = "α"
    let current = Message(text: "这是什么？", quotes: [selection])
    let prompt = try Prompt.conversation([previous, current], files: Papers())
    #expect(prompt.contains("公式（3）（附图 1）\n本轮仅选中：α\n所在完整公式（仅供定位）：\(equation)"))
    #expect(current.papers.isEmpty)
}

@Test func streamingFormats() throws {
    var chat = ModelResponse(claude: false)
    try chat.consume(#"data: {"choices":[{"delta":{"content":"一"}}]}"#)
    try chat.consume("data:[DONE]")
    #expect(try chat.finish() == "一")
    var messages = ModelResponse(claude: true)
    try messages.consume(#"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"二"}}"#)
    try messages.consume(#"data: {"type":"message_stop"}"#)
    #expect(try messages.finish() == "二")
}

@Test func interruptedReplyIsNotAnAnswer() throws {
    var reply = ModelResponse(claude: false)
    try reply.consume(#"data: {"choices":[{"delta":{"content":"尚未完成"}}]}"#)
    #expect(throws: ReadingError.self) { try reply.finish() }
}

@Test func compatibleServerMayReturnMultilineJSON() throws {
    var reply = ModelResponse(claude: false)
    try reply.consume("{")
    try reply.consume(#""choices":[{"message":{"content":"分行回复"}}]"#)
    try reply.consume("}")
    #expect(try reply.finish() == "分行回复")
}

@Test func translationPreservesNumbersCitationsAndTermsWithoutCountingChineseWords() {
    let source = TranslationText(Paragraph(original: "What is x_{t} in one study [2, 7] of 1,011 samples?"))
    #expect(source.text == "What is ⟦1⟧ in one study ⟦2⟧ of 1,011 samples?")
    #expect(source.restore("一项包含 1011 个样本的研究 ⟦2⟧ 中，⟦1⟧ 是什么？") == "一项包含 1011 个样本的研究 [2, 7] 中，x_{t} 是什么？")
    #expect(source.restore("⟦1⟧ 来自 1012 个样本 ⟦2⟧。") == nil)
    #expect(source.restore("⟦1⟧ 来自 1011 个样本。") == nil)
    let template = TranslationText(Paragraph(original: "ex_001 — Is {X/Y} visible?", role: .tableRow))
    #expect(template.restore("⟦1⟧ — ⟦2⟧ 是否可见？") == "ex_001 — {X/Y} 是否可见？")
}

@Test func bibliographySkipsFullAndIndividualTranslationButKeepsInlineCitations() throws {
    let pages = [[Paragraph(original: "See [8] for the baseline.", role: .body),
                  Paragraph(original: "References", role: .heading),
                  Paragraph(original: "[8] A. Lee. A baseline, November 2023a.", role: .reference)],
                 [Paragraph(original: "R. Chen. A second study. 2024.", role: .reference),
                  Paragraph(original: "Appendix", role: .heading)]]
    let batch = try #require(TranslationBatch.plan(pages).first)
    #expect(batch.sources.map(\.text) == ["See ⟦1⟧ for the baseline.", "References", "Appendix"])
    #expect(batch.sources[0].restore("基线见 ⟦1⟧。") == "基线见 [8]。")
    #expect(TranslationBatch.plan(pages, only: .init(page: 0, block: 2)).isEmpty)
    #expect(TranslationBatch.plan(pages, only: .init(page: 1, block: 0)).isEmpty)
}

@Test func translationPreservesTuplesSignsAndCompoundRadicalsAsUnits() {
    let expression = "Y_{i} = √β̄_{i}F(X_{i}) + √(1−β̄_{i})ϵ"
    let source = TranslationText(Paragraph(original: "For (X_{i}, Y_{j}), set A^{′} = [A, 1] and b=−D, where D = 10^{5}. Then \(expression)."))
    #expect(source.literals == ["(X_{i}, Y_{j})", "A^{′} = [A, 1]", "b=−D", "D = 10^{5}", expression])
    #expect(source.restore("给定 ⟦1⟧，取 ⟦2⟧ 和 ⟦3⟧，其中 ⟦4⟧。于是 ⟦5⟧。")?.contains(expression) == true)
}

@Test func numericTensorWordsDoNotExcuseMissingOrChangedNumbers() {
    let input = TranslationText(Paragraph(original: "Fill 2 rows with ones and 3 columns with zeros."))
    #expect(input.restore("将 2 行填为全 1，将 3 列填为全 0。") != nil)
    #expect(input.restore("将 2 行填为全 1，将 4 列填为全 0。") == nil)
    #expect(input.restore("将 2 行填为全 1，将列填为全 0。") == nil)
    #expect(input.restore("将 2 行填为全 1，将 3 列填为全 1。") == nil)
}

@Test func cachedReferenceTitlesDoNotAffectProgressOrAppendixTranslation() throws {
    var pages = [[Paragraph(original: "Results", translation: "结果", role: .heading),
                  Paragraph(original: "Abstract reasoning. 2024.", translation: "旧题名", role: .reference)],
                 [Paragraph(original: "1. Doe. Another entry.", role: .reference),
                  Paragraph(original: "Supplementary data", role: .body)]]
    #expect(ReflowSummary(pages).translated == 1)
    #expect(ReflowSummary(pages).total == 2)
    let batch = try #require(TranslationBatch.plan(pages).first)
    #expect(batch.positions == [.init(page: 1, block: 1)])
    let instruction = batch.instruction(title: "An example", pages: pages)
    #expect(!instruction.contains("旧题名") && !instruction.contains("Abstract reasoning"))
    #expect(batch.apply([0: "补充数据"], to: &pages) == 0)
    #expect(pages[0][1].translation == "旧题名" && pages[1][0].translation == nil)
    #expect(ReflowSummary(pages).complete && TranslationBatch.plan(pages).isEmpty)
}

@Test func naturalChineseUnitsMustRepresentTheSameQuantity() {
    let input = TranslationText(Paragraph(original: "We use 72 million examples and 1.5 billion parameters."))
    #expect(input.restore("我们使用 7200 万个样本和 15 亿个参数。") != nil)
    #expect(input.restore("我们使用 720 万个样本和 15 亿个参数。") == nil)
    #expect(input.restore("我们使用 72 个样本和 1.5 个参数。") == nil)
}
