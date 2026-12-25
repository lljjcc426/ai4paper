import Foundation
import PDFKit
import CoreText

enum Assets {
    static func url(_ name: String) -> URL {
        Bundle.main.url(forResource: name, withExtension: nil)
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/\(name)")
    }
}

struct ReadingError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var oneLine: String { split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

struct Paper: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var authors: String
    var filename: String
    var pageCount: Int
    var characters: Int?
    var folder: UUID?
    var additionalFolders: [UUID]?
    var trashedAt: Date?

    // Keep the first folder in the original index field so old libraries open unchanged.
    var folderIDs: [UUID] {
        get { [folder].compactMap { $0 } + (additionalFolders ?? []) }
        set {
            folder = newValue.first
            additionalFolders = newValue.count > 1 ? Array(newValue.dropFirst()) : nil
        }
    }
    var inLibrary: Bool { !archived && trashedAt == nil }
    var starred = false
    var archived = false
    var page = 1
    var added = Date()
    var opened: Date?
    var reflow: ReflowSummary?
    var readingStyle: ArticleStyle?
    static let example = Paper(id: UUID(uuidString: "A140A9E4-71B1-4BD0-8F1D-6A9503958990")!,
                               title: "What Gets Lost in Average Pooling?", authors: "AI4Paper",
                               filename: "Example.pdf", pageCount: 2)
    var isExample: Bool { id == Self.example.id }
}

struct ReflowSummary: Codable, Equatable {
    var translated: Int
    var total: Int
    var complete: Bool { total > 0 && translated == total }

    init(_ pages: [[Paragraph]]) {
        let text = pages.joined().filter(\.translatable)
        total = text.count
        translated = text.filter { $0.translation != nil }.count
    }
}

struct Paragraph: Codable, Equatable {
    enum Role: String, Codable {
        case title, author, heading, subheading, body, caption, figure, table, formula, tableRow, reference
    }
    var original: String
    var translation: String?
    var role: Role?
    var box: CGRect?
    var endPage: Int?
    var equationNumber: String?
    var visual: VisualContent?
    var formulaText: String?
    var isVisual: Bool { box != nil && (role == .figure || role == .table || role == .formula) }
    // Keep bibliography entries in the reading order and out of both jobs and progress.
    var translatable: Bool { box == nil && role != .author && role != .reference && !original.isEmpty }
}

struct Papers {
    let root: URL
    init(root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AI4Paper", isDirectory: true)) {
        self.root = root
    }
    var indexURL: URL { root.appendingPathComponent("Library.json") }
    var documents: URL { root.appendingPathComponent("Papers", isDirectory: true) }
    func url(_ id: UUID, type: String = "pdf") -> URL {
        if id == Paper.example.id { return Assets.url("Example.\(type)") }
        return documents.appendingPathComponent("\(id.uuidString).\(type)")
    }
    func read(_ id: UUID) throws -> [[Paragraph]] {
        try JSONDecoder().decode([[Paragraph]].self, from: Data(contentsOf: url(id, type: "json")))
    }
    func save(_ pages: [[Paragraph]], for id: UUID) throws {
        guard id != Paper.example.id else { return }
        try JSONEncoder().encode(pages).write(to: url(id, type: "json"), options: .atomic)
    }

    // Keep the PDF text index and older translations intact when building the reading edition.
    func reflowURL(_ id: UUID) -> URL {
        documents.appendingPathComponent(id.uuidString + ".reflow.json")
    }
    func saveReflow(_ pages: [[Paragraph]], for id: UUID) throws {
        guard id != Paper.example.id else { return }
        try JSONEncoder().encode(pages).write(to: reflowURL(id), options: .atomic)
    }

    // Keep page coordinates in the library. Render a crop only for a preview or an explicit send.
    func image(for quote: Quote, maxEdge: CGFloat = 1800) throws -> Data {
        guard let pdf = PDFDocument(url: url(quote.paperID)), let page = pdf.page(at: quote.page - 1),
              let selection = quote.imageBox, !selection.isEmpty else { throw ReadingError("无法读取选区所在的 PDF 页。") }
        // PDFView stores the unrotated page rect. PDFPage.draw applies the display box transform.
        let box = selection.applying(page.transform(for: .cropBox))
        // Link borders are viewer controls, not part of a table or equation.
        for link in page.annotations where link.type == "Link" { link.shouldDisplay = false }
        let scale = min(4, maxEdge / max(box.width, box.height))
        let width = max(1, Int(ceil(box.width * scale)))
        let height = max(1, Int(ceil(box.height * scale)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ReadingError("无法绘制选区。") }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        PDFArtwork(page).draw(page, to: context)
        guard let cgImage = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
            throw ReadingError("无法生成选区图片。")
        }
        return png
    }

