import Foundation
import Testing
import WebKit
import SwiftUI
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
    let aligned = #"\begin{aligned}L&=a+b\\&=\sum_i x_i+\alpha y^2\end{aligned}"#
    let multiline = Paragraph(original: "公式", role: .formula, box: rect, equationNumber: "2",
                              visual: VisualContent(latex: aligned))
    w.reader.bilingual = true
    w.reader.pages = [[Paragraph(original: "Text.", role: .body), block, multiline]]
    let view = ArticleView(paper: .example, workspace: w, reader: w.reader)
    let coordinator = view.makeCoordinator()
    let web = view.makeReader(coordinator: coordinator)
    web.setFrameSize(NSSize(width: 760, height: 680))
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

    // Exercise pointer endpoints and drag the highlighted area itself, without the handle.
    let drags = try await web.evaluateJavaScript("""
        function sweep(math,x1,x2,y){
          const mouse=(type,x)=>math.dispatchEvent(new MouseEvent(type,{
            bubbles:true,cancelable:true,clientX:x,clientY:y
          }))
          mouse('mousedown',x1)
          mouse('mousemove',x2)
          mouse('mouseup',x2)
          const hit=math.closest('.expression').querySelector('.math-hit')
          const box=hit.getBoundingClientRect()
          const target=document.elementFromPoint(box.left+box.width/2,box.top+box.height/2)
          if(target!==hit)return 'missed selection'
          const payload=new DataTransfer()
          target.dispatchEvent(new DragEvent('dragstart',{dataTransfer:payload,bubbles:true}))
          target.dispatchEvent(new DragEvent('dragend',{bubbles:true}))
          if(document.elementFromPoint(box.left+box.width/2,box.top+box.height/2)!==hit)return 'cannot retry drag'
          return payload.getData('text/plain')
        }
        const rows=document.querySelectorAll('.expression math')[1]
        const bounds=rows.getBoundingClientRect(), lastRow=rows.querySelector('mtr:last-child').getBoundingClientRect()
        const sub=expr.querySelector('msub').getBoundingClientRect()
        const alpha=Array.from(rows.querySelectorAll('mi')).find(n=>n.textContent==='α').getBoundingClientRect()
        ;[sweep(rows,bounds.right+2,bounds.left-2,lastRow.top+lastRow.height/2),
          sweep(expr,sub.left,sub.right,sub.top+sub.height/2),
          sweep(rows,alpha.left,alpha.right,alpha.top+alpha.height/2)]
        """)
    #expect(drags as? [String] == [aligned, "x_{i}", "α"])
}

