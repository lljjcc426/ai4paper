import Foundation
import PDFKit

typealias JSONObject = [String: Any]

struct PaperText: Codable {
    let ref: Reference
    let pages: [String]
    var translations: [[String]] = []
    var headings: Set<String> = []
    var preprint: String?

    static func load(_ references: [Reference], files: Papers, identify: Bool = false) throws -> [Self] {
        try references.map { ref in
            let url = files.reflowURL(ref.id)
            let layout = FileManager.default.fileExists(atPath: url.path)
                ? try JSONDecoder().decode([[Paragraph]].self, from: Data(contentsOf: url))
                : try files.read(ref.id)
            var translations = [[String]]()
            var headings = Set<String>()
            let pages = layout.map { blocks in
                var lines = [String]()
                var keys = [String]()
                for block in blocks {
                    var source = block.original
                    var translated = block.translation ?? ""
                    if let formula = block.visual?.latex ?? block.formulaText {
                        source = (block.equationNumber.map { "(\($0)) " } ?? "") + formula
                    } else if let rows = block.visual?.rows, let header = rows.first {
                        // Keep column meanings when a hit is in the middle of a large table.
                        let columns = header.joined(separator: " | ")
                        lines.append("[表头] " + columns)
                        keys.append("")
                        for row in rows.dropFirst() {
                            lines.append("[表格转写] " + row.joined(separator: " | "))
                            keys.append(columns)
                        }
                        continue
                    } else if let labels = block.visual?.labels, !labels.isEmpty {
                        source = labels.map(\.original).joined(separator: " · ")
                        translated = labels.map(\.translation).joined(separator: " · ")
                    }
                    if source.isEmpty { continue }
                    source = source.replacingOccurrences(of: "\n", with: " ")
                    if block.role == .heading || block.role == .subheading { headings.insert(source) }
                    lines.append(source)
                    keys.append(translated)
                }
                translations.append(keys)
                return lines.joined(separator: "\n")
            }
            var paper = PaperText(ref: ref, pages: pages, translations: translations, headings: headings)
            if identify, let cover = PDFDocument(url: files.url(ref.id))?.page(at: 0)?.string,
               let stamp = cover.firstMatch(of: #/(?im)^\s*arXiv:\s*(\d{4}\.\d{4,5})(?:v\d+)?\s*\[/#) {
                paper.preprint = String(stamp.1)
            }
            return paper
        }
    }

