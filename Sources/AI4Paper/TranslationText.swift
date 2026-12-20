import Foundation
import RegexBuilder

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
        if block.role == .reference, let title = body.firstMatch(of: #/^\[\d+\] .+?[, ]+[“"](.+?)(?=[,.]?[”"])/#) {
            before = String(body[..<title.1.startIndex])
            after = String(body[title.1.endIndex...])
            body = String(title.1)
        } else if block.role == .reference {
            let start = body.firstMatch(of: #/^(?:[0-9]+\. .+?:\s+|.+?\p{L}{2}\.\s+(?:(?:19|20)\d\d[a-z]?\.\s+)?|.+?\.\s+(?:19|20)\d\d[a-z]?\.\s+)/#)
            if let start {
                let rest = body[start.range.upperBound...]
                let end = rest.firstMatch(of: #/[.?!]\s+(?=(?:[A-Z]|preprint|arXiv|https?:|(?:19|20)\d\d))|,\s+(?=(?:[A-Z][a-z]+ )?(?:19|20)[0-9]{2}\.)/#)?.range.lowerBound ?? rest.endIndex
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
        text = body.replacing(Self.literal) { m in
            parts.append(String(m.output))
            return "⟦\(parts.count)⟧"
        }
        literals = parts
    }

    private static let literal: Regex<Substring> = {
        // Protect the complete mathematical unit. Tokenizing each index on its
        // own leaves the model free to drop brackets, minus signs and tuple order.
        let scripts = #/(?:[_^]\{(?:[^{}]|\{[^{}]*\})+\}){1,2}/#
        // A footnote on a word must not copy the word's final letter into Chinese.
        let indexed = Regex { #/(?:\b[A-Za-zΑ-ω]\p{M}*|[0-9]+)?/#; scripts }
        let tuple = Regex {
            "("
            indexed
            OneOrMore { #/,\s*/#; indexed }
            ")"
        }
        let assignment = Regex {
            #/\b[A-Za-zΑ-ω]\p{M}*/#
            Optionally { scripts }
            #/\s*=\s*/#
            ChoiceOf {
                #/\[[A-Za-z0-9]+(?:,\s*[A-Za-z0-9]+)+\]/#
                #/√[A-Za-zΑ-ωϵ\p{M}0-9_{}^+−×()√-]+(?:\s*[+−×-]\s*[A-Za-zΑ-ωϵ\p{M}0-9_{}^+−×()√-]+)*(?=[,;.])/#
                #/[−+-]?(?:\d+(?:\.\d+)?|[A-Za-z])(?:\^\{[0-9]+\})?(?!\w)/#
            }
        }
        return ChoiceOf<Substring> {
            #/\[[0-9]+(?:[\s,–-]+[0-9]+)*\]|\([\p{L}.'’ -]{2,64}, (?:19|20)[0-9][0-9][a-z]?(?:;\s*[\p{L}.'’ -]+, (?:19|20)[0-9][0-9][a-z]?)*\)/#
            #/\{[A-Z0-9_\/]+\}|[a-z]{1,8}_[0-9]{2,}|https?:\/\/[^\s]*[^\s.,;:)]/#
            #/\b[A-Za-z]+(?:_[A-Za-z]+)*\(·\)|[Α-ωϵ]\s*∼\s*[A-Z]\([0-9A-Za-z, ]+\)/#
            #/\b[0-9]+\s*×\s*[0-9]+\b/#
            assignment
            tuple
            Regex { #/\b[A-Za-z](?:,\s*[A-Za-z])*\s*∈\s*(?:[A-Z]|\{[0-9, ]+\})/#; scripts }
            indexed
        }.regex.matchingSemantics(.unicodeScalar)
    }()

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
            // Compare quantities by value so a natural conversion to 万 or 亿
            // is accepted without allowing dropped digits or a changed unit.
            let scales: [String: Decimal] = ["thousand": 1000, "million": 1_000_000, "billion": 1_000_000_000,
                "千": 1000, "万": 10_000, "百万": 1_000_000, "千万": 10_000_000, "亿": 100_000_000, "十亿": 1_000_000_000]
            return normalized.matches(of: #/([0-9]+(?:\.[0-9]+)*)(?:\s*(thousand\b|million\b|billion\b|百万|千万|十亿|千(?!米|克|瓦)|万|亿))?/#).map { match in
                let number = String(match.1)
                guard let unit = match.2, let scale = scales[String(unit)], let value = Decimal(string: number) else { return number }
                return String(describing: value * scale)
            }.sorted()
        }
        let required = numbers(text)
        var actual = numbers(translated)
        // "1 denotes a channel filled with ones" has two numeric values in
        // Chinese. Each spelled-out tensor constant permits one extra digit.
        if actual != required {
            for match in text.matches(of: #/(?i)\b(?:all[ -]|of |with |to )(ones|zeroes|zeros)\b/#) {
                let digit = match.1.lowercased() == "ones" ? "1" : "0"
                if actual.count(where: { $0 == digit }) > required.count(where: { $0 == digit }),
                   let i = actual.firstIndex(of: digit) { actual.remove(at: i) }
            }
            guard actual == required else { return nil }
        }
        return prefix + value + suffix
    }
}
