import Foundation
import AppKit
import CoreText
import Testing
@testable import AI4Paper

@Test func exponentAndIndexUseThePrintedBaseline() {
    let offset = NSAttributedString.Key(kCTBaselineOffsetAttributeName as String)
    let term = NSMutableAttributedString(string: "C = 104 and Is", attributes: [.font: NSFont.systemFont(ofSize: 10)])
    term.addAttributes([.font: NSFont.systemFont(ofSize: 7), offset: 3.4], range: NSRange(location: 6, length: 1))
    term.addAttributes([.font: NSFont.systemFont(ofSize: 7), offset: -1.5], range: NSRange(location: 13, length: 1))
    #expect(PDFText.scriptText(term) == "C = 10^{4} and I_{s}")
}

@Test func figureCaptionContinuesPastFontChangesAndStopsAboveBody() {
    func line(_ text: String, y: Double, h: Double) -> PDFText.Line {
        .init(text: text, box: CGRect(x: 80, y: y, width: 330, height: h))
    }
    let lines = [line("Fig. 3: The model uses two sets of poses.", y: 440, h: 15),
                 line("The final image preserves the reflection.", y: 428, h: 10),
                 line("the boundary for natural blending.", y: 383, h: 12),
                 line("1. First problem. The model sees only one surface.", y: 359, h: 12),
                 line("2. Another problem. The image is incomplete.", y: 347, h: 12)]
    let page = Reflow.layout(lines: lines, bounds: CGRect(x: 0, y: 0, width: 500, height: 800),
                             title: "A study", number: 7)
    var pages = [[Paragraph(original: "We smooth", role: .body)], page]
    Reflow.joinContinuations(&pages)
    #expect(pages[0].first?.original == "We smooth the boundary for natural blending.")
    #expect(pages[1].first?.original.hasSuffix("the reflection.") == true)
    #expect(pages[1].map(\.role) == [.caption, .body, .body])
}

@Test func resumeKeepsTerminologyAndDoesNotResendCompletedParagraphsForTranslation() throws {
    let pages = [[Paragraph(original: "Abstract. We present a model.", translation: "摘要。我们提出一种模型。"),
                  Paragraph(original: "A virtual view", translation: "虚拟视图")],
                 [Paragraph(original: "We use two virtual views.")]]
    let batch = try #require(TranslationBatch.plan(pages).first)
    #expect(batch.sources.map(\.text) == ["We use two virtual views."])
    let instruction = batch.instruction(title: "A study", pages: pages)
    #expect(instruction.contains("虚拟视图") && instruction.contains("我们提出一种模型"))
}

@Test func flowJoinsBrokenWordsAndKeepsOriginalPageRange() {
    var pages = [
        [Paragraph(original: "We compare two repre-", role: .body)],
        [Paragraph(original: "sentations of", role: .body)],
        [Paragraph(original: "Figure 1. Example", role: .caption),
         Paragraph(original: "the same image.", role: .body), Paragraph(original: "2 Results", role: .heading)],
        [Paragraph(original: "an independent section.", role: .body)]
    ]
    Reflow.joinContinuations(&pages)
    #expect(pages[0].first?.original == "We compare two representations of the same image.")
    #expect(pages[0].first?.endPage == 3)
    #expect(pages[2].map(\.role) == [.caption, .heading])
    #expect(pages[3].count == 1)
}

@Test func tableBesideTextKeepsRowsOutOfTheTranslation() {
    func line(_ text: String, x: Double, y: Double, width: Double) -> PDFText.Line {
        .init(text: text, box: CGRect(x: x, y: y, width: width, height: 11))
    }
    let lines = [line("Baseline 0.74", x: 365, y: 538, width: 105),
                 line("Ours 0.84", x: 365, y: 526, width: 105),
                 line("This section compares the methods on the same set of images.", x: 130, y: 590, width: 350),
                 line("The results indicate", x: 130, y: 550, width: 210),
                 line("Table 2: Scores", x: 355, y: 550, width: 120),
                 line("a clear improvement.", x: 130, y: 538, width: 210),
                 line("Reference 0.91", x: 365, y: 514, width: 105)]
    let grid = CGRect(x: 360, y: 510, width: 115, height: 39)
    let blocks = Reflow.layout(lines: lines, bounds: CGRect(x: 0, y: 0, width: 600, height: 800),
                               title: "A study", number: 3, analysis: PageAnalysis(tables: [grid]))
    #expect(blocks.map(\.role) == [.body, .caption, .table, .body])
    #expect((blocks[2].box?.maxY ?? .infinity) <= 550)
    #expect(blocks.last?.original == "The results indicate a clear improvement.")
    #expect(!blocks.contains { $0.original.contains("0.74") })
}