    // Preserve the section boundary across page breaks for a heading lookup.
    private func section(_ query: String, paper: Int) -> String? {
        let title = Evidence.normalize(query).replacing(#/^(?:appendix\s+)?(?:[a-z]|\d+(?:\.\d+)*)[.:\s]+\s*/#, with: "")
        guard title.count >= 4 else { return nil }
        let matches = headings.filter { heading in
            let line = Evidence.normalize(heading)
            return line == title || line.hasSuffix(" " + title)
        }
        guard matches.count == 1, let heading = matches.first else { return nil }
        var section = ""
        var remaining = 3200
        for (page, body) in pages.enumerated() {
            var printedPage = false
            for line in body.split(separator: "\n") {
                if section.isEmpty && line != heading { continue }
                if !section.isEmpty && headings.contains(String(line)) { return section }
                if !printedPage {
                    section += "附件 \(paper) [第 \(page+1) 页]\n"
                    printedPage = true
                }
                section += line.prefix(remaining) + "\n"
                remaining -= line.count
                if remaining <= 0 { return section + "[本节未完，可按页续读]" }
            }
        }
        return section.isEmpty ? nil : section
    }

    /// Search the original and any local translation, return source evidence only.
    static func search(_ papers: [Self], query: String, paper: Int? = nil) -> String {
        let scope = papers.enumerated().filter { paper == nil || $0.offset + 1 == paper }
        if scope.isEmpty { return "请核对本轮附件编号。" }
        if scope.count == 1, let (i, item) = scope.first, let section = item.section(query, paper: i+1) { return section }
        let keys = Prompt.equationKeys(query)
        if !keys.isEmpty {
            let found = scope.compactMap { i, item -> String? in
                let text = Prompt.equations(item.pages, keys: keys, focus: [], budget: 1000)
                return text.isEmpty ? nil : "附件 \(i+1) " + text
            }
            if !found.isEmpty { return found.joined(separator: "\n") }
        }
        var entries = [Evidence.Passage]()
        var locations = [(page: String, prefix: String)]()
        for (i, paper) in scope {
            for (p, page) in paper.pages.enumerated() {
                let keys = paper.translations.indices.contains(p) ? paper.translations[p] : []
                var heading = ""
                for (line, part) in page.split(separator: "\n").enumerated() {
                    let source = String(part)
                    let translation = keys.indices.contains(line) ? keys[line] : ""
                    let table = source.hasPrefix("[表格转写]")
                    let prefix = table ? String(translation.prefix(220)) : heading
                    let location = "附件 \(i+1) [第 \(p+1) 页]"
                    for chunk in Evidence.passages(source) {
                        entries.append(Evidence.Passage(text: chunk, keywords: table ? "" : translation))
                        locations.append((location, prefix.isEmpty ? "" : " " + prefix))
                    }
                    heading = source.count < 80 && !table ? source : ""
                }
            }
        }
        let hits = Evidence.rank(entries, query: query, width: 560)
        guard let best = hits.first else { return "未找到匹配内容。" }
        var results = [String]()
        var seen = Set<String>()
        for hit in hits where hit.score >= best.score * 0.38 {
            if !seen.insert(hit.excerpt).inserted { continue }
            let next = hit.index + 1
            var evidence = hit.excerpt
            if evidence.count < 85, entries.indices.contains(next), locations[next].page == locations[hit.index].page {
                evidence += "\n" + entries[next].text.prefix(400)
                seen.insert(entries[next].text)
            }
            let location = locations[hit.index]
            results.append(location.page + location.prefix + "\n" + evidence)
            if results.count == 5 { break }
        }
        return results.joined(separator: "\n\n")
    }
}

struct ModelUsage: Codable {
    let input: Int
    let cached: Int
    let output: Int
    var lastTokens: Int?
    var capacity: Int?
}

struct AnswerActivity: Codable {
    var usage: ModelUsage?
    var promptCharacters: Int?
    var omittedTurns: Int?
    var firstTextMS: Int?
    var modelID: String?
    var requestedWindow: Int?
    var effort: String?
    var searchUsage: ModelUsage?
    var plan: [ReadingTask]?
    var planChanges: [PlanChange]?
    var summary: String?
    var interrupted: Bool?
    var steps: [String] = []
    var seconds = 0
}

enum AnswerEvent {
    case plan([ReadingTask])
    case status(String), summary(String), text(String), usage(ModelUsage)
    case tool(String, sources: [Reference])
    case attachment(String)
    case searchUsage(ModelUsage)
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
    var archived = false
    var branch = false
    var project: String?
    var sources: [Reference] = []