@MainActor @Test func transcriptKeepsLastAnswerInViewWhileItGrowsAndReflows() async throws {
    let store = Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    let w = Workspace(files: store)
    let paragraph = String(repeating: "A long explanation with several lines of text. ", count: 38)
    w.chat.messages = (1...5).flatMap { [Message(text: "Question \($0)"), Message(text: paragraph, model: "Test")] }

    let host = NSHostingView(rootView: Transcript().environment(w))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 374, height: 624),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    window.ignoresMouseEvents = true
    window.alphaValue = 0
    window.orderBack(nil)
    defer { window.orderOut(nil) }

    func answer(in view: NSView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for child in view.subviews {
            if let web = answer(in: child) { return web }
        }
        return nil
    }
    func waitForAnswer(widerThan width: CGFloat, shorterThan previousHeight: CGFloat = .infinity) async throws -> CGFloat {
        for _ in 0..<150 {
            if let web = answer(in: host), let scroll = web.enclosingScrollView, let document = scroll.documentView,
               web.frame.width > width, web.frame.height > scroll.bounds.height, web.frame.height < previousHeight {
                let end = web.convert(web.bounds, to: document).maxY
                let gap = scroll.documentVisibleRect.maxY - end
                if (0...40).contains(gap), abs(document.bounds.maxY - scroll.documentVisibleRect.maxY) < 2 {
                    return web.frame.height
                }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw ReadingError("The last answer did not reflow into view at the bottom of the transcript")
    }
    host.layoutSubtreeIfNeeded()
    w.chat.messages.append(Message(text: "Next question"))
    try await Task.sleep(for: .milliseconds(40))
    w.chat.messages.append(Message(text: "$x$ " + paragraph, model: "Test"))
    let narrowHeight = try await waitForAnswer(widerThan: 300)
    window.setContentSize(NSSize(width: 520, height: 252))
    _ = try await waitForAnswer(widerThan: 450, shorterThan: narrowHeight)
}

@MainActor @Test func chatRendersMixedMarkdownAndMathInANarrowColumn() async throws {
    let source = #"""
    **权重：**公式 \(\alpha\) 与 $x_i$，保留 `$literal$`。**随机梯度下降（SGD）**用于训练。
    \[
    \mathcal{L}=\mathcal{L}_{\mathrm{MTP}}+\alpha\mathcal{L}_{\mathrm{NTP}}
    \]

    $$\frac{1}{N^2-N}\sum_{i=1}^N\sum_{\substack{j=1\\j\ne i}}^N(R_{ij}-R'_{ij})^2$$

    | 季节 | 说明 |
    |---|---|
    | 春末夏初的花园养护工作 | 清晨浇水，定期检查新叶，及时移除枯枝，雨后注意疏通花盆底部的排水孔。 |

    <img src="https://example.org/image">
    """#
    var measured: CGFloat = 0
    let view = AnswerView(text: source, height: Binding(get: { measured }, set: { measured = $0 }),
                          failed: .constant(false))
    let coordinator = view.makeCoordinator()
    let web = view.makeDocument(coordinator)
    defer { AnswerView.dismantleNSView(web, coordinator: coordinator) }
    web.setFrameSize(NSSize(width: 301, height: 24))
    for _ in 0..<150 where measured == 0 { try await Task.sleep(for: .milliseconds(20)) }
    let stats = try await web.evaluateJavaScript("""
        [document.querySelectorAll('math').length, Array.from(document.querySelectorAll('strong'),node=>node.textContent).join(','),
         document.querySelector('.display').querySelectorAll('msub').length,
         document.querySelectorAll('msubsup').length,document.querySelectorAll('mfrac').length,
         document.querySelectorAll('mtr').length,
         document.querySelectorAll('img').length, document.querySelector('code')?.textContent,
         document.documentElement.scrollWidth].join('|')
        """)
    #expect(measured > 100)
    #expect(stats as? String == "4|权重：,随机梯度下降（SGD）|2|1|1|2|0|$literal$|301")
    let column = try await web.evaluateJavaScript("document.querySelector('td').offsetWidth")
    #expect((column as? Int ?? 0) >= 95)
    let narrowHeight = measured
    web.setFrameSize(NSSize(width: 746, height: 24))
    for _ in 0..<100 where measured == narrowHeight { try await Task.sleep(for: .milliseconds(20)) }
    #expect(measured < narrowHeight)
    #expect(coordinator.sizes.map(\.width) == [301, 746])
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

@MainActor @Test func articleKeepsReadingLineAcrossSidebarAndLanguageChanges() async throws {
    let store = Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    let w = Workspace(files: store)
    w.reader.bilingual = true
    w.reader.pages = [(0..<36).map { _ in
        Paragraph(original: String(repeating: "Average pooling and spatial information. ", count: 8),
                  translation: String(repeating: "平均池化及空间信息。", count: 6), role: .body)
    }]
    let view = ArticleView(paper: .example, workspace: w, reader: w.reader)
    let coordinator = view.makeCoordinator()
    let web = view.makeReader(coordinator: coordinator)
    web.setFrameSize(NSSize(width: 490, height: 640))
    defer { ArticleView.dismantleNSView(web, coordinator: coordinator) }
    for _ in 0..<150 where !coordinator.ready { try await Task.sleep(for: .milliseconds(20)) }
    try #require(coordinator.ready)
    let before = try await web.evaluateJavaScript("jump(0,18); rememberPosition()?.el.id")
    try #require(before as? String == "p0-18")
    web.setFrameSize(NSSize(width: 735, height: 640))
    let after = try await web.evaluateJavaScript("window.dispatchEvent(new Event('resize'));rememberPosition()?.el.id")
    #expect(after as? String == "p0-18")
    let mode = try await web.evaluateJavaScript("update(null,{mode:'original',size:18,leading:1.5,width:680});rememberPosition()?.el.id")
    #expect(mode as? String == "p0-18")
}

@MainActor @Test func referencesStayOriginalAndLinkedInBilingualAndChineseViews() async throws {
    let store = Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    let w = Workspace(files: store)
    w.reader.bilingual = true
    let entry = "[7] A. Lee. A small experiment. 2024."
    w.reader.pages = [[Paragraph(original: "See [7].", translation: "见 [7]。", role: .body),
                       Paragraph(original: "References", translation: "参考文献", role: .heading),
                       Paragraph(original: entry, translation: "旧版题名译文", role: .reference),
                       Paragraph(original: "B. Lee. Another example.", role: .reference)]]
    let view = ArticleView(paper: .example, workspace: w, reader: w.reader)
    let coordinator = view.makeCoordinator()
    let web = view.makeReader(coordinator: coordinator)
    web.setFrameSize(NSSize(width: 620, height: 520))
    defer { ArticleView.dismantleNSView(web, coordinator: coordinator) }
    for _ in 0..<150 where !coordinator.ready { try await Task.sleep(for: .milliseconds(20)) }
    let result = try await web.evaluateJavaScript("""
        const item=document.getElementById('reference-0-7')
        const sourceOnly=()=>Array.from(document.querySelectorAll('.reference')).every(ref=>
          ref.querySelector('.source').offsetHeight>0 && !ref.querySelector('.zh,.retranslate'))
        const parallel=sourceOnly() && !!document.querySelector('.heading .zh')
        update(null,{mode:'chinese',size:18,leading:1.5,width:580})
        document.querySelector('.body .zh .ref a').click()
        item.dispatchEvent(new MouseEvent('mousemove',{bubbles:true}))
        parallel && sourceOnly() && !document.getElementById('return').hidden
        """)
    #expect(result as? Bool == true)
    for _ in 0..<100 where w.reader.target == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(w.reader.target?.quote.text == entry)
    #expect(w.reader.target?.blockRole == .reference && w.reader.target?.translation == nil)
}

@MainActor @Test func manualSelectionAcrossPagesOnlyTintsSelectedText() async throws {
    let store = Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: store.root) }
    let w = Workspace(files: store)
    w.reader.bilingual = true
    w.reader.pages = [
        [Paragraph(original: "Before the comparison", translation: "这里提供对比数据", role: .body),
         Paragraph(original: "Results", translation: "结果", role: .heading)],
        [Paragraph(original: "After the comparison", translation: "对比结束", role: .body)]
    ]
    let view = ArticleView(paper: .example, workspace: w, reader: w.reader)
    let coordinator = view.makeCoordinator()
    let web = view.makeReader(coordinator: coordinator)
    web.setFrameSize(NSSize(width: 1100, height: 560))
    defer { ArticleView.dismantleNSView(web, coordinator: coordinator) }
    for _ in 0..<150 where !coordinator.ready { try await Task.sleep(for: .milliseconds(20)) }
    try #require(coordinator.ready)
    let line = try await web.evaluateJavaScript("""
        const first=document.querySelector('#p0-0 .zh'), last=document.querySelector('#p1-0 .source')
        last.dispatchEvent(new MouseEvent('mousedown',{bubbles:true,button:0}))
        getSelection().setBaseAndExtent(last.firstChild,5,first.firstChild,4)
        const label=document.createRange()
        label.selectNodeContents(document.querySelector('.heading .source').firstChild)
        const heading=label.getBoundingClientRect()
        ;[heading.y+heading.height/2,heading.left,heading.right]
        """)
    // Sample the rendered heading during the drag. A correct DOM range alone
    // doesn't catch WebKit painting the full viewport between the endpoints.
    try await Task.sleep(for: .milliseconds(45))
    let bounds = try #require(line as? [Double])
    let crop = WKSnapshotConfiguration()
    crop.rect = CGRect(x: 0, y: bounds[0] - 2, width: web.bounds.width, height: 4)
    let snapshot = try await web.takeSnapshot(configuration: crop)
    let data = try #require(snapshot.tiffRepresentation)
    let pixels = try #require(NSBitmapImageRep(data: data))
    let scale = Double(pixels.pixelsWide) / web.bounds.width
    let tinted = (0..<pixels.pixelsWide).filter { x in
        let color = pixels.colorAt(x: x, y: pixels.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
        return color.blueComponent - color.redComponent > 0.05
    }
    let left = try #require(tinted.first), right = try #require(tinted.last)
    #expect(abs(Double(left) / scale - bounds[1]) < 2)
    #expect(abs(Double(right) / scale - bounds[2]) < 2)
    #expect(w.reader.target == nil)
    _ = try await web.evaluateJavaScript("window.dispatchEvent(new MouseEvent('mouseup'))")
    for _ in 0..<100 where w.reader.target == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(w.selection?.text == "对比数据\nResults\n结果\nAfter")
    #expect(w.selection?.endPage == 2)
    #expect(w.reader.target?.ranges.count == 4)
}

@MainActor @Test func selectHighlightAndReopenBilingualPassage() async throws {
    let store = Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: store.root) }
    let w = Workspace(files: store)
    let r = w.reader
    r.bilingual = true
    r.pages = [[Paragraph(original: "Our results do not transfer.", translation: "结果不能直接迁移。", role: .body),
                Paragraph(original: "Learning strategy", translation: "学习策略", role: .heading),
                Paragraph(original: "A diagram", role: .figure, box: CGRect(x: 10, y: 30, width: 150, height: 86))]]
    let article = ArticleView(paper: .example, workspace: w, reader: r)
    let coord = article.makeCoordinator()
    let web = article.makeReader(coordinator: coord)
    web.setFrameSize(NSSize(width: 620, height: 520))
    defer { ArticleView.dismantleNSView(web, coordinator: coord) }
    for _ in 0..<150 where !coord.ready { try await Task.sleep(for: .milliseconds(20)) }
    _ = try await web.evaluateJavaScript("""
        const line=document.querySelector('.zh')
        const hover=node=>node.dispatchEvent(new MouseEvent('mousemove',{bubbles:true}))
        const title=document.querySelector('.heading .source')
        const picture=document.querySelector('.plate')
        for(const node of [title,document.querySelector('.heading .zh'),line,title,picture,line])hover(node)
        """)
    for _ in 0..<100 where r.target == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(r.target?.quote.text == "结果不能直接迁移。")
    #expect(r.target?.translation == "Our results do not transfer.")
    #expect(w.chat.quotes.isEmpty && w.selection == nil)
    #expect(r.target?.outlines.count == 1)
    _ = try await web.evaluateJavaScript("hover(title); void 0")
    #expect(r.target?.prefersAbove == true)
    _ = try await web.evaluateJavaScript("hover(article); hover(picture); void 0")
    try await Task.sleep(for: .milliseconds(45))
    #expect(r.target?.isImage == true)
    #expect(r.target?.quote.imageBox == r.pages[0][2].box)
    _ = try await web.evaluateJavaScript("hover(article); void 0")
    try await Task.sleep(for: .milliseconds(45))
    #expect(r.target == nil)
    _ = try await web.evaluateJavaScript("""
        hover(line)
        line.dispatchEvent(new MouseEvent('mousedown',{bubbles:true,button:0}))
        const fragment=document.createRange()
        fragment.setStart(line.firstChild,2)
        fragment.setEnd(line.firstChild,8)
        getSelection().addRange(fragment)
        """)
    #expect(r.target == nil)
    _ = try await web.evaluateJavaScript("""
        line.dispatchEvent(new MouseEvent('mouseup',{bubbles:true}))
        hover(title)
        """)
    for _ in 0..<100 where r.target?.manual != true { try await Task.sleep(for: .milliseconds(10)) }
    let selection = try #require(r.target)
    #expect(selection.quote.text == "不能直接迁移")
    let base = try #require(selection.ranges.first)
    #expect(base.paragraph == 0 && base.translated && base.start == 2 && base.end == 8)
    _ = try await web.evaluateJavaScript("getSelection().removeAllRanges()")
    for _ in 0..<100 where w.selection != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(w.selection == nil)
    var part = base
    part.start = 4
    part.end = 6
    let blue = PaperHighlight.paint([base], color: 0xC9DCFF, over: [])
    let changed = PaperHighlight.paint([part], color: 0xFFF89C, over: blue)
    #expect(changed.count == 3)
    r.marks = PaperHighlight.paint([part], color: 0, over: changed)
    w.library.highlights = [Paper.example.id: r.marks]
    w.save()
    #expect(Workspace(files: store).reader.marks == r.marks)
    coord.owner = ArticleView(paper: .example, workspace: w, reader: r)
    coord.display(in: web, includeText: false)
    let text = try await web.evaluateJavaScript("""
        Array.from(CSS.highlights.values()).flatMap(group=>Array.from(group,r=>r.toString())).join('|')
        """)
    #expect(text as? String == "不能|迁移")
}

@Test func floatingChatTracksOneDragAcrossUpdatesAndFitsTheWorkspace() {
    var position = FloatingChatPosition()
    let size = CGSize(width: 520, height: 400), area = CGSize(width: 1000, height: 800)
    let start = position.point(in: area, size: size)
    position.drag(from: start, translation: CGSize(width: -20, height: -10))
    position.drag(from: position.point(in: area, size: size), translation: CGSize(width: -90, height: -120))
    let moved = position.point(in: area, size: size)
    #expect(moved == CGPoint(x: start.x - 90, y: start.y - 120))
    position.finish(in: area, size: size)
    position.drag(from: moved, translation: CGSize(width: 400, height: -500))
    #expect(position.point(in: CGSize(width: 800, height: 670), size: size) == CGPoint(x: 268, y: 54))
}

@MainActor @Test func wideTextTableKeepsCellsAndLinksToTheGridAboveItsCaption() async throws {
    let w = Workspace(files: Papers(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
    w.reader.bilingual = true
    let rows = (1...12).map { i in
        Paragraph(original: "Sample \(i) — Area — 10 — 15 — Training — Notes",
                  translation: "示例 \(i) — 面积 — 10 — 15 — 训练 — 说明", role: .tableRow)
    }
    let prose = Paragraph(original: String(repeating: "See Table 2. ", count: 60), role: .body)
    w.reader.pages = [[prose], [
        Paragraph(original: "A Data", translation: "A 数据", role: .heading),
        Paragraph(original: "Grid", role: .table, box: CGRect(x: 10, y: 30, width: 440, height: 280)),
        Paragraph(original: "Table 2: Examples.", role: .caption)
    ] + rows + [prose]]
    let article = ArticleView(paper: .example, workspace: w, reader: w.reader)
    let coord = article.makeCoordinator()
    let web = article.makeReader(coordinator: coord)
    web.setFrameSize(NSSize(width: 460, height: 540))
    defer { ArticleView.dismantleNSView(web, coordinator: coord) }
    for _ in 0..<150 where !coord.ready { try await Task.sleep(for: .milliseconds(20)) }
    let result = try await web.evaluateJavaScript("""
        jump(1,0)
        const headingPage=visiblePage()
        jump(0,-1)
        document.querySelector('.body a').click()
        const grid=document.querySelector('.rowset')
        const row=grid.lastElementChild.querySelector('.zh')
        const x=row.firstChild.getBoundingClientRect().x
        grid.scrollLeft=120
        const tableTop=document.querySelector('.media.table').getBoundingClientRect().top
        ;[headingPage===1,tableTop>0 && tableTop<90,grid.scrollLeft>0,Math.abs(x-row.firstChild.getBoundingClientRect().x)<1,
          row.childElementCount===6,row.textContent==='示例 12 — 面积 — 10 — 15 — 训练 — 说明']
        """)
    #expect(result as? [Bool] == [true,true,true,true,true,true])
}
