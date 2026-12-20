import Foundation

typealias JSONObject = [String: Any]

struct PaperText: Codable {
    let ref: Reference
    let pages: [String]

    static func load(_ references: [Reference], files: Papers) throws -> [Self] {
        try references.map { ref in
            let url = files.reflowURL(ref.id)
            let layout = FileManager.default.fileExists(atPath: url.path)
                ? try JSONDecoder().decode([[Paragraph]].self, from: Data(contentsOf: url))
                : try files.read(ref.id)
            let pages = layout.map { blocks in
                blocks.map { block -> String in
                    if let formula = block.visual?.latex ?? block.formulaText {
                        return (block.equationNumber.map { "(\($0)) " } ?? "") + formula
                    }
                    if let labels = block.visual?.labels, !labels.isEmpty {
                        return labels.map(\.original).joined(separator: " · ")
                    }
                    return block.original
                }.filter { !$0.isEmpty }.joined(separator: "\n")
            }
            return PaperText(ref: ref, pages: pages)
        }
    }

    static func terms(_ query: String) -> Set<String> {
        var terms = Set<String>()
        for match in query.lowercased().matches(of: #/[a-z0-9_]{2,}|[\u{4e00}-\u{9fff}]{2,}|[\u{0370}-\u{03ff}]/#) {
            let token = String(match.0)
            if token.first?.isASCII == false && token.count > 2 {
                for i in token.indices.dropLast() { terms.insert(String(token[i...].prefix(2))) }
            } else { terms.insert(token) }
        }
        return terms
    }

    static func score(_ text: String, terms: Set<String>) -> Int {
        let lower = text.lowercased()
        return terms.reduce(0) { $0 + (lower.contains($1) ? 1 : 0) }
    }
}

struct AnswerActivity: Codable {
    var steps: [String] = []
    var seconds = 0
}

enum AnswerEvent {
    case status(String), summary(String), text(String)
}
typealias AnswerUpdate = (AnswerEvent) async -> Void

struct ResearchTool {
    let name: String
    let description: String
    let schema: JSONObject

    init(_ name: String, _ description: String, _ parameters: JSONObject, required: [String]) {
        self.name = name
        self.description = description
        self.schema = ["type": "object", "properties": parameters, "required": required, "additionalProperties": false]
    }

    func definition(key: String) -> JSONObject {
        ["name": name, "description": description, key: schema]
    }
}

struct ChatRecord: Codable {
    let title: String
    let text: String
    let explicit: Bool

    static func allowed(_ chats: [Conversation], current: UUID, selected: [UUID], memory: Bool) -> [Self] {
        chats.compactMap { chat in
            let explicit = selected.contains(chat.id)
            guard chat.id != current, !chat.messages.isEmpty, memory || explicit else { return nil }
            let turns = chat.messages.map { message in
                let references = message.quotes.map { "《\($0.title)》\($0.location) \($0.text)" }
                let role = message.isAnswer ? "助手" : "用户"
                return ([role + " " + message.text] + references).joined(separator: "\n")
            }
            return Self(title: chat.title, text: turns.joined(separator: "\n"), explicit: explicit)
        }
    }
}

// One immutable snapshot per question. Attachment numbers are local to the turn.
struct ResearchTools: Codable {
    var papers: [PaperText] = []
    var records: [ChatRecord] = []
    var online = false
    var endpoint: String?

    var definitions: [ResearchTool] {
        var result = [ResearchTool]()
        let number = ["type": "integer", "minimum": 1] as JSONObject
        let query = ["type": "string"]
        let strings: JSONObject = ["type": "array", "items": query]
        if !papers.isEmpty {
            result.append(ResearchTool("search_paper", "Search current PDF attachments for a term, phrase or symbol. Returns matching excerpts with attachment and page numbers.",
                                       ["query": query], required: ["query"]))
            result.append(ResearchTool("read_paper_page", "Read the text and available formulas on a PDF page. Attachment and page numbers start at 1. Use offset to continue a long page.",
                                       ["paper": number, "page": number, "offset": ["type": "integer", "minimum": 0]], required: ["paper", "page"]))
        }
        if !records.isEmpty {
            result.append(ResearchTool("search_chats", "Search titles and text of available past conversations by keyword. Returns matching conversation numbers and titles.",
                                       ["query": query], required: ["query"]))
            result.append(ResearchTool("read_chat", "Read a referenced conversation by its number. Use offset to continue a long conversation.",
                                       ["chat": number, "offset": ["type": "integer", "minimum": 0]], required: ["chat"]))
        }
        if online {
            result.append(ResearchTool("search_literature", "Search the public Crossref index by title, author or keywords for papers, dates and DOI links.",
                                       ["query": query], required: ["query"]))
            if endpoint != nil {
                result.append(ResearchTool("web_search", "Search the web for public sources, snippets and URLs.",
                                           ["queries": strings, "scope": ["type": "string", "enum": ["auto","web","academic"]]], required: ["queries"]))
                result.append(ResearchTool("web_read", "Read public URLs, DOI, arXiv or snapshot IDs. Use query to focus or start for a paragraph number.",
                                           ["sources": strings, "query": query, "start": number], required: ["sources"]))
            }
        }
        return result
    }

