import SwiftUI
import PDFKit
import WebKit

@Observable @MainActor
final class ReaderState {
    enum Presentation { case split, floating, minimized }
    var presentation = Presentation.split
    var paperID: UUID?
    var pages: [[Paragraph]] = [] { didSet { revision += 1 } }
    var revision = 0
    @ObservationIgnored weak var article: WKWebView?
    var page = 1
    var count = 1
    var bilingual = false
    var paragraphTarget: Int?
    var clipping = false
    var textSize: CGFloat = 20
    var style = ArticleStyle.parallel
    var layoutReady = false
    var jump = 0
    var marks: [PaperHighlight] = []
    var target: ReadingTarget?
    @ObservationIgnored var overTools = false
    @ObservationIgnored var toolsPinned = false
    @ObservationIgnored private var hoverTask: Task<Void, Never>?

    func leavePassage() {
        guard target?.manual == false, !toolsPinned, !overTools, hoverTask == nil else { return }
        // Let the native toolbar receive its enter event when leaving WebKit.
        hoverTask = Task {
            try? await Task.sleep(for: .milliseconds(24))
            guard !Task.isCancelled else { return }
            hoverTask = nil
            if !overTools && !toolsPinned && target?.manual == false { target = nil }
        }
    }

    func enterPassage() {
        hoverTask?.cancel()
        hoverTask = nil
    }
    var leading = 1.4
    var columnWidth = 684.0
    var screenshotTranslation = false
    var requestTranslation = false
    var search = ""
    var searchOpen = false
    var didSearch = false
    var matches: [PDFSelection] = []
    var match = 0
    @ObservationIgnored weak var view: PaperPDFView?
    @ObservationIgnored var pending: Quote?

    var summary: ReflowSummary { ReflowSummary(pages) }

    func go(to number: Int) {
        page = min(count, max(1, number))
        if bilingual { paragraphTarget = nil; jump += 1 }
        if !bilingual, let view, let target = view.document?.page(at: page - 1) {
            view.go(to: target)
        }
    }

    func zoom(_ delta: Int) {
        if bilingual { textSize = delta == 0 ? 20 : min(30, max(12, textSize + CGFloat(delta))) }
        else if delta == 0 { view?.fitWidth() }
        else if let view {
            view.followWidth = false
            if delta > 0 { view.zoomIn(nil) } else { view.zoomOut(nil) }
        }
    }

    func find(_ direction: Int = 0) {
        if direction == 0 || !didSearch {
            didSearch = true
            matches = search.trimmed.isEmpty ? [] : (view?.document?.findString(search.trimmed, withOptions: .caseInsensitive) ?? [])
            match = direction < 0 ? max(0, matches.count - 1) : 0
        } else if !matches.isEmpty {
            match = (match + direction + matches.count) % matches.count
        }
        view?.highlightedSelections = matches
        if !matches.isEmpty { view?.go(to: matches[match]) }
    }

    func reveal(_ quote: Quote) {
        if let index = quote.paragraph {
            bilingual = true
            if quote.translated == true || style == .chinese { style = .parallel }
            let blocks = pages.indices.contains(quote.page-1) ? pages[quote.page-1] : []
            let match = blocks.firstIndex { block in
                if let box = quote.imageBox { return block.box == box }
                return (block.translation ?? "").contains(quote.text) || block.original.contains(quote.text)
            }
            paragraphTarget = match ?? index
            jump += 1
            return
        }
        if bilingual { bilingual = false; pending = quote; return }
        guard let view, let document = view.document else { pending = quote; return }
        go(to: quote.page)
        guard let source = document.page(at: quote.page - 1) else { return }
        if let rect = quote.imageBox { view.go(to: rect, on: source); return }
        guard let text = source.string else { return }
        let excerpt = quote.page == quote.endPage ? quote.text : String(quote.text.prefix(while: { !$0.isNewline }))
        let words = excerpt.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
        let pattern = words.joined(separator: #"\s+"#)
        let range = (text as NSString).range(of: pattern, options: [.caseInsensitive, .regularExpression])
        if range.location != NSNotFound, let found = source.selection(for: range) {
            view.setCurrentSelection(found, animate: true)
            view.go(to: found)
        }
    }
}

final class PaperPDFView: PDFView, NSDraggingSource {
    var followWidth = true
    private var previousWidth: CGFloat = 0
    var addCurrentQuote: (() -> Void)?
    weak var workspace: Workspace?
    private var hoverPage: PDFPage?
    private var passages: [(text: String, boxes: [CGRect])] = []
    private var pictures: [Paragraph] = []
    private var annotations: [PDFAnnotation] = []

