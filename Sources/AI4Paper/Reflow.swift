import Foundation
import PDFKit
import Vision

/// A reading edition is ordered like an article. Page boundaries are retained only for citations.
enum Reflow {
    typealias Line = PDFText.Line
    typealias Role = Paragraph.Role

    static func build(_ paper: Paper, files: Papers, reusing edition: [[Paragraph]]? = nil, progress: (Int) async -> Void = { _ in }) async throws -> [[Paragraph]] {
        guard let pdf = PDFDocument(url: files.url(paper.id)) else { throw ReadingError("无法打开原 PDF。") }
        let old = try edition ?? files.read(paper.id)
        var pages = [[Paragraph]]()
        // Count page occurrences, not individual lines, so repeated labels inside one diagram survive.
        func margin(_ line: Line, _ bounds: CGRect) -> String? {
            let y = (line.box.midY - bounds.minY) / bounds.height
            guard (y < 0.085 || y > 0.865), line.text.count < 80 else { return nil }
            // The same words in an illustration or table can occur near the page edge.
            // Only repeated text at the same baseline is a running header/footer.
            let text = line.text.replacing(#/^\d+\s+|\s+\d+$/#, with: "")
            return "\(Int((y * 100).rounded())) \(text)"
        }
        var margins = [String: Int]()
        var extracted = [[Line]]()
        for i in 0..<pdf.pageCount {
            try Task.checkCancellation()
            guard let page = pdf.page(at: i) else { extracted.append([]); continue }
            let bounds = page.bounds(for: .cropBox)
            let lines = autoreleasepool { PDFText.lines(page, preserveScripts: true) }
            extracted.append(lines)
            for key in Set(lines.compactMap({ margin($0, bounds) })) { margins[key, default: 0] += 1 }
        }
        // Collect intact words too. When a line ends in a hyphen, a spelling
        // seen elsewhere in the paper takes precedence over a guessed join.
        var compounds = Set<String>()
        for line in extracted.joined() {
            // Look ahead to record both pairs in a multi-hyphen term.
            for match in line.text.matches(of: #/[A-Za-z]+-(?=([A-Za-z]+))|[A-Za-z]*[a-z][A-Z][A-Za-z]+|[A-Z]{4,}(?=\d)|(?!^)\b[a-z]{3,}\b(?!-)|\b[A-Z]{2,}\b/#) {
                let word = match.output.0.lowercased()
                if let next = match.1 {
                    compounds.insert(word + next.lowercased())
                    compounds.insert(String(word.dropLast()))
                } else {
                    compounds.insert(word)
                }
            }
        }
        for i in 0..<pdf.pageCount {
            try Task.checkCancellation()
            await progress(i + 1)
            guard let page = pdf.page(at: i) else { pages.append(old.indices.contains(i) ? old[i] : []); continue }
            let bounds = page.bounds(for: .cropBox)
            let analysis = await PageAnalysis.read(page, lines: extracted[i], first: i == 0, compounds: compounds)
            var headerBottom = bounds.maxY - 16
            var lines = extracted[i].filter { line in
                guard let key = margin(line, bounds) else { return true }
                // A score such as 7/10 inside a panel is not a page counter.
                if analysis.panels.contains(where: { $0.contains(line.box.center) }) { return true }
                let keep = margins[key] == 1 && !line.text.contains(#/^\d+\s*\/\s*\d+$/#)
                if !keep, line.box.midY > bounds.midY {
                    headerBottom = min(headerBottom, line.box.minY - 5)
                }
                return keep
            }
            // Some journals put the byline notes at the foot of the first
            // text column, even if the abstract occupies the entire first page.
            var authorNotes = [String]()
            if i < 2 {
                lines.removeAll { line in
                    guard line.box.midY < bounds.minY + 0.16 * bounds.height,
                          line.text.contains(#/^(?:\^\{[∗*†‡]\}|[∗*†‡])\s*(?i:equal contribution|corresponding authors?)\.?$/#) else { return false }
                    authorNotes.append(line.text)
                    return true
                }
            }
            for j in lines.indices where lines[j].text.contains(PageAnalysis.fusedWords) {
                lines[j].text = analysis.restoreSpacing(lines[j].text)
            }
            var blocks = autoreleasepool {
                layout(lines: lines.isEmpty ? analysis.text : lines, bounds: bounds,
                       title: paper.title, number: i + 1, analysis: analysis, compounds: compounds,
                       previous: pages.last?.last, headerBottom: headerBottom)
            }
            if lines.contains(where: { $0.text.contains("√") }) {
                analysis.restoreRadicals(in: &blocks, page: page)
            }
            if paper.isExample {
                // The bundled example has hand-edited text and translations. Keep their exact wording.
                let visual = blocks.first { $0.role == .figure }
                blocks = old[i].enumerated().map { index, p in
                    var item = p
                    item.role = i == 0 && index == 0 ? .title : role(p.original)
                    return item
                }
                if let visual, let pos = blocks.firstIndex(where: { $0.role == .caption }) {
                    blocks.insert(visual, at: pos)
                }
            }
            // Even without a vision model the printed expression has a selectable text fallback.
            for j in blocks.indices where blocks[j].role == .formula {
                if let box = blocks[j].box {
                    blocks[j].formulaText = page.selection(for: box)?.string?.trimmed
                }
            }
            pages.append(blocks)
            if !authorNotes.isEmpty {
                let text = authorNotes.joined(separator: "\n")
                if let author = pages[0].firstIndex(where: { $0.role == .author }) {
                    pages[0][author].original += "\n" + text
                } else {
                    pages[i].append(Paragraph(original: text, role: .author))
                }
            }
        }
        joinContinuations(&pages, compounds: compounds)
        reconcileScripts(&pages)
        for p in pages.indices {
            for i in pages[p].indices where pages[p][i].original.contains("http") {
                pages[p][i].original = pages[p][i].original
                    .replacing(#/(https?:) +\/\//#) { String($0.1) + "//" }
                    .replacing(#/(https?:\/\/\S+[\/=]) +(?=[a-zA-Z0-9_-]+[\/\.])/#) { String($0.1) }
            }
        }
        // Match the final paragraphs, including text continued from another column or page.
        for p in pages.indices where old.indices.contains(p) && !paper.isExample {
            for j in pages[p].indices where pages[p][j].isVisual {
                let region = pages[p][j]
                pages[p][j].visual = old[p].first {
                    $0.role == region.role && $0.box == region.box && $0.equationNumber == region.equationNumber
                }?.visual
            }
            let translations = Dictionary(old[p].compactMap { item in
                item.translation.map { (item.original.oneLine, $0) }
            }, uniquingKeysWith: { a, _ in a })
            for j in pages[p].indices where pages[p][j].translatable {
                let source = pages[p][j].original.oneLine
                if let value = translations[source], !TranslationText.needsChinese(source, value) {
                    pages[p][j].translation = value
                }
            }
        }
        return pages
    }

    // Some PDF runs contain only one index so the local font size has no
    // baseline for comparison. Reuse the same fully typeset symbol elsewhere.
    static func reconcileScripts(_ pages: inout [[Paragraph]]) {
        let symbol = #/\b[A-Z]\^\{[a-z′_]+\}_\{[a-z]\}/#
        let known = Set(pages.joined().flatMap { item in item.original.matches(of: symbol).map { String($0.output) } })
        for p in pages.indices {
            for i in pages[p].indices where pages[p][i].translatable {
                pages[p][i].original = pages[p][i].original
                    .replacing(#/\b([A-Za-z]{2,}) +_(?=[A-Za-z]{2,}\()/#) { String($0.1) + "_" }
                    .replacing(#/([Α-ωϵ])(?=(?:is|of|in|to|at|as|by|on|and|denotes|represents|controls|for|with)\b)/#) { String($0.1) + " " }
                    .replacing(#/([a-z]{2,})(?=\^\{[†‡∗*]\}[A-Z])/#) { String($0.1) + " " }
                var text = pages[p][i].original
                guard text.contains("_{") || text.contains("^{") else { continue }
                text = text.replacing(#/(\^\{[a-z]+)\}\s+([a-z])\s+_\s+_\{/#) { String($0.1) + "_" + String($0.2) + "}_{" }
                text = text.replacing(#/\b([A-Z])([a-z′_]+)(_\{[a-z]\})/#) { match in
                    let full = String(match.1) + "^{" + String(match.2) + "}" + String(match.3)
                    return known.contains(full) ? full : String(match.output.0)
                }
                text = text.replacing(#/\b([A-Z]\^\{[a-z′_]+\}) ([a-z])\b/#) { match in
                    let full = String(match.1) + "_{" + String(match.2) + "}"
                    return known.contains(full) ? full : String(match.output.0)
                }
                pages[p][i].original = text.replacing(#/\} +(?=[,.:;)])/#, with: "}")
                    .replacing(#/\}(?=(?:[a-z]{3,}|is|of|at|as|by|in|to|on)\b)/#, with: "} ")
                    .replacing(#/(\^\{[†‡∗*]\})(?=[A-Z])/#) { String($0.1) + " " }
                    .replacing(#/\b([A-Z]) +(?=\^\{)/#) { String($0.1) }
                    .replacing(#/([a-z]{3,})\((?=[A-Z][_^]\{)/#) { String($0.1) + " (" }
                    .replacing(#/\)\.(?=[A-Z][a-z])/#, with: "). ")
                    .replacing(#/([a-z]{3,})(?=[˜¯] *[A-Za-zΑ-ω][_^]\{)/#) { String($0.1) + " " }
                    .replacing(#/([˜¯]) *([A-Za-zΑ-ω])(?=[_^]\{)/#) { String($0.2) + ($0.1 == "˜" ? "\u{303}" : "\u{304}") }
            }
        }
    }

    static func joinContinuations(_ pages: inout [[Paragraph]], compounds: Set<String> = []) {
        let floats: Set<Role?> = [.figure, .table, .caption, .tableRow]
        // A floating figure, table or author note can interrupt a sentence.
        func floating(_ block: Paragraph) -> Bool {
            floats.contains(block.role) || (block.role == .body && block.original.contains(#/^\^\{(?:[†‡∗*]|\d{1,2})\}\s*\p{L}/#))
        }
        for p in pages.indices {
            var following: Int?
            for j in pages[p].indices.reversed() where !floating(pages[p][j]) {
                if let k = following, k > j + 1, let merged = joined(pages[p][j], pages[p][k], compounds: compounds) {
                    pages[p][j] = merged
                    pages[p].remove(at: k)
                }
                following = j
            }
        }
        for i in pages.indices.dropFirst().reversed() {
            guard let k = pages[i].firstIndex(where: { !floating($0) }) else { continue }
            var p = i-1
            while p > 0 && pages[p].allSatisfy(floating) { p -= 1 }
            guard let j = pages[p].lastIndex(where: { !floating($0) }) else { continue }
            let previous = pages[p][j], first = pages[i][k]
            let continuedEntry = previous.role == .reference && first.role == .reference &&
                !first.original.contains(#/^(?:\[\d+\]|\d+\.)\s/#) &&
                !previous.original.contains(#/[.!?)]$/#)
            if continuedEntry {
                PDFText.joinLine(first.original, to: &pages[p][j].original, compounds: compounds)
            } else if let merged = joined(previous, first, compounds: compounds) {
                pages[p][j] = merged
            } else { continue }
            pages[p][j].endPage = first.endPage ?? (i + 1)
            pages[i].remove(at: k)
        }
    }

    private static func joined(_ previous: Paragraph, _ next: Paragraph, compounds: Set<String>, sameRun: Bool = false) -> Paragraph? {
        guard (previous.role == .body || (sameRun && previous.role == .caption)), next.role == .body,
              previous.translation == nil, next.translation == nil,
              let end = previous.original.last, !".!?。！？:".contains(end),
              next.original.first?.isLowercase == true || "-,;(∈".contains(end) || next.original.hasPrefix("(") || (sameRun && next.original.contains(#/^(?:[A-Z]{2,}\b|[A-Za-zΑ-ω]\s*=)/#)) else { return nil }
        var combined = previous
        PDFText.joinLine(next.original, to: &combined.original, compounds: compounds)
        return combined
    }

    private static let referenceHeading = #/(?i)^(?:(?:\d+(?:\.\d+)*|[IVXLCDM]+|[A-Z])\.?\s+)?(?:references|bibliography|参考文献)[.:：]?$/#

    static func role(_ text: String) -> Role {
        if text.contains(referenceHeading) { return .heading }
        if text.contains(#/^TABLE [IVXLCDM]+(?:$|[. ]\s*[A-Z])/#) { return .caption }
        if text.contains(#/^[IVXLCDM]+\.\s+[A-Z][A-Z &-]{3,}$/#) { return .heading }
        if text.firstMatch(of: #/(?i)^(?:fig(?:ure)?\.?|table|图|表)\s*[A-Z]?\d+[a-z]?(?:\s*[:.：]|\s+\|)/#) != nil { return .caption }
        if text.firstMatch(of: #/(?i)^(?:abstract|introduction|conclusions?|acknowledg[e]?ments?(?: and disclosure of funding)?|limitations|appendix|(?:\w+ )?paper checklist|contents|supplementary material|摘要|引言)$/#) != nil { return .heading }
        if text.contains(#/^[A-Z]\. \p{Lu}[\p{L}-]+ (?:are|is|and|was|received)\b/#) { return .body }
        if text.count < 110, !text.contains(#/[a-z]\.\s+[A-Z][a-z]+\s/#) || text.count < 60, text.last.map({ !".,;:。；".contains($0) }) == true,
           let match = text.firstMatch(of: #/^((?:\d{1,2}|[A-Z])(?:\.\d+)*)\.?\s+[A-Z\p{Han}]/#) {
            return match.1.contains(".") ? .subheading : .heading
        }
        return .body
    }

    static func layout(lines raw: [Line], bounds: CGRect, title: String, number: Int,
                       analysis: PageAnalysis = PageAnalysis(), compounds: Set<String> = [], previous: Paragraph? = nil,
                       headerBottom: CGFloat? = nil) -> [Paragraph] {
        let filtered = raw.compactMap { line -> Line? in
            let t = line.text, y = line.box.midY - bounds.minY
            // A short horizontal arXiv identifier can be the last line of a reference.
            if t.lowercased().hasPrefix("arxiv:") && (line.box.height > line.box.width ||
                (number == 1 && y > bounds.height * 0.92)) { return nil }
            if number == 1 && y < bounds.height * 0.08 && (y < bounds.height * 0.05 ||
                t.contains(#/(?i)^(?:proceedings of |\d+(?:st|nd|rd|th) conference)/#)) { return nil }
            if (y < bounds.height * 0.085 || y > bounds.height * 0.91) && Int(t) != nil { return nil }
            if number > 1 && y > bounds.height * 0.865 && t.count < 80 &&
                (t.hasPrefix("\(number) ") || t.hasSuffix(" \(number)") || t == title) { return nil }
            // The page number can be appended to the final caption by PDFKit.
            if y < bounds.height * 0.085, abs(line.box.maxX - bounds.midX) < 9,
               t.hasSuffix(". \(number)") {
                return Line(text: String(t.dropLast(String(number).count + 1)), box: line.box)
            }
            if t.unicodeScalars.contains("\u{FE01}") {
                // Some PDF math fonts emit a variation selector after every delimiter.
                return Line(text: String(t.unicodeScalars.filter { $0 != "\u{FE01}" }), box: line.box)
            }
            return line
        }
        guard !filtered.isEmpty else { return [] }
        let flow = PageFlow(filtered, bounds: bounds)
        let lines = PageFlow.unrollHeadings(PageFlow.alignLabels(flow.lines))
        let column = flow.column, twoColumns = flow.gutter != nil
        var consumed = Set<Int>()
        var inserts = [Int: [Paragraph]]()
        let captions = lines.indices.filter { role(lines[$0].text) == .caption }

        // Recover the source grid as well as bilingual rows for text-heavy tables.
        if captions.count == 1, let i = captions.first, lines[i].text.lowercased().hasPrefix("table"),
           lines[i].box.midY > bounds.midY, lines.prefix(i).allSatisfy({ $0.text.count < 12 }) {
            var first = i + 1
            while first < lines.count, lines[first-1].box.minY - lines[first].box.maxY < 6,
                  lines[first-1].box.width > bounds.width * 0.49 && !lines[first-1].text.hasSuffix(".") { first += 1 }
            let cells = Array(lines.dropFirst(first))
            if !cells.contains(where: { $0.box.height > 1.25 * lines[i].box.height }),
               let (box, rows) = textTable(cells, bounds: bounds) {
                inserts[first] = [Paragraph(original: "表格", role: .table, box: box)] + rows
                consumed.formUnion(first..<lines.count)
            }
        }

        // Preserve the original table cells and rules, including subscripts and mathematical notation.
        for table in analysis.tables {
            let cells = lines.indices.filter { !consumed.contains($0) && table.contains(lines[$0].box.center) && !captions.contains($0) }
            guard let index = cells.first, cells.count >= 3 else { continue }
            let cellsBox = cells.reduce(table) { $0.union(lines[$1].box) }
            var region = cellsBox.insetBy(dx: -6, dy: -7).intersection(bounds)
            // Keep the padding clear of both the caption and the next paragraph.
            for line in lines where region.intersects(line.box) {
                if line.box.minY >= cellsBox.maxY {
                    region.size.height = max(cellsBox.maxY, line.box.minY - 1) - region.minY
                } else if line.box.maxY <= cellsBox.minY {
                    let bottom = min(cellsBox.minY, line.box.maxY + 1)
                    region.size.height = region.maxY - bottom
                    region.origin.y = bottom
                }
            }
            inserts[index, default: []].append(Paragraph(original: "表格", role: .table, box: region))
            let content = cells.map { lines[$0] }
            if let rows = analysis.textRows[table] {
                inserts[index, default: []] += rows
            } else if let (_, rows) = textTable(content, bounds: bounds) {
                inserts[index, default: []] += rows
            }
            consumed.formUnion(lines.indices.filter { region.contains(lines[$0].box.center) && !captions.contains($0) })
        }

        for index in captions {
            let caption = lines[index]
            let table = caption.text.lowercased().hasPrefix("table") || caption.text.hasPrefix("表")
            let x = caption.box.minX
            // A centered caption can be much narrower than its illustration. Use the
            // text margins for the crop, with a hard stop at the opposite column.
            let across = twoColumns && x < bounds.midX && caption.box.maxX > bounds.midX
            let width = across ? flow.right + column - flow.left : max(column, caption.box.width)
            let origin: CGFloat
            if across { origin = flow.left }
            else if twoColumns { origin = flow.startX(caption) }
            else if abs(caption.box.midX - bounds.midX) < 10 { origin = bounds.midX - width / 2 }
            else { origin = x }
            var span = CGRect(x: min(origin, x) - 12, y: bounds.minY,
                              width: max(origin + width, caption.box.maxX) - min(origin, x) + 24,
                              height: bounds.height).intersection(bounds)
            if let gutter = flow.gutter, !across {
                if caption.box.midX < gutter { span.size.width = gutter - span.minX }
                else { span = span.intersection(CGRect(x: gutter, y: bounds.minY, width: bounds.width / 2, height: bounds.height)) }
            }
            let nearby = lines.indices.filter { span.insetBy(dx: 2, dy: 0).intersects(lines[$0].box) }
            if table {
                // Captions can be *below* the table. Do not consume the paragraph
                // following one as a second, unruled table.
                if inserts.values.joined().contains(where: { block in
                    guard block.role == .table, let box = block.box else { return false }
                    return span.contains(box.center) && (-3...caption.box.height * 2).contains(box.minY - caption.box.maxY)
                }) { continue }

                // Narrow tables inset beside a paragraph can precede their own caption in PDFKit order.
                if !twoColumns, width > caption.box.width * 1.24, let sibling = lines.indices.first(where: {
                    lines[$0].box.maxX < x && abs(lines[$0].box.midY - caption.box.midY) < 1.45 * caption.box.height
                }) {
                    var label = [index]
                    while let last = label.last, last+1 < lines.count {
                        let next = lines[last+1]
                        guard abs(next.box.minX-x) < 5, next.box.maxX < caption.box.maxX + 6,
                              lines[last].box.midY - next.box.midY < 1.5 * caption.box.height,
                              lines[last].box.midY > next.box.midY else { break }
                        label.append(last+1)
                    }
                    let labelBottom = lines[label.last!].box.minY
                    let cells = lines.indices.filter {
                        let r = lines[$0].box
                        return r.maxY <= labelBottom + 2 && r.minX >= x - 5 && r.maxX <= caption.box.maxX + 8
                    }.sorted { lines[$0].box.midY > lines[$1].box.midY }
                    var rows = [Int](), bottom = labelBottom
                    for k in cells {
                        let r = lines[k].box
                        if (rows.isEmpty ? bottom - r.maxY > 14 : bottom - r.maxY > 8) || captions.contains(k) { break }
                        rows.append(k)
                        bottom = min(bottom, r.minY)
                    }
                    if rows.count >= 3 {
                        var region = rows.reduce(CGRect.null) { $0.union(lines[$1].box) }.insetBy(dx: -5, dy: -3)
                        region.size.height = min(region.height, labelBottom - region.minY)
                        // Vision and the PDF can place the same table at different indices.
                        for key in Array(inserts.keys) {
                            inserts[key]?.removeAll { $0.role == .table && $0.box.map { region.contains($0.center) } == true }
                        }
                        let text = label.map { lines[$0].text }.joined(separator: " ")
                        inserts[sibling, default: []] += [Paragraph(original: text, role: .caption),
                            Paragraph(original: "表格", role: .table, box: region.intersection(bounds))]
                        consumed.formUnion(rows)
                        consumed.formUnion(label)
                        continue
                    }
                }
                // An IEEE table number sits on its own line above a centered small-caps title.
                if caption.text.contains(#/^TABLE [IVXLCDM]+$/#) {
                    var first = index + 1
                    while first < lines.count, abs(lines[first].box.midX - caption.box.midX) < 10,
                          lines[first].box.height < caption.box.height * 1.2,
                          lines[first-1].box.midY - lines[first].box.midY < caption.box.height * 1.7,
                          lines[first].text == lines[first].text.uppercased() { first += 1 }
                    guard first < lines.count, !consumed.contains(first) else { continue }
                    let halfWidth = abs(caption.box.midX - bounds.midX) < 10 ? bounds.width/2 : column/2
                    var rect = CGRect.null
                    var cells = [Int]()
                    for k in first..<lines.count {
                        let r = lines[k].box
                        if abs(r.midX - caption.box.midX) > halfWidth || captions.contains(k) ||
                            (!rect.isNull && (rect.minY - r.maxY > 13 || r.minY > rect.maxY)) ||
                            (r.width > halfWidth * 1.7 && !lines[k].text.contains(#/\d/#)) { break }
                        rect = rect.union(r)
                        cells.append(k)
                    }
                    if cells.count >= 3 && cells.contains(where: { lines[$0].text.filter(\.isNumber).count >= 3 }) {
                        let region = rect.insetBy(dx: -7, dy: -6).intersection(bounds)
                        inserts[first, default: []].append(Paragraph(original: "表格", role: .table, box: region))
                        consumed.formUnion(cells)
                    }
                    continue
                }
                // Fallback for tables with no detectable grid.
                var cursor = index + 1
                while cursor < lines.count, lines[cursor-1].box.width > width * 0.72,
                      abs(lines[cursor].box.minX - x) < 5, !lines[cursor-1].text.hasSuffix("."),
                      abs(lines[cursor-1].box.minY - lines[cursor].box.maxY) < 5,
                      lines[cursor].box.height >= caption.box.height * 0.83 { cursor += 1 }
                guard cursor < lines.count, !consumed.contains(cursor) else { continue }
                var rect = CGRect.null
                var cells = [Int]()
                for k in nearby where k >= cursor {
                    let r = lines[k].box
                    if r.height > caption.box.height * 1.12 || (!rect.isNull && rect.minY - r.maxY > 13)
                        || captions.contains(k) || consumed.contains(k) { break }
                    if r.width > width * 0.88 && lines[k].text.filter(\.isNumber).count < 3 && !cells.isEmpty { break }
                    cells.append(k)
                    rect = rect.union(r)
                }
                if cells.count >= 3 && cells.contains(where: { lines[$0].text.filter(\.isNumber).count >= 3 }) {
                    let box = CGRect(x: span.minX, y: rect.minY-5, width: span.width, height: rect.height+10)
                    inserts[cursor, default: []].append(Paragraph(original: "表格", role: .table, box: box.intersection(bounds)))
                    consumed.formUnion(cells)
                }
                continue
            }
            // A figure ends at its caption. Search upwards for the preceding paragraph or byline.
            let bottom = caption.box.maxY + 1
            var top = inserts.values.joined().compactMap(\.box).filter { $0.intersects(span) && $0.minY > bottom }
                .map(\.minY).min() ?? headerBottom ?? bounds.maxY - 16
            // Follow adjacent panels up from the caption, including the gap
            // for subcaptions. A form wrapping the whole page cannot qualify.
            var artwork = CGRect.null
            for panel in analysis.panels.sorted(by: { $0.minY < $1.minY }) {
                let edge = artwork.isNull ? bottom : artwork.maxY
                if panel.width >= span.width * 0.22, panel.height >= 20,
                   panel.minX >= span.minX, panel.maxX <= span.maxX,
                   panel.minY >= bottom - 2, panel.maxY <= top + 2,
                   panel.minY - edge <= 3 * caption.box.height {
                    artwork = artwork.union(panel)
                }
            }
            // Keep a preceding rule or shaded paragraph out of full-width panels.
            if artwork.width > span.width * 0.85 { top = min(top, artwork.maxY + 2) }
            // Even a full line in a narrow column may have only a few words.
            // Follow aligned prose to its short last line, including a broken word.
            let above = nearby.filter { lines[$0].box.midY > bottom }.sorted { lines[$0].box.midY > lines[$1].box.midY }
            var lastBody = [CGFloat: CGRect]()
            for k in above {
                let line = lines[k], box = line.box
                if artwork.contains(box.center) || (box.height > box.width && line.text == title) { continue }
                let margin = flow.startX(line)
                let label = box.height < caption.box.height * 0.85 || line.text.hasPrefix("“")
                    || line.text.matches(of: #/[_^]\{[^}]*\}/#).count >= 3
                let aligned = abs(box.minX - margin) < box.height * 1.5
                let tail = lastBody[margin].map { (0.55...1.65).contains(($0.midY - box.midY) / $0.height) } ?? false
                // Separated panel labels can share a PDF text run across the page.
                let dense = CGFloat(line.text.filter { !$0.isWhitespace }.count) * box.height * 1.1 >= box.width
                let prose = aligned && (tail || (dense && box.width > column * 0.68 && line.text.filter(\.isLetter).count >= 12))
                if !label && prose { lastBody[margin] = box }
                if consumed.contains(k) || captions.contains(k) || line.text.contains("@")
                    || (number == 1 && line.text.contains(#/\b(University|Institute|Laboratory|Lab)\b/#))
                    || line.text == title || (box.height > caption.box.height && role(line.text) == .heading)
                    || (!label && (prose || (line.text.count > 18 && line.text.hasSuffix(".")))) {
                    top = min(top, box.minY - 1)
                }
            }
            guard top - bottom > 22 else { continue }
            let area = CGRect(x: span.minX, y: bottom, width: span.width, height: top-bottom)
            let ink = analysis.inkBounds(in: area, maxGap: top == (headerBottom ?? bounds.maxY - 16) ? area.height : 32)
            let crop = (ink ?? .null).union(artwork.intersection(area))
            guard !crop.isNull, crop.height > 18 else { continue }
            let labels = nearby.filter {
                let line = lines[$0]
                return crop.insetBy(dx: -2, dy: -2).contains(line.box.center) ||
                    (area.contains(line.box.center) && line.box.minY > crop.maxY &&
                     line.box.midY - crop.maxY < 30 && line.box.height <= caption.box.height && line.text.count < 25)
            }
            consumed.formUnion(labels)
            inserts[index, default: []].append(Paragraph(original: "插图", role: .figure, box: crop))
        }

        for (indices, display) in flow.displays(lines, excluding: consumed, bounds: bounds) {
            inserts[indices.min()!, default: []].append(display)
            consumed.formUnion(indices)
        }

        // A fraction may be spread across several short PDF runs. The surrounding
        // text supplies the vertical bounds more reliably than a single baseline.
        for i in lines.indices where !consumed.contains(i) && lines[i].text.hasSuffix("=") {
            let anchor = lines[i].box
            guard anchor.width < column * 0.45, anchor.height > 12 else { continue }
            let group = lines.indices.filter { j in
                let r = lines[j].box
                return !consumed.contains(j) && abs(r.midY-anchor.midY) < anchor.height * 0.83 &&
                    r.width < column * 0.28 && abs(r.midX-anchor.midX) < column * 0.32
            }
            let box = group.reduce(CGRect.null) { $0.union(lines[$1].box) }
            if group.count >= 3, abs(box.midX-bounds.midX) < column * 0.12,
               !group.contains(where: { lines[$0].text.contains(#/\(\d+\)$/#) }) {
                inserts[group[0], default: []].append(Paragraph(original: "公式", role: .formula,
                                                               box: box.insetBy(dx: -5, dy: -2).intersection(bounds)))
                consumed.formUnion(group)
            }
        }

        // A displayed equation and its right-aligned number can be split into dozens of PDF runs.
        for i in lines.indices where !consumed.contains(i) {
            let line = lines[i]
            // An isolated centered expression may have no equation number.
            if !twoColumns, abs(line.box.midX - bounds.midX) < 10, line.box.width < column * 0.7,
               line.text.contains(#/^\S{1,10}\s*[=∝∈]/#),
               !lines.indices.contains(where: { $0 != i && abs(lines[$0].box.midY-line.box.midY) < 9 }) {
                let region = line.box.insetBy(dx: -6, dy: -4).intersection(bounds)
                inserts[i, default: []].append(Paragraph(original: "公式", role: .formula, box: region))
                consumed.insert(i)
                if i+1 < lines.count, lines[i+1].text == "." { consumed.insert(i+1) }
                continue
            }
            guard let label = line.text.firstMatch(of: #/\((\d+[a-z]?)\)\s*$/#),
                  line.box.width < column * 0.78, line.box.maxX > bounds.minX + column * 0.8 else { continue }
            let y = line.box.midY
            let center = lines.indices.filter {
                let r = lines[$0].box
                if twoColumns && (line.box.midX < bounds.midX) != (r.midX < bounds.midX) { return false }
                let tolerance: CGFloat = r.width < column * 0.4 && r.height <= line.box.height ? 13 : 9
                return !consumed.contains($0) && abs(r.midY - y) < tolerance
            }
            let text = center.map { lines[$0].text }.joined()
            guard text.contains(#/[=+−∑∈∥∇∝∼√∫|]/#) || (text.count < 90 && center.count >= 3) else { continue }
            let rect = center.reduce(CGRect.null) { $0.union(lines[$1].box) }
            let crop = CGRect(x: line.box.maxX-column-3, y: rect.minY-3, width: column+6, height: rect.height+4).intersection(bounds)
            inserts[center[0], default: []].append(Paragraph(original: "公式", role: .formula, box: crop, equationNumber: String(label.1)))
            consumed.formUnion(center)
        }

        if number == 1 || lines.first?.text == title {
            let detected = PDFText.title(lines)
            let target = title.lowercased().oneLine
            if let start = lines.prefix(15).firstIndex(where: {
                $0.text.count > 5 && (target.hasPrefix($0.text.lowercased()) || detected.hasPrefix($0.text))
            }) {
                var end = start + 1
                var heading = lines[start].text
                while end < lines.count && end < start+4 {
                    if heading.lowercased() == target { break }
                    let next = heading + " " + lines[end].text
                    if !target.hasPrefix(next.lowercased()) && !detected.hasPrefix(next) { break }
                    heading = next
                    end += 1
                }
                inserts[start, default: []].append(Paragraph(original: heading, role: .title))
                consumed.formUnion(0..<end)
                if end < lines.count && lines[end].text.lowercased() == "supplementary material" { end += 1 }
                var authors = [String]()
                let frontEnd = lines[end...].firstIndex { $0.text.contains(#/(?i)^(?:abstract|keywords|introduction|摘要|关键词)\b/#) }
                for k in end..<lines.count {
                    let t = lines[k].text
                    if consumed.contains(k) || captions.contains(k) || role(t) != .body || k == frontEnd ||
                        (frontEnd == nil && analysis.startsLongParagraph(at: lines[k].box)) ||
                        (t.count > 80 && !t.contains("@") && !t.hasPrefix("^{") &&
                         !(frontEnd != nil && (t.contains("^{") || t.filter({ $0 == "," }).count >= 3))) { break }
                    authors.append(t)
                }
                if let first = authors.first, authors.count >= 2 || first.contains("@") ||
                    first.contains(#/^\p{Lu}\S*\s+\p{Lu}/#) || first.contains(#/^\p{Han}{2,4}$/#) {
                    inserts[end, default: []].append(Paragraph(original: authors.joined(separator: "\n").replacing(#/\s+,/#, with: ","), role: .author))
                    consumed.formUnion(end..<(end+authors.count))
                }
            }
        }

        var output = [Paragraph]()
        var run = [Line]()
        let citation = #/^(?:\d{1,3}\.\s|\[\d{1,3}\](?:\s|$))/#
        let hasHeading = lines.contains { $0.text.contains(referenceHeading) }
        // The bibliography heading can be the last line of the preceding page.
        var references = previous?.role == .reference || previous?.original.contains(referenceHeading) == true || (!hasHeading &&
            lines.first?.text.contains(citation) == true && lines.filter { $0.text.contains(citation) && $0.text.contains(",") }.count >= 4)
        let numbered = lines.contains { $0.text.contains(citation) }
        func footnote(_ line: Line) -> Bool {
            line.box.midY < bounds.minY + 0.22 * bounds.height && line.text.contains(#/^\^\{\d{1,2}\}\s*\p{L}/#)
        }
        func flush() {
            guard !run.isEmpty else { return }
            if footnote(run[0]) {
                var text = ""
                for line in run { PDFText.joinLine(line.text, to: &text, compounds: compounds) }
                output.append(Paragraph(original: text, role: .body))
            } else if references {
                // A hanging reference can be emitted in multiple horizontal strips.
                if flow.gutter == nil {
                    run.sort { a, b in
                        let ay = Int(a.box.midY.rounded()), by = Int(b.box.midY.rounded())
                        return ay == by ? a.box.minX < b.box.minX : ay > by
                    }
                }
                var text = ""
                for line in run { PDFText.joinLine(line.text, to: &text, compounds: compounds) }
                if let end = text.range(of: ": ")?.lowerBound {
                    text = text[..<end].replacing(#/,(?=\p{Lu})/#, with: ", ") + String(text[end...])
                }
                output.append(Paragraph(original: text, role: .reference))
            } else {
                var parts = [Paragraph]()
                let isCaption = role(run[0].text) == .caption
                for text in PDFText.paragraphs(run, compounds: compounds, caption: isCaption) {
                    let next = Paragraph(original: text, role: role(text))
                    if let last = parts.last, last.original.count > 20 || last.original.hasSuffix("-"),
                       let merged = joined(last, next, compounds: compounds, sameRun: true) {
                        parts[parts.count-1] = merged
                    } else {
                        parts.append(next)
                    }
                }
                output += parts
            }
            run.removeAll(keepingCapacity: true)
        }
        for i in lines.indices {
            if let incoming = inserts[i] { flush(); output += incoming }
            if consumed.contains(i) { continue }
            let line = lines[i]
            var kind = role(line.text)
            if line.text.hasSuffix("."), line.text.contains(#/^\d{1,2}(?:\.\d+)+ [A-Z]/#),
               i + 1 < lines.count, line.box.height > 1.05 * lines[i+1].box.height {
                kind = role(String(line.text.dropLast()))
            }
            if references, kind == .caption || (kind == .heading && !line.text.contains(citation) && !line.text.contains(referenceHeading)),
               !line.text.contains(#/^[A-Z]\.\s+\p{Lu}[^,]*(?:,| [A-Z]\.)/#) {
                flush()
                references = false
            }
            if references && !line.text.contains(referenceHeading) {
                let atMargin = abs(line.box.minX - flow.startX(line)) < line.box.height * 0.42
                if line.text.contains(citation) || (!numbered && atMargin) { flush() }
                run.append(line)
                continue
            }
            if kind == .heading || kind == .subheading {
                flush()
                output.append(Paragraph(original: line.text, role: kind))
                if line.text.contains(referenceHeading) { references = true }
                continue
            }
            if run.last?.text.last == ".", line.text.contains(#/^[A-Z][A-Za-z/-]{1,24}: [A-Z]/#) { flush() }
            if footnote(line) || kind == .caption || line.text.contains(#/(?i)^(?:(?:abstract|keywords)\b|[•–]\s+|[♦■⋆◆▪]|\d+\.\s+[a-z])/#) { flush() }
            if let start = run.first, let last = run.last {
                let dy = last.box.midY - line.box.midY
                let h = max(last.box.height, line.box.height)
                if role(start.text) == .caption || footnote(start) {
                    // Do not let caption grouping consume the paragraphs below the figure.
                    if dy > 1.63 * h || dy < -0.45 * h { flush() }
                } else if !start.text.contains(#/(?i)^abstract/#), dy > 4,
                          analysis.startsParagraph(at: line.box), last.text.last.map({ ".!?。".contains($0) }) == true {
                    flush()
                }
            }
            if let last = run.last, abs(line.box.midY-last.box.midY) < min(line.box.height,last.box.height)*0.42,
                line.box.minX - last.box.maxX < 17, line.box.minX > last.box.minX - 4 {
                let separator = line.text.hasPrefix("_{") || line.text.hasPrefix("^{") ? "" : " "
                run[run.count-1] = Line(text: last.text + separator + line.text, box: line.box.union(last.box))
            } else { run.append(line) }
        }
        flush()
        // PDF content streams can emit the cells at the very end of a page.
        // Place each identified table immediately after its own caption.
        for i in output.indices where output[i].role == .caption && output[i].original.contains(#/(?i)^(?:table|表)/#) {
            // For bottom captions, keep the caption with the original grid.
            // The selectable rows are supplementary and can span several screens.
            if i > 0, output[i-1].role == .tableRow,
               let table = output[..<i].lastIndex(where: { $0.role != .tableRow }),
               output[table].role == .table,
               table == 0 || output[table-1].role != .caption || !output[table-1].original.contains(#/(?i)^(?:table|表)/#) {
                let caption = output.remove(at: i)
                output.insert(caption, at: table + 1)
                continue
            }
            if let j = output[(i+1)...].firstIndex(where: { $0.role == .table || $0.role == .caption }),
               output[j].role == .table, j > i+1 {
                let end = output[(j+1)...].firstIndex(where: { $0.role != .tableRow }) ?? output.endIndex
                let group = output[j..<end]
                output.removeSubrange(j..<end)
                output.insert(contentsOf: group, at: i+1)
            }
        }
        return output
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

/// Vision supplies block boundaries, while the PDF text layer supplies the actual glyphs.
struct PageAnalysis {
    static let fusedWords = #/[A-Za-z]{19,}|[a-zA-Z]{6,}\[[0-9]+|[a-z]{5,}[A-Z][a-z]+\d/#
    var spacing = [String]()

    func restoreSpacing(_ line: String) -> String {
        let compact = line.replacing(" ", with: "")
        if let repaired = spacing.first(where: { $0.replacing(" ", with: "") == compact }) { return repaired }
        // Vision may disagree on just a bracket, ligature or line break. Only use
        // word boundaries where the entire sequence of letters matches the PDF.
        let ocr = spacing.joined(separator: " ")
        let letters = ocr.replacing(" ", with: "")
        let restored = line.replacing(#/[A-Za-z][A-Za-z0-9]{8,}/#) { match in
            let word = String(match.output)
            guard let r = letters.range(of: word) else { return word }
            let start = letters.distance(from: letters.startIndex, to: r.lowerBound)
            var n = 0, result = ""
            for c in ocr {
                if n >= start && (!result.isEmpty || c != " ") { result.append(c) }
                if c != " " { n += 1 }
                if n == start + word.count { break }
            }
            return result
        }
        return restored.replacing(#/\p{L}(?=\[\d)/#) { String($0.output) + " " }
            .replacing(#/\b(and|or|the)(?=[A-Z][A-Z])/#) { String($0.1) + " " }
            .replacing(#/,(?=[A-Za-z])/#, with: ", ")
            .replacing(#/\.(?=[A-Z][a-z]{2})/#, with: ". ")
    }
    var text = [PDFText.Line]()
    var paragraphs = [CGRect]()
    var tables = [CGRect]()
    var textRows = [CGRect: [Paragraph]]()
    var panels = [CGRect]()
    var raster: CGContext?
    var bounds: CGRect = .zero

    static func read(_ page: PDFPage, lines: [PDFText.Line], first: Bool, compounds: Set<String> = []) async -> PageAnalysis {
        let b = page.bounds(for: .cropBox)
        let markers = lines.filter { Reflow.role($0.text) == .caption }
        let needsSpacing = lines.contains { $0.text.contains(fusedWords) }
        let needsStructure = first || lines.isEmpty || needsSpacing || markers.contains { $0.text.lowercased().hasPrefix("table") || $0.text.hasPrefix("表") }
        guard (needsStructure || !markers.isEmpty || lines.contains { $0.text.contains("√") }), page.rotation == 0 else { return PageAnalysis() }
        let scale = min(2, 1430 / max(b.width, b.height))
        guard let c = CGContext(data: nil, width: Int(b.width*scale), height: Int(b.height*scale), bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return PageAnalysis() }
        c.scaleBy(x: scale, y: scale)
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(origin: .zero, size: b.size))
        let artwork = PDFArtwork(page)
        artwork.draw(page, to: c)
        // A page-sized form is a document wrapper, not an illustration.
        let panels = artwork.panels.filter { $0.height < b.height * 0.9 && $0.height >= 20 && $0.width >= 50 }
        var result = PageAnalysis(panels: panels, raster: c, bounds: b)
        guard needsStructure, let image = c.makeImage() else { return result }
        if #available(macOS 26, *), let document = try? await RecognizeDocumentsRequest().perform(on: image).first?.document {
            func rect(_ region: NormalizedRegion) -> CGRect {
                region.boundingBox.toImageCoordinates(b.size).offsetBy(dx: b.minX, dy: b.minY)
            }
            result.tables = document.tables.map { rect($0.boundingRegion) }
            // Vision supplies cell boundaries. Use the PDF glyphs, including text
            // that PDFKit merged across adjacent cells on a shared baseline.
            for table in document.tables where table.columns.count >= 3 && table.rows.count >= 4 {
                let bounds = rect(table.boundingRegion)
                // The outermost baseline can sit just outside Vision's box.
                // Include exactly the PDF lines that the table crop consumes.
                let crop = bounds.insetBy(dx: -6, dy: -7)
                let cells = lines.filter { crop.contains($0.box.center) && Reflow.role($0.text) != .caption }
                let grouped = table.rows[0].contains { $0.columnRange.count > 1 }
                guard cells.filter({ $0.text.filter(\.isLetter).count >= 16 }).count >= table.rows.count,
                      table.rows.dropFirst(grouped ? 2 : 0).allSatisfy({ $0.count == table.columns.count }) else { continue }
                let bottom = cells.map(\.box.minY).min() ?? bounds.minY
                var rows = [Paragraph]()
                var header = Array(repeating: "", count: table.columns.count)
                for (i, row) in table.rows.enumerated() {
                    let fields = row.map { cell in
                        var box = rect(cell.content.boundingRegion).insetBy(dx: -3, dy: 0)
                        if i == table.rows.count - 1 {
                            box = box.union(CGRect(x: box.minX, y: bottom, width: box.width, height: 1))
                        }
                        let parts = page.selection(for: box)?.selectionsByLine().compactMap { $0.string.map(PDFText.normalize) } ?? []
                        return Reflow.cellText(parts, compounds: compounds)
                    }
                    // A two-tier header still describes one row of columns. Emit
                    // each group name once and retain the subcolumns in PDF order.
                    if grouped && i < 2 {
                        for (cell, text) in zip(row, fields) {
                            let column = cell.columnRange.lowerBound
                            if !header[column].isEmpty { header[column] += " / " }
                            header[column] += text
                        }
                        if i == 0 { continue }
                    }
                    let values = grouped && i == 1 ? header : fields
                    rows.append(Paragraph(original: values.joined(separator: " — "), role: .tableRow))
                }
                // Reject a grid if a merged/split cell skipped or duplicated PDF text.
                let digitsAndLetters = { (s: String) in s.filter { $0.isLetter || $0.isNumber }.sorted() }
                if digitsAndLetters(rows.map(\.original).joined()) == digitsAndLetters(cells.map(\.text).joined()) {
                    result.textRows[bounds] = rows
                }
            }
            for p in document.paragraphs {
                let r = rect(p.boundingRegion)
                result.paragraphs.append(r)
                if lines.isEmpty {
                    result.text.append(.init(text: p.transcript.oneLine, box: r))
                } else if needsSpacing {
                    // Borrow only spaces from Vision when every PDF character agrees.
                    for line in p.lines {
                        let text = PDFText.normalize(line.transcript)
                        result.spacing.append(text)
                    }
                }
            }
        }
        return result
    }

    // PDF text contains √ but the horizontal bar is drawn separately.
    // Only add parentheses when a printed bar covers a compound expression.
    func restoreRadicals(in blocks: inout [Paragraph], page: PDFPage) {
        guard let raster, let pixels = raster.data?.assumingMemoryBound(to: UInt8.self),
              let raw = page.string as NSString? else { return }
        let scale = raster.ctm.a
        for match in (raw as String).matches(of: #/√/#) {
            let index = NSRange(match.range, in: raw as String).location
            func glyph(_ i: Int) -> CGRect? {
                page.selection(for: NSRange(location: i, length: 1))?.bounds(for: page)
            }
            guard let root = glyph(index) else { continue }
            let start = Int((root.maxX - bounds.minX) * scale) + 1
            let top = max(0, Int((bounds.maxY - root.maxY) * scale))
            let bottom = min(raster.height, Int((bounds.maxY - root.midY) * scale))
            guard start > 0, start < raster.width, top < bottom else { continue }
            var end = start
            for y in top..<bottom {
                let row = pixels + y * raster.bytesPerRow
                var x = start
                while x < raster.width, row[x] < 220 { x += 1 }
                end = max(end, x)
            }
            let right = bounds.minX + CGFloat(end) / scale
            guard right - root.maxX > root.width else { continue }
            var term = ""
            for i in index+1..<raw.length {
                let char = raw.substring(with: NSRange(location: i, length: 1))
                if char.trimmed.isEmpty { continue }
                guard let box = glyph(i), box.midX < right, box.midX >= root.midX,
                      abs(box.midY-root.midY) < root.height * 0.65 else { break }
                term += char
            }
            guard term.contains(#/[+−×÷-]/#), !term.hasPrefix("(") else { continue }
            // Match across PDF runs, retaining the reflowed sub/superscripts.
            for i in blocks.indices where blocks[i].original.contains("√") {
                let source = blocks[i].original
                var found = false
                for start in source.indices where source[start] == "√" {
                    let first = source.index(after: start)
                    var last = first, token = ""
                    while last < source.endIndex && token.count < term.count {
                        let ch = source[last]
                        if !ch.isWhitespace && !"{}_^".contains(ch) { token.append(ch) }
                        last = source.index(after: last)
                    }
                    guard token == term else { continue }
                    while last < source.endIndex && source[last] == "}" { last = source.index(after: last) }
                    blocks[i].original.replaceSubrange(first..<last, with: "(" + source[first..<last].replacing(" ", with: "") + ")")
                    found = true
                    break
                }
                if found { break }
            }
        }
    }

    func startsLongParagraph(at line: CGRect) -> Bool {
        paragraphs.contains { $0.height > 2 * line.height && abs($0.maxY - line.maxY) < 5 }
    }

    func startsParagraph(at line: CGRect) -> Bool {
        paragraphs.contains { abs($0.maxY - line.maxY) < 5 && abs($0.minX - line.minX) < 12 }
    }

    // Scan only the band above the caption. Keep internal white space in multi-panel figures.
    func inkBounds(in region: CGRect, maxGap: CGFloat = 10) -> CGRect? {
        guard let image = raster, let pixels = image.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let sx = CGFloat(image.width) / bounds.width, sy = CGFloat(image.height) / bounds.height
        let r = region.intersection(bounds)
        guard !r.isNull else { return nil }
        let left = max(0, Int((r.minX-bounds.minX)*sx)), right = min(image.width, Int((r.maxX-bounds.minX)*sx))
        let top = max(0, Int((bounds.maxY-r.maxY)*sy)), bottom = min(image.height, Int((bounds.maxY-r.minY)*sy))
        var x0 = right, x1 = left, y0 = bottom, y1 = top
        for y in stride(from: bottom-1, through: top, by: -1) {
            let row = pixels + y * image.bytesPerRow
            var a = right, z = left
            for x in left..<right where row[x] < 240 { a = min(a,x); z = x }
            if z > a {
                if y1-y0 > Int(16*sy) && y0-y > Int(maxGap*sy) { break }
                x0 = min(x0,a); x1 = max(x1,z); y0 = y; y1 = max(y1,y)
            }
        }
        guard y1 > y0 else { return nil }
        return CGRect(x: bounds.minX + CGFloat(x0)/sx, y: bounds.maxY - CGFloat(y1+1)/sy,
                      width: CGFloat(x1-x0+1)/sx, height: CGFloat(y1-y0+1)/sy)
            .insetBy(dx: -1.5, dy: -1.5).intersection(r)
    }
}