    func action(_ name: String, _ args: JSONObject) -> String {
        let query = args["query"] as? String ?? (args["queries"] as? [String])?.joined(separator: "、") ?? ""
        switch name {
        case "search_chats": return "查找会话 · " + query
        case "read_chat":
            let number = args["chat"] as? Int ?? 1
            return number > 0 && number <= records.count ? "读取会话 · " + records[number-1].title : "读取会话"
        case "search_paper": return "查找附件 · " + query
        case "read_paper_page": return "读取附件 \(args["paper"] as? Int ?? 1) · 第 \(args["page"] as? Int ?? 1) 页"
        case "search_literature": return "检索文献 · " + query
        case "web_read": return "阅读网页 · " + ((args["sources"] as? [String])?.first ?? "")
        default: return "搜索网页 · " + query
        }
    }

    func call(_ name: String, arguments args: JSONObject) async throws -> String {
        guard definitions.contains(where: { $0.name == name }) else { throw ReadingError("本次对话未启用此工具。") }
        switch name {
        case "search_chats":
            let query = (args["query"] as? String ?? "").trimmed
            let matches = records.enumerated().filter { _, record in
                query.isEmpty || record.title.localizedCaseInsensitiveContains(query) || record.text.localizedCaseInsensitiveContains(query)
            }
            return matches.prefix(12).map { "会话 \($0.offset+1)《\($0.element.title)》" }.joined(separator: "\n").ifEmpty("未找到相关会话。")
        case "read_chat":
            guard let i = args["chat"] as? Int, (1...records.count).contains(i) else { throw ReadingError("未找到指定会话。") }
            let offset = max(0, args["offset"] as? Int ?? 0)
            let remaining = records[i-1].text.dropFirst(offset)
            return "会话《\(records[i-1].title)》\n" + remaining.prefix(6000) +
                (remaining.count > 6000 ? "\n续读 offset=\(offset + 6000)" : "")
        case "read_paper_page":
            guard let i = args["paper"] as? Int, (1...papers.count).contains(i),
                  let p = args["page"] as? Int, p > 0, p <= papers[i-1].pages.count else {
                throw ReadingError("请核对附件编号与页码。")
            }
            let offset = max(0, args["offset"] as? Int ?? 0)
            let page = papers[i-1].pages[p-1].dropFirst(offset)
            return "《\(papers[i-1].ref.title)》[第 \(p) 页]\n" + page.prefix(8000) +
                (page.count > 8000 ? "\n续读 offset=\(offset + 8000)" : "")
        case "search_paper", "search_literature":
            guard let query = (args["query"] as? String)?.trimmed, !query.isEmpty else { throw ReadingError("请输入关键词。") }
            if name == "search_literature" { return try await Self.literature(query) }
            let terms = PaperText.terms(query)
            var hits = [(score: Int, excerpt: String)]()
            for (i, paper) in papers.enumerated() {
                for (j, page) in paper.pages.enumerated() {
                    let exact = page.range(of: query, options: .caseInsensitive)
                    let score = PaperText.score(page, terms: terms) + (exact == nil ? 0 : terms.count + 1)
                    guard score > 0 else { continue }
                    let match = exact ?? terms.compactMap { page.range(of: $0, options: .caseInsensitive) }.min { $0.lowerBound < $1.lowerBound }
                    let start = page.index(match?.lowerBound ?? page.startIndex, offsetBy: -240, limitedBy: page.startIndex) ?? page.startIndex
                    hits.append((score, "附件 \(i+1) [第 \(j+1) 页] " + page[start...].prefix(760)))
                }
            }
            return hits.isEmpty ? "未找到匹配内容。" : hits.sorted { $0.score > $1.score }.prefix(6).map(\.excerpt).joined(separator: "\n\n")
        default:
            guard let endpoint, let url = URL(string: endpoint) else { throw ReadingError("请检查网页检索地址。") }
            return try await Self.gateway(url, tool: name, args: args)
        }
    }

    private static func literature(_ query: String) async throws -> String {
        var url = URLComponents(string: "https://api.crossref.org/works")!
        url.queryItems = [URLQueryItem(name: "query.bibliographic", value: query),
                          URLQueryItem(name: "rows", value: "5"),
                          URLQueryItem(name: "select", value: "title,DOI,author,published,container-title")]
        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url.url!, timeoutInterval: 20))
        let object = try JSONSerialization.jsonObject(with: data) as? JSONObject
        guard let items = (object?["message"] as? JSONObject)?["items"] as? [JSONObject] else { throw ReadingError("Crossref 未返回文献。") }
        return items.map { item in
            let title = (item["title"] as? [String])?.first ?? ""
            let venue = (item["container-title"] as? [String])?.first ?? ""
            let authors = (item["author"] as? [JSONObject])?.prefix(4).compactMap { $0["family"] as? String }.joined(separator: ", ") ?? ""
            let year = ((item["published"] as? JSONObject)?["date-parts"] as? [[Int]])?.first?.first
            let doi = item["DOI"] as? String ?? ""
            return "\(title) · \(authors) · \(venue) \(year.map(String.init) ?? "") https://doi.org/\(doi)"
        }.joined(separator: "\n").ifEmpty("未找到相关文献。")
    }

    // agent-web-search exposes stateless JSON responses over Streamable HTTP.
    private static func gateway(_ url: URL, tool: String, args: JSONObject) async throws -> String {
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "method": "tools/call", "id": 1, "params": ["name": tool, "arguments": args]
        ])
        let (data, _) = try await URLSession.shared.data(for: request)
        let object = try JSONSerialization.jsonObject(with: data) as? JSONObject
        guard let result = object?["result"] as? JSONObject, let content = result["content"] as? [JSONObject] else {
            throw ReadingError("网页检索服务未返回结果。请检查 agent-web-search 的 /mcp 地址。")
        }
        return String(content.compactMap { $0["text"] as? String }.joined(separator: "\n").prefix(12000))
    }
}