@Test func shortLastLineBelongsToTheCaptionAboveATableWithoutGridLines() {
    func line(_ text: String, y: Double, width: Double) -> PDFText.Line {
        .init(text: text, box: CGRect(x: 130, y: y, width: width, height: 8))
    }
    let lines = [line("Table S1: Comparison of results on the entire", y: 675, width: 346),
                 line("scene.", y: 664, width: 40),
                 line("Method Score", y: 638, width: 240),
                 line("Baseline 16.90", y: 626, width: 240),
                 line("Ours 17.95", y: 614, width: 240)]
    let blocks = Reflow.layout(lines: lines, bounds: CGRect(x: 0, y: 0, width: 600, height: 800),
                               title: "A study", number: 3)
    #expect(blocks.map(\.role) == [.caption, .table])
    #expect(blocks.first?.original.hasSuffix("entire scene.") == true)
}

@Test func translationRunsAcrossPagesAndResumesByBlock() {
    let pages = [
        [Paragraph(original: "An experiment", translation: "一项实验", role: .title),
         Paragraph(original: "A. Author", role: .author), Paragraph(original: "Introduction", role: .heading)],
        [Paragraph(original: "Diagram", role: .figure, box: CGRect(x: 5, y: 5, width: 20, height: 20)),
         Paragraph(original: "Figure 1. Example.", role: .caption), Paragraph(original: "Next section", role: .body)]
    ]
    let batches = TranslationBatch.plan(pages, limit: 30)
    #expect(batches.count == 2)
    #expect(batches.first?.sources.map(\.text) == ["Introduction", "Figure 1. Example."])
    #expect(batches.last?.positions == [.init(page: 1, block: 2)])
    #expect(ReflowSummary(pages).translated == 1)
    #expect(ReflowSummary(pages).total == 4)
    let retry = TranslationBatch.plan(pages, only: .init(page: 0, block: 0))
    #expect(retry.first?.sources.first?.text == "An experiment")
}

@Test func bylineIsCollapsedAndReferencesDoNotBecomeHeadings() {
    func line(_ text: String, y: Double) -> PDFText.Line {
        .init(text: text, box: CGRect(x: 100, y: y, width: 300, height: 13))
    }
    let lines = [line("A Long Example Title", y: 680), line("Ada Example, Bo Li", y: 645),
                 line("School of Computing", y: 630), line("author@example.org", y: 615),
                 line("Abstract", y: 565), line("We demonstrate a useful technique.", y: 542),
                 line("References", y: 505), line("1. Author, A., Doe, B. Experimental", y: 481),
                 line("results. Journal of Examples (2026)", y: 467)]
    let result = Reflow.layout(lines: lines, bounds: CGRect(x: 0, y: 0, width: 600, height: 800),
                               title: lines[0].text, number: 1)
    #expect(result.map(\.role) == [.title, .author, .heading, .body, .heading, .reference])
    #expect(result[1].original.contains("author@example.org"))
    #expect(result.last?.original.contains("Experimental results.") == true)
}

@Test func bibliographyCanStartOnTheNextPageAndEndAtAnAppendix() {
    let heading = "VII. REFERENCES"
    let previous = Paragraph(original: heading, role: Reflow.role(heading))
    func line(_ text: String, _ y: Double) -> PDFText.Line {
        .init(text: text, box: CGRect(x: 80, y: y, width: 320, height: 12))
    }
    let blocks = Reflow.layout(lines: [
        line("Ada Doe. An example study. 2024.", 660),
        line("Appendix", 610), line("Here we describe the experiments.", 580)
    ], bounds: CGRect(x: 0, y: 0, width: 600, height: 800), title: "", number: 9, previous: previous)
    #expect(blocks.map(\.role) == [.reference, .heading, .body])
    #expect(blocks.filter(\.translatable).map(\.original) == ["Appendix", "Here we describe the experiments."])
}

