import SwiftUI
import PDFKit

@Observable @MainActor
final class ReaderState {
    var paperID: UUID?
    var pages: [[Paragraph]] = []
    var page = 1
    var count = 1
    var bilingual = false
    var paragraphTarget: Int?
    var clipping = false
    var textSize: CGFloat = 16
    var search = ""
    var searchOpen = false
    var didSearch = false
    var matches: [PDFSelection] = []
    var match = 0
    @ObservationIgnored weak var view: PaperPDFView?
    @ObservationIgnored var pending: Quote?

    var paragraphs: [Paragraph] { pages.indices.contains(page - 1) ? pages[page - 1] : [] }
    var pageTranslated: Bool { paragraphs.allSatisfy { $0.translation != nil } }
    var allTranslated: Bool { pages.allSatisfy { page in page.allSatisfy { $0.translation != nil } } }

    func go(to number: Int) {
        page = min(count, max(1, number))
        if !bilingual, let view, let target = view.document?.page(at: page - 1) {
            view.go(to: target)
        }
    }

    func zoom(_ delta: Int) {
        if bilingual { textSize = delta == 0 ? 16 : min(28, max(12, textSize + CGFloat(delta))) }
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
            paragraphTarget = index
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
        } else { super.mouseDown(with: event) }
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
    }

    static func dismantleNSView(_ view: PaperPDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        if coordinator.owner.reader.view === view { coordinator.owner.reader.view = nil }
    }

    @MainActor final class Coordinator: NSObject {
        var owner: PDFSurface
        init(owner: PDFSurface) { self.owner = owner }
        func observe(_ view: PaperPDFView) {
            NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: view)
            NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: .PDFViewSelectionChanged, object: view)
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
            guard let document = view.document,
                  let selection = view.currentSelection, let text = selection.string?.trimmed, !text.isEmpty,
                  let first = selection.pages.first, let last = selection.pages.last else { w.selection = nil; return }
            w.selection = Quote(paperID: owner.paper.id, title: owner.paper.title, page: document.index(for: first) + 1,
                                endPage: document.index(for: last) + 1, text: text)
        }
    }
}

// A wrapping, selectable paragraph. Selection is reported for both source text and translations.
struct SelectableParagraph: NSViewRepresentable {
    let value: String
    let font: NSFont
    let translation: Bool
    let onSelect: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }
    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView()
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.delegate = context.coordinator
        return view
    }
    func updateNSView(_ view: NSTextView, context: Context) {
        context.coordinator.owner = self
        guard view.string != value || context.coordinator.size != font.pointSize else { return }
        context.coordinator.size = font.pointSize
        let style = NSMutableParagraphStyle()
        style.lineSpacing = translation ? 6 : 4
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style
        ]
        if translation {
            attrs[.underlineStyle] = NSUnderlineStyle.single.union(.patternDot).rawValue
            attrs[.underlineColor] = NSColor.tertiaryLabelColor
        }
        view.textStorage?.setAttributedString(NSAttributedString(string: value, attributes: attrs))
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, let container = nsView.textContainer, let manager = nsView.layoutManager else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(manager.usedRect(for: container).height) + 2)
    }
    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: SelectableParagraph
        var size: CGFloat = 0
        init(owner: SelectableParagraph) { self.owner = owner }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let text = (view.string as NSString).substring(with: view.selectedRange()).trimmed
            if !text.isEmpty || view.window?.firstResponder === view { owner.onSelect(text) }
        }
    }
}
