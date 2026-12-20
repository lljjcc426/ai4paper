import Foundation

struct ChatModel: Identifiable {
    let id: String
    let name: String
    let efforts: [String]
    let recommended: String
    let isDefault: Bool
    let window: Int?
    let maximum: Int?
    let effectivePercent: Int

    static func effortName(_ id: String) -> String {
        switch id {
        case "none": "即时"
        case "minimal": "最低"
        case "low": "低"
        case "medium": "中"
        case "high": "高"
        case "xhigh": "超高"
        case "max": "最大"
        case "ultra": "极高"
        case "persistent": "持续"
        default: id
        }
    }

    // Use the live picker for availability. Only look up capacity for those models.
    static func catalog(_ values: [JSONObject]) -> [Self] {
        struct Capacity: Decodable {
            let slug: String
            let context_window: Int?
            let max_context_window: Int?
            let effective_context_window_percent: Int?
        }
        struct Cache: Decodable { let models: [Capacity] }
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let cache = try? JSONDecoder().decode(Cache.self, from: Data(contentsOf: home.appendingPathComponent("models_cache.json")))
        return values.compactMap { value in
            guard let id = value["model"] as? String, value["hidden"] as? Bool != true else { return nil }
            let meta = cache?.models.first { $0.slug == id }
            let efforts = (value["supportedReasoningEfforts"] as? [JSONObject] ?? []).compactMap { $0["reasoningEffort"] as? String }
            return Self(id: id, name: value["displayName"] as? String ?? id, efforts: efforts,
                        recommended: value["defaultReasoningEffort"] as? String ?? efforts.first ?? "low",
                        isDefault: value["isDefault"] as? Bool == true, window: meta?.context_window,
                        maximum: meta?.max_context_window, effectivePercent: meta?.effective_context_window_percent ?? 100)
        }
    }
}

extension Connection {
    // API endpoints don't share the subscription's model catalog. A nil effort
    // always leaves the choice to the service, including for third-party aliases.
    var apiEfforts: [String] {
        let id = model.trimmed.lowercased()
        let standard = ["low", "medium", "high"]
        switch provider {
        case .chatGPT: return []
        case .openAI, .custom:
            if id.hasPrefix("gpt-4") || id.hasPrefix("gpt-3.5") { return [] }
            if id.hasPrefix("gpt-6") { return standard + ["xhigh", "max"] }
            if id.hasPrefix("gpt-5.") {
                return id.hasPrefix("gpt-5.1") ? standard : standard + ["xhigh"]
            }
            if id.hasPrefix("gpt-5") { return ["minimal"] + standard }
            if id.hasPrefix("o1") || id.hasPrefix("o3") || id.hasPrefix("o4") { return standard }
            return standard + ["xhigh", "max"]
        case .deepSeek: return ["low", "high", "max"]
        case .gemini:
            return ["gemini-helium", "gemini-4-neon", "gemini-4-hydrogen"].contains(id) ? standard + ["xhigh"] : standard
        case .anthropic:
            if id.hasPrefix("claude-3") || id.hasPrefix("claude-4") || id.hasPrefix("claude-haiku-4") { return [] }
            if id.contains("-4-5") { return id.hasPrefix("claude-opus") ? standard : [] }
            if id.contains("-4-6") { return standard + ["max"] }
            return standard + ["xhigh", "max"]
        case .openRouter: return ["minimal"] + standard + ["xhigh", "max"]
        }
    }

    func resolved(_ models: [ChatModel]) -> Self {
        guard provider == .chatGPT else { return self }
        let chosen = model.trimmed.isEmpty ? models.first(where: \.isDefault) : models.first { $0.id == model }
        guard let chosen else { return self }
        var copy = self
        copy.model = chosen.id
        copy.effort = effort.flatMap { chosen.efforts.contains($0) ? $0 : nil } ?? chosen.recommended
        if copy.window != chosen.maximum { copy.window = nil }
        return copy
    }
}

enum WebPolicy: Equatable {
    case offline, quick, automatic, required

    init(_ question: String, fastest: Bool) {
        let offline = #/(?i)(?:不要|别|无需|不用|不需要|禁止|不许|不必|不准|不允许|不可|拒绝|不)\s*(?:再|去|使用|进行|在)?\s*(?:联网|上网|网上|搜网|网搜|网络搜索|网络检索|搜索网页|外部检索|查网|访问外网|调用网络)|(?:do not|don't|no|without|never|avoid)\s+(?:use\s+)?(?:the\s+)?(?:web|brows|online|internet|search)|离线回答/#
        let explicit = #/(?i)联网|上网|搜网|网搜|网上(?:查|搜|找|核实|检索)|查网|外网|搜[索一下]*(?:网页|全网)|全网搜|网页(?:查询|搜索|检索|查证)|网络(?:搜索|检索)|(?:查|搜|访问|打开|检索|浏览).{0,14}(?:官网|网页|网站|最新|arxiv|https?://)|谷歌|百度|crossref|(?:search|browse|check|look up|verify).{0,20}(?:web|online|internet|official site)|web search|google it/#
        let localOnly = #/(?i)(?:仅|只)(?:根据|用|限|依据|看|参考|从)(?:当前|这两份?|两份?|这几篇|本轮|本次)?(?:附件|原文|论文|本地)|only (?:use|from) (?:the )?(?:attachments?|papers?|pdfs?)/#
        if question.contains(offline) {
            self = .offline
        } else if question.contains(explicit) {
            self = .required
        } else if question.contains(localOnly) {
            self = .offline
        } else { self = fastest ? .quick : .automatic }
    }

    var enabled: Bool { self != .offline }

    var guidance: String {
        switch self {
        case .required: "用户要求联网，本轮须实际检索外部来源，指出查证结果并附原始链接。"
        case .automatic: "可自主联网。需要新信息、外部证据或有疑问时优先查证，检索词只包含必要的公开信息。"
        case .offline: "本轮只用本地资料。"
        case .quick: "可根据问题需要联网查证。检索词只包含必要的公开信息。"
        }
    }
}