@MainActor @Test func importedPaperKeepsItsIndexDiagramAndAllEditionsOnRestart() async throws {
    let files = Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent("AI4Paper-test-\(UUID())"))
    defer { try? FileManager.default.removeItem(at: files.root) }
    let paper = try files.ingest(Assets.url("Example.pdf"), folder: nil)
    let old = try files.read(paper.id)
    let w = Workspace(files: files)
    w.library.papers = [paper]
    w.openEdition(paper, style: .original)
    w.prepareArticle(paper)
    while w.layoutProgress[paper.id] != nil { try await Task.sleep(for: .milliseconds(20)) }
    try #require(w.reader.layoutReady)
    var pages = w.reader.pages
    #expect(pages.count == 2)
    #expect(pages[0].first?.role == .title)
    #expect(pages[0].first { $0.role == .figure }?.box?.width ?? 0 > 350)
    #expect(!pages.joined().contains { $0.original.contains("READING NOTES") || $0.original.contains("Same mean") })
    #expect(ReflowSummary(pages).total == 16)
    pages[0][0].translation = "平均池化会丢失什么？"
    try files.saveReflow(pages, for: paper.id)
    w.openEdition(paper, style: .parallel)
    w.save()  // A quit after the translation write can leave the index one batch behind.
    let restored = Workspace(files: files)
    #expect(restored.library.papers.count == 1)
    #expect(restored.opened?.reflow?.translated == 1)
    #expect(restored.reader.layoutReady && restored.reader.bilingual && restored.reader.style == .parallel)
    #expect(restored.reader.pages == pages)
    restored.prepareArticle(paper, rebuild: .keepTranslations)
    while restored.layoutProgress[paper.id] != nil { try await Task.sleep(for: .milliseconds(20)) }
    #expect(restored.reader.pages[0][0].translation == pages[0][0].translation)
    restored.prepareArticle(paper, rebuild: .fresh)
    while restored.layoutProgress[paper.id] != nil { try await Task.sleep(for: .milliseconds(20)) }
    #expect(restored.reader.summary.translated == 0)
    #expect(restored.reader.requestTranslation)
    let backup = try Data(contentsOf: files.url(paper.id, type: "previous.reflow.json"))
    #expect(try JSONDecoder().decode([[Paragraph]].self, from: backup) == pages)
    #expect(try files.read(paper.id) == old)
}

@Test func twoColumnsAndHangingIndentsSurviveReversePDFOrder() {
    var lines = [PDFText.Line]()
    for x: CGFloat in [320, 60] {
        for i in 0..<4 {
            let text = i.isMultiple(of: 2) ? "Author \(Int(x)). 2024. An informative study of" : "deep learning in robotics. Proceedings."
            let box = CGRect(x: x + (i.isMultiple(of: 2) ? 0 : 10), y: 500 - CGFloat(i)*12, width: 190, height: 11)
            lines.append(.init(text: text, box: box))
        }
    }
    let page = Reflow.layout(lines: lines, bounds: CGRect(x: 0,y: 0,width: 600,height: 800), title: "", number: 5,
                             previous: Paragraph(original: "Prior work", role: .reference))
    #expect(page.count == 4)
    #expect(page.first?.original.hasPrefix("Author 60") == true)
    #expect(page.last?.original.hasPrefix("Author 320") == true)
    #expect(page.allSatisfy { $0.role == .reference && $0.original.hasSuffix("Proceedings.") })
}

@Test func aFigurePageDoesNotInterruptAHyphenatedWord() {
    var pages = [[Paragraph(original: "under oc-", role: .body)],
                 [Paragraph(original: "Illustration", role: .figure), Paragraph(original: "Figure 1.", role: .caption)],
                 [Paragraph(original: "clusion.", role: .body)]]
    Reflow.joinContinuations(&pages)
    #expect(pages[0][0].original == "under occlusion.")
    #expect(pages[0][0].endPage == 3)
    #expect(pages[1].count == 2)
}

@Test func glossaryAlignsByBaselineAndRejoinsWrappedCells() throws {
    var cells = [PDFText.Line]()
    for i in 0..<5 {
        let y = CGFloat(600 - 55*i)
        cells.append(.init(text: "Term \(i)", box: CGRect(x: 50, y: y, width: 50, height: 10)))
        cells.append(.init(text: "The explanation contains an exam-", box: CGRect(x: 160, y: y, width: 170, height: 10)))
        cells.append(.init(text: "ple.", box: CGRect(x: 160, y: y-10, width: 20, height: 10)))
        for j in 2...4 {
            cells.append(.init(text: "Option", box: CGRect(x: 171, y: y-CGFloat(j)*10, width: 40, height: 10)))
        }
    }
    let (_, rows) = try #require(Reflow.textTable(cells, bounds: CGRect(x: 0, y: 0, width: 600, height: 800)))
    #expect(rows.count == 5)
    #expect(rows[1].original == "Term 1 — The explanation contains an example. Option Option Option")
}