    var label: String {
        [title, project, archived ? "已归档" : nil, branch ? "分叉" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    static func allowed(_ chats: [Conversation], current: UUID, selected: [UUID], memory: Bool, projects: [UUID: String] = [:]) -> [Self] {
        guard memory || !selected.isEmpty else { return [] }
        return chats.compactMap { chat in
            let explicit = selected.contains(chat.id)
            guard chat.id != current, !chat.messages.isEmpty, memory || explicit else { return nil }
            let turns = chat.messages.map { message in
                let references = message.quotes.map { "《\($0.title)》\($0.location) \($0.text)" }
                let role = message.isAnswer ? "助手" : "用户"
                return ([role + " " + message.text] + references).joined(separator: "\n")
            }
            var seen = Set<UUID>()
            let sources = chat.messages.flatMap(\.answerSources).filter { seen.insert($0.id).inserted }
            return Self(title: chat.title, text: turns.joined(separator: "\n"), explicit: explicit,
                        archived: chat.archived == true, branch: chat.branchedFrom != nil,
                        project: chat.projectID.flatMap { projects[$0] }, sources: sources)
        }
    }
}

// One immutable snapshot per question. Attachment numbers are local to the turn.
struct ResearchTools: Codable {
    var papers: [PaperText] = []
    var records: [ChatRecord] = []
    var history: [String] = []
    var online = false
    var endpoint: String?
    var literatureProxyPort: Int?
    var required = false
    var searchOnly = false
    var planning = false
    static let external: Set<String> = ["web_search", "web_read", "search_literature", "read_arxiv"]

    var definitions: [ResearchTool] {
        if searchOnly { return [] }
        var result = [ResearchTool]()
        if planning {
            let fields: JSONObject = ["title": ["type": "string"],
                                      "state": ["type": "string", "enum": ["pending","running","completed","blocked"]]]
            let step: JSONObject = ["type": "object", "properties": fields, "required": ["title","state"], "additionalProperties": false]
            result.append(ResearchTool("update_plan", "Manage the user's live progress panel for substantial multi-step research. Publish a short, task-specific plan before gathering evidence. Update the full list at milestones, marking completed, running and blocked steps accurately. Close finished work before the final answer. Omit for simple requests. Use the user's language, no private reasoning.",
                                       ["tasks": ["type": "array", "items": step, "minItems": 1, "maxItems": 7]], required: ["tasks"]))
        }
        let number = ["type": "integer", "minimum": 1] as JSONObject
        let query = ["type": "string"]
        let strings: JSONObject = ["type": "array", "items": query]
        if !papers.isEmpty {
            result.append(ResearchTool("search_paper", "Search attached PDFs by keyword, equation (e.g. Eq. 3) or section heading. Set paper to its 1-based number to restrict results.",
                                       ["query": query, "paper": number], required: ["query"]))
            result.append(ResearchTool("read_paper_page", "Read the text and available formulas on a PDF page. Attachment and page numbers start at 1. Use offset to continue a long page.",
                                       ["paper": number, "page": number, "offset": ["type": "integer", "minimum": 0]], required: ["paper", "page"]))
        }
        if !history.isEmpty {
            result.append(ResearchTool("search_history", "Recover original user and assistant messages in this chat by turn (1-based) or query. Use offset to continue.",
                                       ["turn": number, "query": query, "offset": ["type": "integer", "minimum": 0]], required: []))
        }
        if !records.isEmpty {
            result.append(ResearchTool("search_chats", "Find past chats, including archives. Search by topic, project or keywords. Returns ranked IDs, titles and short evidence.",
                                       ["query": query], required: ["query"]))
            result.append(ResearchTool("read_chat", "Read messages in an available chat by number. Optional query for relevant passages, offset for sequential reading.",
                                       ["chat": number, "query": query, "offset": ["type": "integer", "minimum": 0]], required: ["chat"]))
        }
        if online {
            let available = papers.enumerated().compactMap { i, paper in paper.preprint == nil ? nil : "P\(i+1)" }
            if !available.isEmpty {
                result.append(ResearchTool("read_arxiv", "Fetch live original arXiv metadata, first submission date, version history and URL directly by attachment number. Available for " + available.joined(separator: ", "),
                                           ["paper": number], required: ["paper"]))
            }
            result.append(ResearchTool("search_literature", "Search Crossref for publication metadata and DOI. Put the original title or keywords in query and optional author names in author.",
                                       ["query": query, "author": query], required: ["query"]))
            if endpoint != nil {
                result.append(ResearchTool("web_search", "Search the web for public sources, snippets and URLs.",
                                           ["queries": strings, "scope": ["type": "string", "enum": ["auto","web","academic"]]], required: ["queries"]))
                result.append(ResearchTool("web_read", "Read public URLs, DOI, arXiv or snapshot IDs. Use query to focus or start for a paragraph number.",
                                           ["sources": strings, "query": query, "start": number], required: ["sources"]))
            }
        }
        return result
    }

    func activity(_ name: String, _ args: JSONObject) -> AnswerEvent {
        if name == "update_plan", let items = args["tasks"] as? [JSONObject] {
            return .plan(items.compactMap { item in
                guard let title = item["title"] as? String, let raw = item["state"] as? String,
                      let state = ReadingTask.State(rawValue: raw) else { return nil }
                return ReadingTask(title, state)
            })
        }
        let label = action(name, args)
        if name == "read_chat", let i = args["chat"] as? Int, (1...records.count).contains(i) {
            return .tool(label, sources: records[i-1].sources)
        }
        if name == "search_chats" { return .tool(label, sources: []) }
        if name == "search_paper" || name == "read_paper_page" { return .attachment(label) }
        return .status(label)
    }

    func action(_ name: String, _ args: JSONObject) -> String {
        let query = args["query"] as? String ?? (args["queries"] as? [String])?.joined(separator: "、") ?? ""
        switch name {
        case "search_history": return "回查当前对话 · " + ((args["turn"] as? Int).map { "第 \($0) 轮" } ?? query)
        case "search_chats": return "查找会话 · " + query
        case "read_chat":
            let number = args["chat"] as? Int ?? 1
            return number > 0 && number <= records.count ? "读取会话 · " + records[number-1].title : "读取会话"
        case "search_paper": return "查找附件" + ((args["paper"] as? Int).map { " P\($0)" } ?? "") + " · " + query
        case "read_paper_page": return "读取附件 \(args["paper"] as? Int ?? 1) · 第 \(args["page"] as? Int ?? 1) 页"
        case "read_arxiv":
            if let i = args["paper"] as? Int, papers.indices.contains(i-1), let id = papers[i-1].preprint {
                return "阅读网页 · https://arxiv.org/abs/" + id
            }
            return "阅读网页 · arXiv"
        case "search_literature": return "检索文献 · " + query
        case "web_read": return "阅读网页 · " + ((args["sources"] as? [String])?.first ?? "")
        case "web_search": return query.isEmpty ? "搜索网页" : "搜索网页 · " + query
        default: return "查询可用工具"
        }
    }

    func call(_ name: String, arguments args: JSONObject) async throws -> String {
        guard definitions.contains(where: { $0.name == name }) else { throw ReadingError("本次对话未启用此工具。") }
        switch name {
        case "update_plan": return "已同步到用户的进度面板。下一阶段开始或工作结束时同步实际状态。"
        case "search_history":
            let query = args["query"] as? String ?? ""
            if let number = args["turn"] as? Int {
                guard let turn = history.first(where: { $0.hasPrefix("[第 \(number) 轮]") }) else { return "本会话中没有该轮。" }
                let offset = max(0, args["offset"] as? Int ?? 0)
                let rest = turn.dropFirst(offset)
                return String(rest.prefix(2400)) + (rest.count > 2400 ? "\n续读 offset=\(offset + 2400)" : "")
            }
            let matches = Evidence.rank(history.map { .init(text: $0) }, query: query, width: 1000)
            return matches.prefix(3).map { hit in
                let label = history[hit.index].prefix(while: { $0 != "]" })
                return "[本会话 \(label.dropFirst())] " + hit.excerpt
            }.joined(separator: "\n").ifEmpty("在本会话中未命中。")
        case "search_chats":
            let query = (args["query"] as? String ?? "").trimmed
            let entries = records.map { Evidence.Passage(text: $0.text, title: $0.label) }
            if query.isEmpty {
                return records.prefix(12).enumerated().map { "会话 \($0.offset + 1)《\($0.element.label)》" }.joined(separator: "\n")
            }
            let hits = Evidence.rank(entries, query: query, width: 160)
            var lines = [String]()
            for hit in hits.prefix(6) {
                let item = records[hit.index]
                lines.append("会话 \(hit.index+1)《\(item.label)》\n" + hit.excerpt)
            }
            return lines.joined(separator: "\n").ifEmpty("未找到相关会话。")
        case "read_chat":
            guard let i = args["chat"] as? Int, (1...records.count).contains(i) else { throw ReadingError("未找到指定会话。") }
            let record = records[i-1]
            let label = "会话《\(record.label)》\n"
            if let query = args["query"] as? String, !query.trimmed.isEmpty, record.text.count > 3600 {
                let parts = Evidence.passages(record.text).map { Evidence.Passage(text: $0) }
                let hits = Evidence.rank(parts, query: query, width: 600)
                if !hits.isEmpty {
                    return label + hits.prefix(5).sorted { $0.index < $1.index }.map(\.excerpt).joined(separator: "\n…\n")
                }
            }
            let offset = max(0, args["offset"] as? Int ?? 0)
            let remaining = record.text.dropFirst(offset)
            return label + remaining.prefix(3600) + (remaining.count > 3600 ? "\n续读 offset=\(offset + 3600)" : "")
        case "read_paper_page":
            guard let i = args["paper"] as? Int, (1...papers.count).contains(i),
                  let p = args["page"] as? Int, p > 0, p <= papers[i-1].pages.count else {
                throw ReadingError("请核对附件编号与页码。")
            }
            let offset = max(0, args["offset"] as? Int ?? 0)
            let page = papers[i-1].pages[p-1].dropFirst(offset)
            return "《\(papers[i-1].ref.title)》[第 \(p) 页]\n" + page.prefix(8000) +
                (page.count > 8000 ? "\n续读 offset=\(offset + 8000)" : "")
        case "read_arxiv":
            guard let i = args["paper"] as? Int, i > 0, i <= papers.count, let id = papers[i-1].preprint else {
                throw ReadingError("此附件没有可识别的 arXiv 首页编号。")
            }
            let url = URL(string: "https://arxiv.org/abs/" + id)!
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            let (data, response) = try await URLSession.shared.data(for: request)
            let html = String(decoding: data, as: UTF8.self)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let title = html.firstMatch(of: #/name="citation_title" content="([^"]+)"/#),
                  let date = html.firstMatch(of: #/name="citation_date" content="([^"]+)"/#) else {
                throw ReadingError("未从 arXiv 原页取得题录。")
            }
            let versions = html.matches(of: #/\[(v\d+)\](?:<\/a>)?<\/strong>\s*\w+,\s+(\d{1,2} \w+ \d{4})/#)
                .map { "\($0.1) \($0.2)" }.joined(separator: ", ")
            return "P\(i) · \(title.1) · arXiv:\(id) · 首次提交 \(date.1) · \(url.absoluteString)\n" + versions
        case "search_paper", "search_literature":
            guard let query = (args["query"] as? String)?.trimmed, !query.isEmpty else { throw ReadingError("请输入关键词。") }
            if name == "search_literature" { return try await literature(query, author: args["author"] as? String) }
            return PaperText.search(papers, query: query, paper: args["paper"] as? Int)
        default:
            guard let endpoint, let url = URL(string: endpoint) else { throw ReadingError("请检查网页检索地址。") }
            return try await Self.gateway(url, tool: name, args: args)
        }
    }

    private func literature(_ query: String, author: String?) async throws -> String {
        var url = URLComponents(string: "https://api.crossref.org/works")!
        url.queryItems = [URLQueryItem(name: "query.title", value: query),
                          URLQueryItem(name: "rows", value: "12"),
                          URLQueryItem(name: "select", value: "title,DOI,author,published,container-title")]
        if let author, !author.trimmed.isEmpty { url.queryItems?.append(URLQueryItem(name: "query.author", value: author)) }
        let config = URLSessionConfiguration.ephemeral
        if let port = literatureProxyPort {
            config.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPSEnable as String: true, kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPSPort as String: port
            ]
        }
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url.url!, timeoutInterval: 12)
        request.setValue("AI4Paper/0.8 (https://github.com/lljjcc426/ai4paper)", forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where [.networkConnectionLost, .secureConnectionFailed].contains(error.code) {
            // A reset during the handshake is intermittent on some local proxies.
            try Task.checkCancellation()
            (data, response) = try await session.data(for: request)
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw ReadingError("Crossref 返回 HTTP \(http.statusCode)，可改用网页检索。")
        }
        let object = try JSONSerialization.jsonObject(with: data) as? JSONObject
        guard let items = (object?["message"] as? JSONObject)?["items"] as? [JSONObject] else { throw ReadingError("Crossref 未返回文献。") }
        let terms = Evidence.terms(query)
        var ranked = [(item: JSONObject, score: Double)]()
        for item in items {
            let title = (item["title"] as? [String])?.first ?? ""
            let words = Evidence.terms(title)
            let score = Double(words.intersection(terms).count) / Double(max(1, words.union(terms).count))
            ranked.append((item, score))
        }
        ranked.sort { $0.score > $1.score }
        let note = (ranked.first?.score ?? 0) < 0.8 ? "以下为相近候选，需核对标题和作者，不能认定为同一篇。\n" : ""
        let count = ranked.first?.score == 1 ? ranked.prefix(while: { $0.score == 1 }).count : 5
        let matches = ranked.prefix(count).map { entry -> String in
            let item = entry.item
            let title = (item["title"] as? [String])?.first ?? ""
            let venue = (item["container-title"] as? [String])?.first ?? ""
            let authors = (item["author"] as? [JSONObject])?.prefix(4).compactMap { $0["family"] as? String }.joined(separator: ", ") ?? ""
            let year = ((item["published"] as? JSONObject)?["date-parts"] as? [[Int]])?.first?.first
            let doi = item["DOI"] as? String ?? ""
            return "\(title) · \(authors) · \(venue) \(year.map(String.init) ?? "") https://doi.org/\(doi)"
        }.joined(separator: "\n")
        return matches.isEmpty ? "未找到相关文献。" : note + matches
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
        guard let result = object?["result"] as? JSONObject, result["isError"] as? Bool != true, let content = result["content"] as? [JSONObject] else {
            throw ReadingError("网页检索服务未返回结果。请检查 agent-web-search 的 /mcp 地址。")
        }
        return String(content.compactMap { $0["text"] as? String }.joined(separator: "\n").prefix(12000))
    }
}

/// One working set for a single question. The API driver and the local MCP
/// server both keep evidence already delivered out of subsequent tool results.
struct ToolRun {
    let tools: ResearchTools
    private var delivered = [Data: Int]()
    private var remaining = 32_000
    private(set) var retrievedExternal = false
    private var literatureFailure: String?

    init(_ tools: ResearchTools) { self.tools = tools }

    mutating func call(_ name: String, arguments: JSONObject) async throws -> String {
        try Task.checkCancellation()
        if name == "update_plan" { return try await tools.call(name, arguments: arguments) }
        let key = try JSONSerialization.data(withJSONObject: [name, arguments], options: .sortedKeys)
        if let index = delivered[key] {
            return "与本轮工具结果 #\(index) 相同，沿用已有证据。"
        }
        guard remaining > 0 else { return "本轮检索上下文已满。请根据已取得的证据回答并说明缺口。" }
        let result: String
        if name == "search_literature" {
            if let literatureFailure { throw ReadingError(literatureFailure) }
            do {
                result = try await tools.call(name, arguments: arguments)
            } catch let error as URLError where [.secureConnectionFailed, .cannotConnectToHost, .notConnectedToInternet].contains(error.code) {
                let reason = "Crossref 连接失败，\(error.localizedDescription) 可改用网页查证，或检查工具设置中的本机代理端口。"
                literatureFailure = reason
                throw ReadingError(reason)
            }
        } else {
            result = try await tools.call(name, arguments: arguments)
        }
        if ResearchTools.external.contains(name), !result.trimmed.isEmpty, result != "未找到相关文献。" { retrievedExternal = true }
        let index = delivered.count + 1
        delivered[key] = index
        let truncated = result.count > remaining
        let evidence = result.prefix(remaining)
        remaining -= evidence.count
        return "[工具结果 #\(index)]\n" + evidence + (truncated ? "\n[本轮检索上下文已满，结果有省略]" : "")
    }
}
