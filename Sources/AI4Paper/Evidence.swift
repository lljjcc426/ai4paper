import Foundation

/// Local evidence retrieval. Text stays in its original form, including formulas.
/// Only the matching keys are normalized. Frequency is measured within this turn's scope.
enum Evidence {
    static func normalize(_ text: String) -> String {
        text.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static let greek = Dictionary(uniqueKeysWithValues: zip(
        "αβγδεζηθικλμνξοπρστυφχψω",
        "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma tau upsilon phi chi psi omega"
            .split(separator: " ").map(String.init)
    ))

    static func terms(_ text: String) -> Set<String> {
        var terms = Set<String>()
        let stop: Set<String> = ["the","by","of","and","for","in","on","to","at","from","with","is","are","what","how","this","that"]
        for item in normalize(text).matches(of: #/[a-z]+[0-9]*|[0-9]+(?:\.[0-9]+)?|[\p{Han}]+|[\u{0370}-\u{03ff}]/#) {
            var word = String(item.0)
            if word.contains(#/\p{Han}/#) {
                for i in word.indices.dropLast() { terms.insert(String(word[i...].prefix(2))) }
            } else if word.count == 1, let c = word.first, let name = greek[c] {
                terms.insert(name)
            } else if !stop.contains(word) {
                if word.count > 4 && word.hasSuffix("s") && !word.hasSuffix("ss") { word.removeLast() }
                if word.count > 1 || word.first?.isASCII == false || word.first?.isNumber == true { terms.insert(word) }
            }
        }
        return terms
    }

    struct Passage {
        let text: String
        var keywords = ""
        var title = ""
    }

    struct Hit {
        let index: Int
        let score: Double
        let excerpt: String
    }

    // Group short lines (including section headers) with the adjacent evidence.
    static func passages(_ text: String, limit: Int = 620) -> [String] {
        var chunks = [String]()
        for line in text.split(separator: "\n") {
            if let last = chunks.last, last.count < 85, line.count < limit {
                chunks[chunks.count - 1] += "\n" + line
                continue
            }
            var rest = line
            while rest.count > limit {
                let slice = rest.prefix(limit)
                let cut = slice.suffix(limit / 3).lastIndex(where: { " 。.，,；".contains($0) })
                    .map { rest.index(after: $0) } ?? slice.endIndex
                chunks.append(String(rest[..<cut]))
                rest = rest[cut...]
            }
            if !rest.isEmpty { chunks.append(String(rest)) }
        }
        return chunks
    }

    static func rank(_ passages: [Passage], query: String, width: Int) -> [Hit] {
        let phrase = normalize(query.trimmed)
        guard !phrase.isEmpty else { return [] }
        let words = terms(phrase)
        var frequencies = [String: Int]()
        var matches = [(index: Int, shared: Set<String>, title: Int, exact: Bool)]()
        for (i, p) in passages.enumerated() {
            let body = normalize(p.text)
            let title = normalize(p.title)
            let exact = body.contains(phrase) || title.contains(phrase)
            let search = body + " " + normalize(p.keywords) + " " + title
            let candidates = words.filter { search.contains($0) || (greek.values.contains($0) && search.contains(#/[\u{0370}-\u{03ff}]/#)) }
            if !exact && candidates.isEmpty { continue }
            let shared = candidates.contains(where: { $0.first?.isASCII == true })
                ? terms(search).intersection(candidates) : candidates
            if !exact && shared.isEmpty { continue }
            for key in shared { frequencies[key, default: 0] += 1 }
            matches.append((i, shared, terms(title).intersection(words).count, exact))
        }
        let weights = frequencies.mapValues { 1 + log((Double(passages.count) + 1) / (Double($0) + 1)) }
        return matches.map { hit in
            let p = passages[hit.index]
            let focus = hit.shared.sorted { weights[$0] == weights[$1] ? $0 < $1 : weights[$0]! > weights[$1]! }
            let score = focus.reduce(0.0) { $0 + weights[$1]! } + Double(hit.title * 3) + (hit.exact ? 12 : 0)
            let quote = window(p.text, terms: [phrase] + focus, width: width)
            return Hit(index: hit.index, score: score, excerpt: quote)
        }.sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
    }

    static func window(_ text: String, terms: [String], width: Int) -> String {
        guard text.count > width else { return text }
        let match = terms.lazy.compactMap { text.range(of: $0, options: [.caseInsensitive, .widthInsensitive]) }.first
        let start = match.flatMap { text.index($0.lowerBound, offsetBy: -width / 3, limitedBy: text.startIndex) } ?? text.startIndex
        let piece = text[start...].prefix(width)
        return (start == text.startIndex ? "" : "…") + piece + (piece.endIndex == text.endIndex ? "" : "…")
    }
}

extension Library {
    // Resolve permissions using the user's current question and titles only. Never
    // look through message bodies, previous grants or a paper to infer permission.
    static func requestsRecall(_ query: String) -> Bool {
        query.contains(#/(?i)(归档|之前|上次|那次|那条|那场|那段|还记得|回顾|查找|找一下|翻一下|调出|读取|搜索|archived?|previous|look up)/#) &&
        query.contains(#/(?i)(对话|会话|聊天|聊过|讨论过|归档.{0,25}那次|归档的那|conversation|chat|thread)/#)
    }

    func references(to query: String, excluding id: UUID) -> [UUID] {
        let text = Evidence.normalize(query)
        if text.contains(#/(不要|不用|禁止|无需|不允许|不必|别|不准|不能|不想|不读取|不查|don't|do not).{0,15}(@|会话|对话|归档|聊天|chat|conversation|thread)/#) { return [] }
        if !text.contains("@"), text.contains(#/本(?:次|轮)?(?:会话|对话)|当前(?:的)?(?:会话|对话)|这(?:次|条|个)(?:会话|对话)|this (?:chat|conversation)/#) { return [] }
        let recall = Self.requestsRecall(text)
        guard recall || text.contains(#/@|会话|对话/#) else { return [] }
        let archive = !text.contains("@") && (text.contains("归档") || text.contains("archived"))
        let branch = !text.contains("@") && (text.contains("分叉") || text.contains("分支") || text.contains("fork"))
        let other = chats.filter { chat in
            chat.id != id && !chat.messages.isEmpty &&
            (!archive || chat.archived == true) && (!branch || chat.branchedFrom != nil)
        }
        let titles = Dictionary(grouping: other) { Evidence.normalize($0.title.trimmed) }
        var remaining = text
        var selected = [UUID]()
        var named = false
        for title in titles.keys.sorted(by: { $0.count > $1.count }) where !title.isEmpty {
            let quoted = ["「\(title)」", "《\(title)》", "“\(title)”", "\"\(title)\""]
            let names = ["@", "会话", "对话", "会话 ", "对话 "].flatMap { marker in
                (quoted + [title]).map { marker + $0 }
            }
            let mentions = names + (recall ? quoted : [])
            for mention in mentions {
                guard let found = remaining.range(of: mention) else { continue }
                // Avoid treating an email or the prefix of another name as a mention.
                let before = remaining[..<found.lowerBound].last
                if mention.hasPrefix("@"), let before, before.isASCII && (before.isLetter || before.isNumber) { continue }
                if mention.hasSuffix(title), let after = remaining[found.upperBound...].first,
                   (after.isLetter || after.isNumber) && !"中里说的和与提有".contains(after) { continue }
                if let items = titles[title], items.count == 1, !selected.contains(items[0].id) {
                    selected.append(items[0].id)
                }
                named = true
                remaining = remaining.replacingOccurrences(of: mention, with: "")
            }
        }
        guard !named, recall, !text.contains("@") else { return selected }
        let topics = Evidence.terms(text)
        let candidates = other.filter { chat in
            let title = Evidence.normalize(chat.title.trimmed)
            if title.count >= 4 && text.contains(title) { return true }
            let core = title
                .replacing(#/分叉|分支|探讨|关于|讨论|会话|对话|归档|之前|那次|聊天|的|分析|研究|问题|实验|细节/#, with: " ")
            let keys = Evidence.terms(core)
            let shared = keys.intersection(topics)
            // A missing paper name, acronym or number can change the target entirely.
            if keys.subtracting(shared).contains(where: { $0.first?.isASCII == true }) { return false }
            let distinctive = shared.count >= 2 || (keys.count == 1 && (shared.first?.count ?? 0) >= 4)
            return distinctive && shared.count * 3 >= keys.count * 2
        }
        return candidates.count == 1 ? [candidates[0].id] : []
    }
}