@Test func textRowsFollowTheirTableWhenThePDFEmitsCellsAfterProse() {
    func line(_ text: String, _ y: CGFloat) -> PDFText.Line {
        .init(text: text, box: CGRect(x: 110, y: y, width: 220, height: 9))
    }
    let box = CGRect(x: 100, y: 540, width: 240, height: 50)
    let lines = [line("Table 1: Explanation.", 610), line("The discussion follows the table.", 490),
                 line("Example", 575), line("Category", 562), line("Details", 549)]
    let row = Paragraph(original: "Example — Category — Details", role: .tableRow)
    let analysis = PageAnalysis(tables: [box], textRows: [box: [row]])
    let blocks = Reflow.layout(lines: lines, bounds: CGRect(x: 0, y: 0, width: 500, height: 800),
                               title: "", number: 4, analysis: analysis)
    #expect(blocks.map(\.role) == [.caption, .table, .tableRow, .body])
}

@Test func referenceKeepsHorizontalIdentifiersButExcludesMarginStamps() {
    let lines = [
        PDFText.Line(text: "arXiv:2411.00000v1", box: CGRect(x: 20, y: 200, width: 12, height: 210)),
        PDFText.Line(text: "References", box: CGRect(x: 80, y: 520, width: 74, height: 12)),
        PDFText.Line(text: "1. Li,X.,Doe,B.: A long paper title. arXiv preprint", box: CGRect(x: 80, y: 489, width: 330, height: 11)),
        PDFText.Line(text: "arXiv:2301.12345 (2023)", box: CGRect(x: 95, y: 476, width: 110, height: 11))
    ]
    let blocks = Reflow.layout(lines: lines, bounds: CGRect(x: 0, y: 0, width: 500, height: 800),
                               title: "A study", number: 5)
    #expect(blocks.map(\.role) == [.heading, .reference])
    #expect(blocks.last?.original == "1. Li, X., Doe, B.: A long paper title. arXiv preprint arXiv:2301.12345 (2023)")
}

@Test func numberedEquationRetainsItsAnchor() {
    let lines = [
        PDFText.Line(text: "We calculate the intermediate value as follows.", box: CGRect(x: 80, y: 520, width: 330, height: 12)),
        PDFText.Line(text: "Y = X + 1", box: CGRect(x: 205, y: 489, width: 90, height: 11)),
        PDFText.Line(text: "(4a)", box: CGRect(x: 385, y: 489, width: 25, height: 11))
    ]
    let blocks = Reflow.layout(lines: lines, bounds: CGRect(x: 0, y: 0, width: 500, height: 800),
                               title: "A study", number: 2)
    #expect(blocks.map(\.role) == [.body, .formula])
    #expect(blocks.last?.equationNumber == "4a")
}

@Test func centeredRomanTableKeepsItsCaptionAndRowsTogether() {
    func line(_ t: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double = 8) -> PDFText.Line {
        .init(text: t, box: CGRect(x: x, y: y, width: w, height: h))
    }
    let blocks = Reflow.layout(lines: [
        line("IV. EVALUATION", 240, 710, 120), line("TABLE VIII", 280, 680, 40),
        line("COMPARISON OF THE MODELS", 210, 670, 180), line("ON TWO DATASETS.", 240, 660, 120),
        line("Metric", 170, 640, 50, 10), line("Base Large", 240, 640, 140, 10),
        line("Score", 170, 626, 50, 10), line("78.0  88.1", 240, 626, 140, 10),
        line("We compare the two configurations in Table VIII.", 100, 593, 400, 10)
    ], bounds: CGRect(x: 0, y: 0, width: 600, height: 800), title: "", number: 4)
    #expect(blocks.map(\.role) == [.heading, .caption, .table, .body])
    #expect(blocks.first { $0.role == .caption }?.original.hasSuffix("ON TWO DATASETS.") == true)
}

