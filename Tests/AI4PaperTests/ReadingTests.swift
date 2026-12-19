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

@Test func bibliographyKeepsAuthorsAndPublicationDataLocal() {
    let entry = TranslationText(Paragraph(original: "Ada Doe. 2025b. Learning representations. In CVPR, 2025.", role: .reference))
    let numbered = TranslationText(Paragraph(original: "[8] A. Yu. Accuracy in robotics. IEEE Transactions, 2025.", role: .reference))
    #expect(numbered.text == "Accuracy in robotics")
    #expect(numbered.restore("Accuracy in robotics") == nil)
    #expect(entry.text == "Learning representations")
    #expect(entry.restore("学习表征") == "Ada Doe. 2025b. 学习表征. In CVPR, 2025.")
}
