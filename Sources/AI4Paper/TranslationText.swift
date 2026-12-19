import Foundation

/// Leave the author list, venue and identifiers of a recognized reference on
/// the Mac. Only the title needs translating. Fall back to the whole entry
/// for unfamiliar citation styles.
struct TranslationText {
    let prefix: String
    let suffix: String
    let text: String
    let literals: [String]

    init(_ block: Paragraph) {
        var body = block.original
        var before = "", after = ""
        if block.role == .reference {
            let start = body.firstMatch(of: #/^(?:[0-9]+\. .+?:\s+|\[[0-9]+\] .+?\p{L}{2}\.\s+|.+?\.\s+(?:19|20)[0-9][0-9][a-z]?\.\s+)/#)
            if let start {
                let rest = body[start.range.upperBound...]
                let end = rest.firstMatch(of: #/[.?!]\s+(?=(?:[A-Z]|preprint|arXiv|https?:))|,\s+(?=(?:[A-Z][a-z]+ )?(?:19|20)[0-9]{2}\.)/#)?.range.lowerBound ?? rest.endIndex
                let title = String(rest[..<end])
                if title.count > 6 {
                    before = String(body[..<start.range.upperBound])
                    after = String(rest[end...])
                    body = title
                }
            }
        }
        prefix = before
        suffix = after
        // Keep citations, variables and template identifiers attached to
        // their sentence. The model can reorder whole markers for Chinese.
        var parts = [String]()
        text = body.replacing(#/\[[0-9]+(?:[\s,–-]+[0-9]+)*\]|\([\p{L}.'’ -]{2,64}, (?:19|20)[0-9][0-9][a-z]?(?:;\s*[\p{L}.'’ -]+, (?:19|20)[0-9][0-9][a-z]?)*\)|(?:[A-Za-zΑ-ω]\p{M}*)?(?:[_^]\{(?:[^{}]|\{[^{}]*\})+\}){1,2}|\{[A-Z0-9_\/]+\}|[a-z]{1,8}_[0-9]{2,}|https?:\/\/[^\s]*[^\s.,;:)]/#) { m in
            parts.append(String(m.output))
            return "⟦\(parts.count)⟧"
        }
        literals = parts
    }

    // A model name can legitimately stay in Latin script. English prose
    // copied unchanged into the Chinese field still needs translation.
    static func needsChinese(_ source: String, _ value: String) -> Bool {
        !value.contains(#/\p{Han}/#) && source.contains(#/\b[A-Za-z][a-z]{2,}(?: [a-z]{1,3})? [a-z]{3,}\b/#)
    }

    func restore(_ translated: String) -> String? {
        guard !Self.needsChinese(text, translated) else { return nil }
        var used = Set<Int>()
        let value = translated.replacing(#/⟦\s*([0-9]+)\s*⟧/#) { m in
            guard let i = Int(m.1), i > 0, i <= literals.count,
                  used.insert(i).inserted else { return String(m.output.0) }
            return literals[i-1]
        }
        guard used.count == literals.count, !value.contains("⟦") else { return nil }
        func numbers(_ content: String) -> [String] {
            // Swift's Unicode digit class also matches Chinese words like “一” and “什”.
            let normalized = content.replacing(#/([0-9]),(?=[0-9]{3}(?![0-9]))/#) { String($0.1) }
            return normalized.matches(of: #/[0-9]+(?:\.[0-9]+)*/#).map { String($0.output) }.sorted()
        }
        guard numbers(text) == numbers(translated) else { return nil }
        return prefix + value + suffix
    }
}