@Test func matrixKeepsItsRowsDotsAndDetachedNumber() {
    func line(_ text: String, _ x: Double, _ y: Double, _ w: Double) -> PDFText.Line {
        .init(text: text, box: CGRect(x: x, y: y, width: w, height: 10))
    }
    let blocks = Reflow.layout(lines: [
        line("The transition matrix is defined as", 100, 550, 400),
        line("Q_{t} =", 140, 490, 45), line("ν_{t} ··· α_{t}", 200, 518, 150),
        line(".", 210, 495, 2), line(".", 210, 490, 2), line(".", 210, 485, 2),
        line("0  0  1", 200, 466, 140), line("where each row sums to one.", 100, 430, 400),
        line("(8)", 480, 490, 20)
    ], bounds: CGRect(x: 0, y: 0, width: 600, height: 800), title: "", number: 2)
    #expect(blocks.map(\.role) == [.body, .formula, .body])
    let matrix = blocks.first { $0.role == .formula }
    #expect(matrix?.equationNumber == "8")
    #expect((matrix?.box?.height ?? 0) > 60)
}

@Test func detachedReferenceLabelsStayWithTheCorrectTitles() {
    func line(_ text: String, _ x: Double, _ y: Double, _ w: Double) -> PDFText.Line {
        .init(text: text, box: CGRect(x: x, y: y, width: w, height: 10))
    }
    let blocks = Reflow.layout(lines: [
        line("References", 80, 600, 100), line("[9]", 80, 555, 15), line("[10]", 80, 505, 15),
        line("A. Chen, J. Lee, and", 100, 555, 210), line("First title.", 176, 542, 110),
        line("T. Yoo.", 100, 542, 70), line("B. Doe. Second title.", 100, 505, 210)
    ], bounds: CGRect(x: 0, y: 0, width: 600, height: 800), title: "", number: 10)
    #expect(blocks.filter { $0.role == .reference }.map(\.original) ==
        ["[9] A. Chen, J. Lee, and T. Yoo. First title.", "[10] B. Doe. Second title."])
}

@Test func floatingTableDoesNotSplitASentenceForTranslation() {
    var pages = [[Paragraph(original: "The comparison of the two configurations", role: .body),
                  Paragraph(original: "TABLE IV SCORES", role: .caption),
                  Paragraph(original: "表格", role: .table, box: CGRect(x: 100, y: 180, width: 220, height: 70)),
                  Paragraph(original: "is shown in the table.", role: .body)]]
    Reflow.joinContinuations(&pages)
    #expect(pages[0].map(\.role) == [.body, .caption, .table])
    #expect(pages[0].first?.original == "The comparison of the two configurations is shown in the table.")
}

@Test func stackedDiagramKeepsLongLabelsInsideTheFigure() {
    let bounds = CGRect(x: 0, y: 0, width: 600, height: 800)
    let upper = CGRect(x: 125, y: 621, width: 350, height: 70)
    let lower = CGRect(x: 70, y: 465, width: 460, height: 135)
    let text = "An ordinary paragraph above the illustration."
    let lines = [
        PDFText.Line(text: text, box: CGRect(x: 70, y: 706, width: 460, height: 10)),
        .init(text: "INPUT", box: CGRect(x: 160, y: 660, width: 50, height: 10)),
        .init(text: "A long sentence embedded in an illustration.", box: CGRect(x: 70, y: 550, width: 320, height: 10)),
        .init(text: "Outcome", box: CGRect(x: 170, y: 480, width: 80, height: 10)),
        .init(text: "Figure 1: Two panels.", box: CGRect(x: 70, y: 440, width: 460, height: 10))
    ]
    let blocks = Reflow.layout(lines: lines, bounds: bounds, title: "", number: 2,
                               analysis: PageAnalysis(panels: [bounds, upper, lower], bounds: bounds))
    #expect(blocks.map(\.role) == [.body, .figure, .caption])
    #expect(blocks.first?.original == text)
    #expect(blocks.first { $0.role == .figure }?.box == lower.union(upper))
}