    func ingest(_ source: URL, folder: UUID?) throws -> Paper {
        guard let pdf = PDFDocument(url: source), !pdf.isLocked, pdf.pageCount > 0 else {
            throw ReadingError("无法打开「\(source.lastPathComponent)」，请使用未加密的 PDF。")
        }
        var title = (pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? "").oneLine
        let authors = (pdf.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String ?? "").oneLine
        if title.count < 4 || title.lowercased().hasPrefix("untitled") || title.hasSuffix(".pdf") {
            title = ""
        }
        var pages = [[Paragraph]]()
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            let paragraphs: [Paragraph] = autoreleasepool {
                guard let page = pdf.page(at: index) else { return [] }
                let lines = PDFText.lines(page)
                if title.isEmpty && index == 0 { title = PDFText.title(lines) }
                return PDFText.paragraphs(lines).map { Paragraph(original: $0) }
            }
            pages.append(paragraphs)
        }
        let characters = pages.reduce(0) { $0 + $1.reduce(0) { $0 + $1.original.count + 1 } }
        let paper = Paper(title: title.isEmpty ? source.deletingPathExtension().lastPathComponent : title,
                          authors: authors, filename: source.lastPathComponent, pageCount: pdf.pageCount,
                          characters: characters, folder: folder)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: url(paper.id))
        try save(pages, for: paper.id)
        return paper
    }
}

enum PDFText {
    struct Line {
        var text: String
        var box: CGRect
    }