    func renderHighlights(_ marks: [PaperHighlight]) {
        for annotation in annotations { annotation.page?.removeAnnotation(annotation) }
        annotations.removeAll()
        for mark in marks where mark.paragraph == nil {
            guard let page = document?.page(at: mark.page - 1),
                  let selection = page.selection(for: NSRange(location: mark.start, length: mark.end - mark.start)) else { continue }
            for line in selection.selectionsByLine() {
                let highlight = PDFAnnotation(bounds: line.bounds(for: page), forType: .highlight, withProperties: nil)
                highlight.color = PaperHighlight.swatch(mark.color)
                highlight.shouldPrint = false
                page.addAnnotation(highlight)
                annotations.append(highlight)
            }
        }
    }

    func topRect(_ box: CGRect, on page: PDFPage) -> CGRect {
        let r = convert(box, from: page)
        return CGRect(x: r.minX, y: isFlipped ? r.minY : bounds.height - r.maxY, width: r.width, height: r.height)
    }

    func hover(at location: CGPoint) {
        guard let workspace, let paper = workspace.opened, let document else { return }
        let reader = workspace.reader
        guard !reader.clipping, !reader.toolsPinned, currentSelection?.string?.isEmpty != false,
              NSEvent.pressedMouseButtons == 0 else { return }
        let point = CGPoint(x: location.x, y: isFlipped ? location.y : bounds.height - location.y)
        guard let page = page(for: point, nearest: false) else { reader.leavePassage(); return }
        let index = document.index(for: page)
        let local = convert(point, to: page)
        if page !== hoverPage {
            hoverPage = page
            let lines = PDFText.lines(page)
            let blocks = reader.layoutReady && reader.pages.indices.contains(index) ? reader.pages[index] :
                Reflow.layout(lines: lines, bounds: page.bounds(for: .cropBox), title: paper.title, number: index + 1)
            pictures = blocks.filter(\.isVisual)
            passages = []
            let prose = lines.filter { line in
                !pictures.contains { $0.box?.contains(CGPoint(x: line.box.midX, y: line.box.midY)) == true }
            }
            _ = PDFText.paragraphs(prose) { [self] text, group in passages.append((text, group.map(\.box))) }
        }
        var quote = Quote(paperID: paper.id, title: paper.title, page: index + 1, endPage: index + 1, text: "")
        let boxes: [CGRect]
        var role: Paragraph.Role?
        if let picture = pictures.first(where: { $0.box?.contains(local) == true }), let box = picture.box {
            role = picture.role
            quote.text = picture.visual?.latex ?? picture.original
            quote.equation = picture.visual?.latex
            quote.equationNumber = picture.equationNumber
            quote.imageBox = box
            boxes = [topRect(box, on: page)]
        } else if let passage = passages.first(where: { $0.boxes.contains { $0.insetBy(dx: -2, dy: -2).contains(local) } }) {
            quote.text = passage.text
            boxes = passage.boxes.map { topRect($0, on: page) }
        } else { reader.leavePassage(); return }
        let rect = boxes.reduce(CGRect.null) { $0.union($1) }
        reader.enterPassage()
        if reader.target?.anchor == rect || reader.overTools { return }
        reader.target = ReadingTarget(quote: quote, anchor: rect, outlines: boxes, visualRole: role)
    }

    override func layout() {
        super.layout()
        if followWidth && abs(previousWidth - bounds.width) > 1 { fitWidth() }
    }

    func fitWidth() {
        guard let page = currentPage ?? document?.page(at: 0), bounds.width > 64 else { return }
        previousWidth = bounds.width
        followWidth = true
        let box = page.bounds(for: displayBox)
        let width = page.rotation % 180 == 0 ? box.width : box.height
        scaleFactor = (bounds.width - 32) / width
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        if currentSelection?.string?.trimmed.isEmpty == false {
            let item = NSMenuItem(title: "引用到对话", action: #selector(quote), keyEquivalent: "")
            item.target = self
            menu.insertItem(item, at: 0)
        }
        return menu
    }

    @objc private func quote() { addCurrentQuote?() }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    override func mouseDown(with event: NSEvent) {
        workspace?.reader.enterPassage()
        workspace?.reader.target = nil
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 1, !event.modifierFlags.contains(.shift),
           let selection = currentSelection, let value = selection.string, !value.isEmpty,
           let page = page(for: point, nearest: false),
           selection.selectionsByLine().contains(where: { $0.bounds(for: page).contains(convert(point, to: page)) }),
           let drag = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture,
                                        inMode: .eventTracking, dequeue: false), drag.type == .leftMouseDragged {
            let payload = NSPasteboardItem()
            payload.setString(value, forType: .string)
            if let workspace, let quote = workspace.selection {
                workspace.draggedQuote = quote
                payload.setString(quote.id.uuidString, forType: .paperQuote)
            }
            let item = NSDraggingItem(pasteboardWriter: payload)
            let label = NSTextField(labelWithString: "  ❝  " + String(value.oneLine.prefix(30)))
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.sizeToFit()
            let preview = NSImage(data: label.dataWithPDF(inside: label.bounds))
            item.setDraggingFrame(NSRect(origin: point, size: label.frame.size), contents: preview)
            beginDraggingSession(with: [item], event: event, source: self)
        } else {
            super.mouseDown(with: event)
            finishedSelection?()
        }
    }

