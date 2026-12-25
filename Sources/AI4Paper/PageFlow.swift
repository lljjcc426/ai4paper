import Foundation

/// Infer columns from prose, not from the positions of chart labels or table cells.
struct PageFlow {
    typealias Line = PDFText.Line
    let lines: [Line]
    let column: CGFloat
    let gutter: CGFloat?
    let left: CGFloat
    let right: CGFloat

    init(_ input: [Line], bounds: CGRect) {
        let mid = bounds.midX
        let prose = input.filter {
            $0.box.width > bounds.width * 0.23 && $0.box.height >= 7 &&
                (($0.text.count >= 30 && $0.text.filter(\.isLetter).count > 20) ||
                 ($0.text.count >= 12 && $0.text.contains(#/\p{Han}{6}/#)))
        }
        let l = prose.filter { $0.box.maxX < mid - 1 }
        let r = prose.filter { $0.box.minX > mid + 1 }
        let split = l.count >= 4 && r.count >= 4
        gutter = split ? mid : nil
        left = (split ? l : prose).map(\.box.minX).min() ?? input.map(\.box.minX).min() ?? 0
        right = r.map(\.box.minX).min() ?? mid
        let widths = (split ? l + r : prose).map(\.box.width).sorted()
        column = widths.isEmpty ? bounds.width * 0.7 : widths[widths.count * 3 / 4]

        guard split else { lines = input; return }
        // A full-width title or figure divides the page into reading bands.
        // Preserve the PDF's inline order, including superscripts on either side.
        let spans = input.filter { $0.box.minX < mid - 14 && $0.box.maxX > mid + 14 }
        let bands = spans.map(\.box.midY).sorted(by: >)
        func order(_ box: CGRect) -> Int {
            let band = bands.prefix(while: { $0 > box.midY }).count
            if box.minX < mid - 14 && box.maxX > mid + 14 { return band * 3 + 2 }
            return band * 3 + (box.midX < mid ? 0 : 1)
        }
        let front = input.firstIndex { $0.text.contains(#/(?i)^(abstract|摘要)\b/#) } ?? 0
        lines = input.prefix(front) + input.dropFirst(front).sorted { order($0.box) < order($1.box) }
    }

    func startX(_ line: Line) -> CGFloat {
        if let gutter, line.box.midX > gutter { return right }
        return left
    }

    // Some typesetters emit the entire column of reference numbers first.
    // Attach a detached label only to the text directly beside it.
    static func alignLabels(_ lines: [Line]) -> [Line] {
        var output = lines
        var labels = Set<Int>()
        for i in lines.indices where lines[i].text.contains(#/^\[\d{1,3}\]$/#) {
            let label = lines[i].box
            if let j = lines.firstIndex(where: {
                abs($0.box.midY - label.midY) < 2 && (0...14).contains($0.box.minX - label.maxX)
            }) {
                output[j].text = lines[i].text + " " + lines[j].text
                output[j].box = label.union(lines[j].box)
                labels.insert(i)
            }
        }
        return lines.indices.compactMap { labels.contains($0) ? nil : output[$0] }
    }

    /// Use physical rows for displayed math. A PDF can put the equation number
    /// after the next paragraph, or draw a matrix one column at a time.
    func displays(_ lines: [Line], excluding used: Set<Int>, bounds: CGRect) -> [([Int], Paragraph)] {
        var result = [([Int], Paragraph)]()
        for side in (gutter == nil ? [false] : [false, true]) {
            let indices = lines.indices.filter { i in
                !used.contains(i) && (gutter == nil || (lines[i].box.midX > bounds.midX) == side)
            }.sorted { lines[$0].box.midY > lines[$1].box.midY }
            var group = [Int]()
            var top = bounds.maxY
            func close(at bottom: CGFloat) {
                defer { group.removeAll(keepingCapacity: true) }
                guard !group.isEmpty else { return }
                let text = group.map { lines[$0].text }.joined(separator: " ")
                let labels = text.matches(of: #/\((\d+[a-z]?)\)(?=\s|$)/#)
                let rect = group.reduce(CGRect.null) { $0.union(lines[$1].box) }
                let x = side ? right : left
                guard labels.count <= 1, text.contains(#/[=≥≤∑∈∥∇∝∼∫]/#) else { return }
                if labels.isEmpty {
                    guard group.count >= 4, rect.height > 23, text.contains(#/[_^]\{|[∑∫]/#) else { return }
                } else if rect.maxX < x + column * 0.79 { return }
                let y = max(bottom + 1, rect.minY - 3)
                let minX = labels.isEmpty ? rect.minX : min(x, rect.minX)
                let maxX = labels.isEmpty ? rect.maxX : max(x + column, rect.maxX)
                let box = CGRect(x: minX - 3, y: y, width: maxX - minX + 6,
                                 height: min(top - 1, rect.maxY + 3) - y).intersection(bounds)
                result.append((group, Paragraph(original: "公式", role: .formula, box: box,
                                                equationNumber: labels.first.map { String($0.1) })))
            }
            var start = 0
            while start < indices.count {
                let y = lines[indices[start]].box.midY
                var end = start + 1
                while end < indices.count && y - lines[indices[end]].box.midY < 4 { end += 1 }
                let row = indices[start..<end]
                let prose = row.contains { i in
                    let t = lines[i].text
                    // A left-aligned type annotation can finish the preceding sentence.
                    if row.count == 1 && abs(lines[i].box.minX - startX(lines[i])) < 3 &&
                        t.contains("∈") && !t.contains("=") && lines[i].box.width < column * 0.5 { return true }
                    if t.contains(#/^(?:as|where|and|or|with|for|is|to)$|[\u{4E00}-\u{9FFF}]/#) { return true }
                    if t.contains("=") && lines[i].box.width < column * 0.8 &&
                        (t.contains(", where ") || lines[i].box.height > 25) { return false }
                    return t.contains(#/[A-Za-z][a-z]{3,}\b(?!\()|\b[a-z]{2,}\s+[a-z]{2,}\b|^[A-Z] [A-Z]{3,}/#)
                }
                if prose {
                    close(at: row.map { lines[$0].box.maxY }.max()!)
                    top = row.map { lines[$0].box.minY }.min()!
                } else {
                    if let last = group.last, lines[last].box.minY - y > 48 { close(at: y + 6) }
                    group += row
                }
                start = end
            }
            close(at: bounds.minY)
        }
        return result
    }

    /// A wrapped heading usually has the same type size on both lines and a
    /// wider gap before the following paragraph. A numbered list can also wrap.
    static func unrollHeadings(_ lines: [Line]) -> [Line] {
        var result = [Line]()
        for i in lines.indices {
            let next = lines[i]
            // A typesetter can place the section number and title in separate runs.
            // Join them before classifying the heading or its wrapped second line.
            if let label = result.last, label.text.contains(#/^\d{1,2}(?:\.\d+)+$/#),
               abs(label.box.midY - next.box.midY) < 2,
               (0...1.5 * label.box.height).contains(next.box.minX - label.box.maxX),
               abs(label.box.height - next.box.height) < label.box.height * 0.1,
               next.text.first?.isUppercase == true {
                result[result.count-1] = Line(text: label.text + " " + next.text, box: label.box.union(next.box))
                continue
            }
            if let last = result.last, i+1 < lines.count,
               last.text.contains(#/^(?:[A-Z]|\d{1,2})(?:\.\d+)*\.? [A-Z]/#),
               last.text.count < 110, !last.text.contains(#/[.!?:;]$/#),
               !next.text.contains(#/^(?:[A-Z]|\d+)(?:\.\d+)*\.? [A-Z]/#),
               abs(last.box.height-next.box.height) < last.box.height * 0.1,
               (0.6...1.5).contains((last.box.midY-next.box.midY)/last.box.height),
               next.box.minX > last.box.minX + last.box.height * 0.5,
               next.box.width < last.box.width * 0.84,
               (next.box.midY - lines[i+1].box.midY > 1.27 * next.box.height ||
                (next.box.height > lines[i+1].box.height * 1.06 && next.box.minX > last.box.minX + next.box.height &&
                 next.box.midY - lines[i+1].box.midY > 1.1 * next.box.height)) {
                result[result.count-1].text += " " + next.text
            } else { result.append(next) }
        }
        return result
    }
}

extension Reflow {
    static func cellText(_ parts: [String], compounds: Set<String> = []) -> String {
        // Two stacked names can share a PDF baseline. A trailing comma on
        // the last name marks a reversed pair in the content stream.
        if parts.count == 2, parts[1].hasSuffix(","), parts[0].last?.isLetter == true || parts[0].last?.isNumber == true,
           parts.allSatisfy({ !$0.contains(" ") }) { return parts[1] + " " + parts[0] }
        var value = ""
        for part in parts {
            if value.hasSuffix("-"), part.first?.isNumber == true || value.contains(#/[A-Za-z]+-[A-Za-z]+-$/#) {
                value += part
            } else {
                PDFText.joinLine(part, to: &value, compounds: compounds)
            }
        }
        return value
    }

    /// When a page contains a text table, Vision may return two
    /// independent text columns. Recover its rows from aligned starts instead.
    static func textTable(_ cells: [Line], bounds: CGRect) -> (CGRect, [Paragraph])? {
        guard cells.count >= 10 else { return nil }
        let columns = Dictionary(grouping: cells, by: { Int(($0.box.minX / 4).rounded()) })
        // Choose two distinct columns. Indented lists inside the answer
        // column can otherwise have more repeated starts than the row IDs.
        let starts = columns.values.filter { $0.count >= 4 }.sorted { $0.count > $1.count }.map { $0[0].box.minX }
        guard let main = starts.first, let other = starts.first(where: { abs($0-main) > bounds.width * 0.07 }) else { return nil }
        let left = min(main, other)
        let right = starts.filter { abs($0 - max(main, other)) < bounds.width * 0.04 }.min() ?? max(main, other)
        let ordered = cells.sorted { $0.box.midY > $1.box.midY }
        let lhs = ordered.filter { $0.box.minX >= left-4 && $0.box.minX < right-4 }
        let rhs = ordered.filter { $0.box.minX >= right-4 }
        guard rhs.filter({ $0.text.count > 30 }).count >= 4,
              lhs.filter({ $0.box.maxX > right+4 }).count <= lhs.count / 2 else { return nil }
        let anchors = lhs.filter { l in
            guard let i = rhs.firstIndex(where: { abs($0.box.midY - l.box.midY) < 3 }) else { return false }
            // Two wrapped cells on the same baseline need not start a new row.
            if i > 0, rhs[i-1].box.midY - rhs[i].box.midY < l.box.height * 1.18,
               !rhs[i-1].text.contains(#/[.?!。]$/#), !rhs[i].text.contains(#/^[A-Z"“]/#) { return false }
            return true
        }
        guard anchors.count >= 4 else { return nil }
        func join(_ parts: [Line]) -> String { cellText(parts.map(\.text)) }
        // A sparse, merged first column labels groups of subsequent rows.
        let firstBaseline = anchors[0].box.midY + 3
        let labels = ordered.filter { $0.box.maxX < left-4 && $0.box.midY <= firstBaseline }
        var groupStarts = [Int: [Line]]()
        if !labels.isEmpty {
            var starts = [0]
            for i in anchors.indices.dropFirst() {
                let y = anchors[i].box.midY
                if let above = rhs.last(where: { $0.box.midY > y + 3 }), above.box.midY - y > 1.28 * above.box.height {
                    starts.append(i)
                }
            }
            for label in labels {
                let first = starts.last(where: { anchors[$0].box.midY >= label.box.midY - 3 }) ?? 0
                groupStarts[first, default: []].append(label)
            }
        }
        var rows = [Paragraph]()
        // Some PDF generators write the entire header as one text run.
        let header = ordered.prefix { $0.box.midY > firstBaseline }
        if !header.isEmpty {
            rows.append(Paragraph(original: join(Array(header)), role: .tableRow))
        }
        for i in anchors.indices {
            if let group = groupStarts[i] { rows.append(Paragraph(original: join(group), role: .tableRow)) }
            let top = anchors[i].box.midY + 3
            let end = i+1 == anchors.count ? -CGFloat.infinity : anchors[i+1].box.midY + 3
            let inRow: (Line) -> Bool = { $0.box.midY <= top && $0.box.midY > end }
            let label = lhs.filter(inRow)
            let detail = rhs.filter(inRow)
            let nextGroup = label.dropFirst().first { $0.box.midY < (detail.last?.box.midY ?? 0) - 5 && top - $0.box.midY > $0.box.height * 1.45 }
            let key = join(label.filter { $0.box.midY != nextGroup?.box.midY })
            if !key.isEmpty || !detail.isEmpty {
                rows.append(Paragraph(original: key + " — " + join(detail), role: .tableRow))
            }
            if let nextGroup { rows.append(Paragraph(original: nextGroup.text, role: .tableRow)) }
        }
        let box = cells.reduce(CGRect.null) { $0.union($1.box) }.insetBy(dx: -6, dy: -7).intersection(bounds)
        return (box, rows)
    }
}
