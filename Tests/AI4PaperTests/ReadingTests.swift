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
    #expect(throws: ReadingError.self) { try Prompt.parseTranslations(response, keys: [1, 2, 3]) }
}

@Test func messageReferencesStayLocalToTheQuestion() throws {
    let source = Paper.example
    let quote = Quote(paperID: source.id, title: source.title, page: 2, endPage: 2, text: "A simple control")
    let message = Message(text: "解释一下", quotes: [quote])
    let context = try Prompt.conversation([message], files: Papers())
    #expect(context.contains("第 2 页\nA simple control"))
    #expect(!context.contains("checkerboard"))
}

@Test func streamingFormats() throws {
    let chat = #"{"choices":[{"delta":{"content":"一"}}]}"#
    let messages = #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"二"}}"#
    #expect(try Connection.decodeChunk(chat, claude: false) == "一")
    #expect(try Connection.decodeChunk(messages, claude: true) == "二")
}