    var finishedSelection: (() -> Void)?
    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        finishedSelection?()
    }
}

struct PDFSurface: NSViewRepresentable {
    let paper: Paper
    let workspace: Workspace
    let reader: ReaderState

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }
    func makeNSView(context: Context) -> PaperPDFView {
        let view = PaperPDFView()
        view.displayMode = .singlePageContinuous
        view.displayBox = .cropBox
        view.pageShadowsEnabled = true
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 0.13, alpha: 1) : NSColor(srgbRed: 0.944, green: 0.949, blue: 0.965, alpha: 1)
        }
        view.workspace = workspace
        view.document = PDFDocument(url: workspace.files.url(paper.id))
        view.addCurrentQuote = { [weak workspace] in
            if let workspace, let quote = workspace.selection { workspace.addQuote(quote) }
        }
        reader.view = view
        view.renderHighlights(reader.marks)
        context.coordinator.rendered = reader.marks
        let coordinator = context.coordinator
        DispatchQueue.main.async { [weak view] in
            guard let view, reader.view === view else { return }
            view.fitWidth()
            reader.go(to: reader.page)
            coordinator.observe(view)
            if let quote = reader.pending { reader.pending = nil; reader.reveal(quote) }
            if reader.searchOpen { reader.find() }
        }
        return view
    }

    func updateNSView(_ view: PaperPDFView, context: Context) {
        context.coordinator.owner = self
        if context.coordinator.rendered != reader.marks {
            view.renderHighlights(reader.marks)
            context.coordinator.rendered = reader.marks
        }
    }

    static func dismantleNSView(_ view: PaperPDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        if coordinator.owner.reader.view === view { coordinator.owner.reader.view = nil }
    }

    @MainActor final class Coordinator: NSObject {
        var owner: PDFSurface
        var rendered: [PaperHighlight] = []
        init(owner: PDFSurface) { self.owner = owner }
        func observe(_ view: PaperPDFView) {
            view.finishedSelection = { [weak self, weak view] in
                self?.selectionChanged(Notification(name: .PDFViewSelectionChanged, object: view))
            }
            if let clip = view.documentView?.enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: view)
            NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: .PDFViewSelectionChanged, object: view)
        }
        @objc func scrolled() {
            owner.reader.enterPassage()
            if !owner.reader.toolsPinned { owner.reader.target = nil }
        }
        @objc func pageChanged(_ note: Notification) {
            guard let view = note.object as? PaperPDFView, view === owner.reader.view,
                  let document = view.document, let page = view.currentPage else { return }
            let number = document.index(for: page) + 1
            if number != owner.reader.page {
                owner.reader.page = number
                owner.workspace.saveSoon()
            }
        }
        @objc func selectionChanged(_ note: Notification) {
            let w = owner.workspace
            guard owner.reader === w.reader, let view = note.object as? PaperPDFView, view === owner.reader.view else { return }
            guard NSEvent.pressedMouseButtons == 0 else { return }
            guard let document = view.document,
                  let selection = view.currentSelection, let text = selection.string?.trimmed, !text.isEmpty,
                  let first = selection.pages.first, let last = selection.pages.last else {
                w.selection = nil
                if !w.reader.toolsPinned { w.reader.target = nil }
                return
            }
            let quote = Quote(paperID: owner.paper.id, title: owner.paper.title, page: document.index(for: first) + 1,
                              endPage: document.index(for: last) + 1, text: text)
            w.selection = quote
            let spans = selection.pages.flatMap { page in
                (0..<selection.numberOfTextRanges(on: page)).map { index in
                    let range = selection.range(at: index, on: page)
                    return PaperHighlight(page: document.index(for: page) + 1, start: range.location, end: NSMaxRange(range))
                }
            }
            w.reader.target = ReadingTarget(quote: quote, anchor: view.topRect(selection.bounds(for: last), on: last),
                                             manual: true, ranges: spans)
        }
    }
}
