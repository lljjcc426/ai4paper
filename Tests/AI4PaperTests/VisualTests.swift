import Foundation
import Testing
import WebKit
@testable import AI4Paper

@Test func mergedHeadersAndCellsKeepMeasurementPrecision() {
    let printed = [["3.00", "4.25"], ["1,200"]]
    let text = "名称|分组 / 甲|分组 / 乙\n速度|3.00|4.25\n规模|1,200|↤"
    #expect(VisualBatch.grid(text, printed: printed)?.last == ["规模", "1,200", "↤"])
    #expect(VisualBatch.grid(text.replacing("3.00|4.25", with: "4.25|3.00"), printed: printed) == nil)
    #expect(VisualBatch.grid(text.replacing("3.00", with: "3.0"), printed: printed) == nil)
    #expect(VisualBatch.grid(text.replacing("↤", with: "1,200"), printed: printed) == nil)
    #expect(VisualBatch.grid(text.replacing("|↤", with: ""), printed: printed) == nil)
}

@Test func onlyMatchingOCRLabelsCoverTheOriginalImage() throws {
    let r = CGRect(x: 0.1, y: 0.4, width: 0.2, height: 0.04)
    let response = "1,2|Input image|输入图像\n1|Output|输出\n-|Scale|比例"
    let labels = try #require(VisualBatch.labels(response, lines: [
        .init(text: "Input", box: r), .init(text: "Image", box: r.offsetBy(dx: 0, dy: 0.1))
    ])?.labels)
    #expect(labels.map(\.boxes.count) == [2, 0, 0])
    #expect(labels.last?.translation == "比例")
}

@Test func mathGuideAndNumberedResponsesKeepDistinctAccents() {
    let hint = VisualBatch.equationGuide("´ f, \u{0060} f, x′")
    #expect(hint.contains(#"\acute \grave \prime"#))
    let batch = VisualBatch.formulas("@@3\n\\grave{f}\n@@1\n\\acute{f}", count: 3)
    #expect(batch.map { $0?.latex } == [#"\acute{f}"#, nil, #"\grave{f}"#])
}

@Test func visualTranslationResumesByRegionIndependentlyOfText() {
    let box = CGRect(x: 0, y: 20, width: 200, height: 38)
    let equation = Paragraph(original: "公式", role: .formula, box: box)
    let pages = [[Paragraph(original: "Sentence.", role: .body),
                  Paragraph(original: "图", role: .figure, box: box, visual: VisualContent(labels: [])), equation],
                 [equation, Paragraph(original: "表", role: .table, box: box)]]
    let jobs = VisualBatch.plan(pages)
    #expect(jobs.map(\.positions.count) == [2, 1])
    #expect(ReflowSummary(pages).total == 1)
    let retry = TranslationBatch.Position(page: 0, block: 1)
    #expect(VisualBatch.plan(pages, only: retry).first?.positions == [retry])
    #expect(VisualBatch.plan(pages, only: .init(page: 0, block: 0)).isEmpty)
}

@MainActor @Test func draggingSelectedTypesetMathKeepsTheSourceAndCrop() async throws {
    let store = Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: store.root) }
    let w = Workspace(files: store)
    let rect = CGRect(x: 65, y: 110, width: 240, height: 56)
    let latex = #"\frac{x_i}{y^2}"#
    let block = Paragraph(original: "公式", role: .formula, box: rect, equationNumber: "1",
                          visual: VisualContent(latex: latex))
    w.reader.bilingual = true
    w.reader.pages = [[Paragraph(original: "Text.", role: .body), block]]
    let view = ArticleView(paper: .example, workspace: w, reader: w.reader)
    let coordinator = view.makeCoordinator()
    let web = view.makeReader(coordinator: coordinator)
    defer { ArticleView.dismantleNSView(web, coordinator: coordinator) }
    for _ in 0..<150 where !coordinator.ready { try await Task.sleep(for: .milliseconds(20)) }
    try #require(coordinator.ready)
    let string = try await web.evaluateJavaScript("""
        const expr=document.querySelector('.expression math')
        const range=document.createRange()
        range.selectNodeContents(expr)
        getSelection().addRange(range)
        const data=new DataTransfer()
        expr.dispatchEvent(new DragEvent('dragstart',{dataTransfer:data,bubbles:true}))
        data.getData('text/plain')
        """)
    let text = try #require(string as? String)
    #expect(text == latex)
    let quote = try #require(w.articleDrag)
    #expect(quote.text == latex && quote.imageBox == rect && quote.paragraph == 1)
    w.selection = nil
    let item = NSItemProvider(object: text as NSString)
    try #require(w.dropSelection(item))
    _ = try await web.evaluateJavaScript("expr.dispatchEvent(new DragEvent('dragend',{bubbles:true}))")
    #expect(w.articleDrag == nil)
    for _ in 0..<100 where w.chat.quotes.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(w.chat.quotes == [quote] && w.chat.draft.isEmpty)
    w.reader.reveal(quote)
    #expect(w.reader.paragraphTarget == 1)
    let partial = try await web.evaluateJavaScript("""
        range.selectNodeContents(expr.querySelector('mi'))
        getSelection().removeAllRanges()
        getSelection().addRange(range)
        passageSelection().text
        """)
    #expect(partial as? String == "x")
    let indexed = try await web.evaluateJavaScript("""
        range.selectNodeContents(expr.querySelector('msub'))
        getSelection().removeAllRanges()
        getSelection().addRange(range)
        passageSelection().text
        """)
    #expect(indexed as? String == "x_{i}")
}

@Test func authorFootnotesStayOutsideMathContinuations() {
    var pages = [[Paragraph(original: "For parameter θof this", role: .body),
                  Paragraph(original: "^{†}Equal work^{∗}Correspondence", role: .body)],
                 [Paragraph(original: "network, x_{t}at step t is fixed.", role: .body)]]
    Reflow.joinContinuations(&pages)
    Reflow.reconcileScripts(&pages)
    #expect(pages[0][0].original == "For parameter θ of this network, x_{t} at step t is fixed.")
    #expect(pages[0][1].original == "^{†} Equal work ^{∗} Correspondence")
    #expect(pages[1].isEmpty)
}