    private static let repairable = CharacterSet(charactersIn: "ﬀﬁﬂﬃﬄﬅﬆ").union(.controlCharacters)
    static func hasMissingGlyphs(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0 == "�" || $0.properties.generalCategory == .privateUse || $0.value == 0 }
    }

    static func normalize(_ string: String) -> String {
        // Expand typographic ligatures without changing exponents, subscripts or math symbols.
        let text = string.oneLine
        guard text.rangeOfCharacter(from: repairable) != nil else { return text }
        return text.replacing(#/[ﬀ-ﬆ\x00-\x1F]/#) {
            $0.output.first!.isASCII ? "�" : $0.output.precomposedStringWithCompatibilityMapping
        }
    }

    // PDFKit flattens I with a subscript s into the English word "Is".
    // Keep typesetting in the reading edition only, using the actual PDF font and baseline.
    static func scriptText(_ source: NSAttributedString) -> String {
        let range = NSRange(location: 0, length: source.length)
        let baseline = NSAttributedString.Key(kCTBaselineOffsetAttributeName as String)
        var size: CGFloat = 0
        source.enumerateAttribute(.font, in: range) { value, _, _ in
            if let font = value as? NSFont { size = max(size, font.pointSize) }
        }
        var result = ""
        var raised: (size: CGFloat, offset: Double)?
        source.enumerateAttributes(in: range) { attributes, r, _ in
            let part = (source.string as NSString).substring(with: r)
            let offset = (attributes[baseline] as? NSNumber)?.doubleValue ?? 0
            let term = part.trimmed
            guard let font = attributes[.font] as? NSFont, font.pointSize < size * 0.84,
                  abs(offset) >= 0.6, (1...16).contains(term.count),
                  !term.contains(#/[{}\n]/#) else { result += part; raised = nil; return }
            let marker = offset > 0 ? "^" : "_"
            let script = term.replacing(" ", with: "")
            if offset > 0, let upper = raised {
                result = String(result.trimmed.dropLast())
                let nested = font.pointSize < upper.size * 0.85 && offset < upper.offset
                result += (nested ? "_{" + script + "}" : script) + "}"
            } else {
                result += marker + "{" + script + "}"
                raised = offset > 0 ? (font.pointSize, offset) : nil
            }
            if part.last?.isWhitespace == true { result += " " }
        }
        return result
    }

    static func lines(_ page: PDFPage, preserveScripts: Bool = false) -> [Line] {
        let bounds = page.bounds(for: .cropBox)
        let selections = page.selection(for: bounds)?.selectionsByLine() ?? []
        return selections.compactMap { selection in
            let box = selection.bounds(for: page)
            let raw = selection.string ?? ""
            let text = normalize(preserveScripts && raw.count > 1 ? selection.attributedString.map(scriptText) ?? raw : raw)
            guard !text.isEmpty, box.height > 0, box.height < bounds.height * 0.13 else { return nil }
            if (box.midY < bounds.minY + 48 || box.midY > bounds.maxY - 38), Int(text) != nil { return nil }
            return Line(text: text, box: box)
        }
    }

    static func title(_ lines: [Line]) -> String {
        let candidates = lines.prefix(14)
        guard let largest = candidates.filter({ $0.text.count > 5 && $0.box.width > 85 }).map(\.box.height).max(),
              let start = candidates.firstIndex(where: { $0.box.height >= largest * 0.87 && $0.box.width > 85 }) else { return "" }
        var result = [lines[start].text]
        for i in (start + 1)..<min(lines.count, start + 3) {
            let line = lines[i]
            guard line.box.height >= largest * 0.87,
                  abs(lines[i-1].box.midY - line.box.midY) <= largest * 1.8 else { break }
            result.append(line.text)
        }
        return String(result.joined(separator: " ").prefix(240))
    }

    // A line, column and page break must all apply the same hyphenation rule.
    static func joinLine(_ part: String, to buffer: inout String, compounds: Set<String>) {
        if buffer.isEmpty { buffer = part; return }
        if buffer.hasSuffix("-"), part.first?.isLetter == true {
            let leftWord = buffer.suffix(80).firstMatch(of: #/\p{L}+-$/#)?.output.lowercased() ?? ""
            let rightWord = part.prefix(while: \.isLetter).lowercased()
            // Long English compounds can occur only at a column or page
            // break. Avoid treating a syllable or a split surname as a word.
            let left = String(leftWord.dropLast())
            let acronym = buffer.hasSuffix(leftWord.uppercased()) || (left.count <= 3 && rightWord.count > 5)
            let knownPair = compounds.contains(left) && compounds.contains(rightWord) &&
                rightWord.count >= 4 && rightWord != "ness" && (buffer.hasSuffix(leftWord) || acronym)
            let chained = buffer.suffix(64).contains(#/[A-Za-z]+-(?:a|the|of|to|and)-$/#) ||
                (part.hasPrefix(rightWord + "-") && rightWord.count >= 4 && compounds.contains(rightWord))
            let modifier = ["cross", "self", "peer"].contains(left) ||
                rightWord.contains(#/^(?:based|centric|aware|guided|written|generated|grounded|adapted)$/#)
            if !compounds.contains(leftWord + rightWord),
               compounds.contains(left + rightWord) || (part.first?.isLowercase == true && !knownPair && !chained && !modifier) {
                buffer.removeLast()
            }
        } else if buffer.last?.isASCII == true || part.first?.isASCII == true {
            buffer += " "
        }
        buffer += part
    }

    static func paragraphs(_ lines: [Line], compounds: Set<String> = [], caption: Bool = false,
                           onParagraph: ((String, ArraySlice<Line>) -> Void)? = nil) -> [String] {
        var first = 0
        var result = [String]()
        var previous: Line?
        var left: CGFloat = 0
        var right: CGFloat = 0
        var buffer = ""
        for (index, line) in lines.enumerated() {
            let box = line.box
            if let last = previous {
                let h = max(1, max(box.height, last.box.height))
                let dy = last.box.midY - box.midY
                let sameBaseline = abs(dy) < 0.42 * h
                let columnChange = dy < -0.45 * h || box.maxX < left || box.minX > right + 2 * h
                let shortEnd = last.box.maxX < right - 0.72 * h && last.text.last.map(".?!。！？:".contains) == true
                let indent = box.minX > left + 0.67 * h && last.box.minX < left + 0.5 * h && last.text.contains(#/[.!?。]$/#)
                let afterHeading = last.text.count < 80 && !last.text.hasPrefix("•") && (last.box.width < box.width * 0.62 ||
                    (last.box.height > 1.14 * box.height && buffer == last.text))
                let fontChange = abs(box.height - last.box.height) > 0.28 * h
                let gap = dy > 1.63 * h
                let split = columnChange || (!sameBaseline && (gap || shortEnd || afterHeading || indent || fontChange))
                if (caption ? gap || columnChange : split) || buffer.count > 2400 {
                    onParagraph?(buffer, lines[first..<index])
                    first = index
                    result.append(buffer)
                    buffer = ""
                }
            }
            if buffer.isEmpty {
                left = box.minX
                right = box.maxX
            } else {
                left = min(left, box.minX)
                right = max(right, box.maxX)
            }
            joinLine(line.text, to: &buffer, compounds: compounds)
            previous = line
        }
        if !buffer.isEmpty {
            onParagraph?(buffer, lines[first...])
            result.append(buffer)
        }
        return result
    }
}