@Test(arguments: [false, true]) func narrowProseAndCenteredCaptionsDoNotSetFigureWidth(spanning: Bool) throws {
    let bounds = CGRect(x: 0, y: 0, width: 600, height: 800)
    let raster = try #require(CGContext(data: nil, width: 600, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    raster.setFillColor(gray: 1, alpha: 1)
    raster.fill(bounds)
    raster.setFillColor(gray: 0, alpha: 1)
    var lines = [PDFText.Line]()
    for x in [60, 320] {
        for i in 0..<6 {
            let box = CGRect(x: x, y: 708 - i * 12, width: i == 5 ? 70 : 220, height: 11)
            lines.append(.init(text: i == 5 ? "next section" : "The evaluation includes several tasks", box: box))
            raster.fill(box)
        }
    }
    let figure = CGRect(x: 65, y: 495, width: spanning ? 470 : 210, height: 130)
    raster.fill(figure)
    lines.append(.init(text: "Diagram title", box: CGRect(x: 68, y: 530, width: 9, height: 60)))
    lines.append(.init(text: "left      middle      right", box: CGRect(x: 66, y: 590, width: figure.width - 2, height: 10)))
    lines.append(.init(text: "Figure 1: Overview.", box: CGRect(x: figure.midX - 65, y: 470, width: 130, height: 10)))
    let blocks = Reflow.layout(lines: lines, bounds: bounds, title: "Diagram title", number: 2,
                               analysis: PageAnalysis(raster: raster, bounds: bounds))
    let crop = try #require(blocks.first { $0.role == .figure }?.box)
    #expect(crop.contains(figure) && crop.height < 140)
    #expect(blocks.filter { $0.role == .body && $0.original.contains("next section") }.count == 2)
    #expect(!blocks.contains { $0.original.contains("middle") && $0.role == .body })
}

@Test func footnoteAndSpanningFigureDoNotBreakCompoundAtPageBoundary() {
    var pages = [[Paragraph(original: "We use a task-", role: .body),
                  Paragraph(original: "^{1}Further details are online.", role: .body)],
                 [Paragraph(original: "Figure 2: Overview.", role: .caption),
                  Paragraph(original: "specific judge.", role: .body)]]
    Reflow.joinContinuations(&pages, compounds: ["task-specific"])
    #expect(pages[0][0].original == "We use a task-specific judge.")
    #expect(pages[0][0].endPage == 2)
    #expect(pages[0].count == 2 && pages[1].map(\.role) == [.caption])
}

@Test func detachedSectionLabelAndFullStopStayWithTheHeading() {
    let lines = [
        PDFText.Line(text: "4.2", box: CGRect(x: 50, y: 610, width: 16, height: 14)),
        PDFText.Line(text: "Future Work.", box: CGRect(x: 74, y: 610, width: 126, height: 14)),
        PDFText.Line(text: "The next step is to measure the effect.", box: CGRect(x: 50, y: 593, width: 216, height: 12))
    ]
    let page = Reflow.layout(lines: lines, bounds: CGRect(x: 0, y: 0, width: 600, height: 800),
                             title: "", number: 4)
    #expect(page.map(\.role) == [.subheading, .body])
    #expect(page.first?.original == "4.2 Future Work.")
}

@Test func wrappedTableCellsKeepCompoundsAndModelNumbers() {
    #expect(Reflow.cellText(["Long-", "form"], compounds: ["long-form"]) == "Long-form")
    #expect(Reflow.cellText(["Identi-", "fier"]) == "Identifier")
    #expect(Reflow.cellText(["Model-", "3"]) == "Model-3")
    #expect(Reflow.cellText(["low-", "resource"], compounds: ["low", "resource"]) == "low-resource")
    #expect(Reflow.cellText(["for-", "mally"], compounds: ["for"]) == "formally")
}

@Test func footnoteAfterAWordProtectsOnlyItsNumber() {
    let source = TranslationText(Paragraph(original: "New area^{12} with x_{i}.", role: .body))
    #expect(source.text == "New area⟦1⟧ with ⟦2⟧.")
}

@Test func captionBelowTableDoesNotTurnNumericProseIntoAnotherTable() {
    func line(_ text: String, _ y: CGFloat) -> PDFText.Line {
        .init(text: text, box: CGRect(x: 60, y: y, width: 480, height: 10))
    }
    let lines = [line("Method and results", 460), line("First 132", 447), line("Second 231", 434),
                 line("Table 1: Scores.", 412), line("We evaluate on 132 examples", 382),
                 line("with 12 experts and 50 training runs", 369), line("for the 2024 benchmark.", 356)]
    let grid = CGRect(x: 52, y: 430, width: 496, height: 46)
    let page = Reflow.layout(lines: lines, bounds: CGRect(x: 0, y: 0, width: 600, height: 800),
                             title: "", number: 3, analysis: PageAnalysis(tables: [grid], textRows: [
                                grid: [Paragraph(original: "First — 132", role: .tableRow)]
                             ]))
    #expect(page.prefix(3).map(\.role) == [.table, .caption, .tableRow])
    #expect(page.filter { $0.role == .table }.count == 1)
    #expect(page.last?.role == .body && page.last?.original.contains("2024 benchmark") == true)
}
