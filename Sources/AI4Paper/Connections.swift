import Foundation
import Security

enum Provider: String, CaseIterable, Identifiable, Codable {
    case chatGPT = "ChatGPT"
    case openAI = "OpenAI"
    case deepSeek = "DeepSeek"
    case gemini = "Gemini"
    case anthropic = "Anthropic"
    case openRouter = "OpenRouter"
    case custom = "自定义 API"

    var id: String { rawValue }
    var preset: Connection {
        switch self {
        case .chatGPT: return Connection(provider: self, base: "", model: "")
        case .openAI: return Connection(provider: self, base: "https://api.openai.com/v1", model: "gpt-6-luna")
        case .deepSeek: return Connection(provider: self, base: "https://api.deepseek.com", model: "deepseek-flash")
        case .gemini: return Connection(provider: self, base: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-helium")
        case .anthropic: return Connection(provider: self, base: "https://api.anthropic.com/v1", model: "claude-sonnet-4-6")
        case .openRouter: return Connection(provider: self, base: "https://openrouter.ai/api/v1", model: "openrouter/auto")
        case .custom: return Connection(provider: self, base: "http://localhost:11434/v1", model: "")
        }
    }
}

struct Connection: Codable, Equatable {
    var provider: Provider
    var base: String
    var model: String
    var effort: String?
    var window: Int?
    // keyID is only for locating an existing file-based Keychain entry.
    var keyID: UUID?
    var credentialScope: String { provider.rawValue + "@" + base.trimmed }
    var account: String { credentialScope + (keyID.map { "#" + $0.uuidString } ?? "") }
    var label: String { model.trimmed.isEmpty ? provider.rawValue : model.trimmed }

    var apiPayload: JSONObject {
        var payload: JSONObject = ["model": model.trimmed, "stream": true]
        guard let effort else { return payload }
        switch provider {
        case .openAI, .custom, .gemini, .deepSeek: payload["reasoning_effort"] = effort
        case .openRouter: payload["reasoning"] = ["effort": effort]
        case .anthropic: payload["output_config"] = ["effort": effort]
        case .chatGPT: break
        }
        return payload
    }

    func validate() throws {
        if provider == .chatGPT { return }
        guard let url = URL(string: base.trimmed), let host = url.host,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host)) else {
            throw ReadingError("请填写 HTTPS 服务地址。本机服务也可以使用 http://localhost。")
        }
        if model.trimmed.isEmpty { throw ReadingError("请填写模型 ID。") }
    }

    func answer(system: String, prompt: String, images: [Data] = [], testKey: String? = nil,
                tools: ResearchTools = ResearchTools(), update: @escaping AnswerUpdate = { _ in }) async throws -> String {
        try validate()
        if provider == .chatGPT {
            if system == Prompt.chat {
                return try await DesktopSession.answer(self, prompt: prompt, images: images, tools: tools, update: update)
            }
            return try await Codex.reply(instruction: system, prompt: prompt, model: model.trimmed, images: images, tools: tools, update: update, effort: effort ?? "low", window: window)
        }
        let token = try testKey ?? KeyStore.read(self)
        if token.isEmpty && provider != .custom { throw ReadingError("请先在「模型设置」填写 \(provider.rawValue) 的 API Key。") }
        let claude = provider == .anthropic
        let path = claude ? "messages" : "chat/completions"
        let baseURL = URL(string: base.trimmed)!
        let endpoint = baseURL.path.hasSuffix(path) ? baseURL : baseURL.appendingPathComponent(path)
        var request = URLRequest(url: endpoint, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload = apiPayload
        var user: [String: Any] = ["role": "user", "content": prompt]
        if !images.isEmpty {
            var parts: [[String: Any]] = [["type": "text", "text": prompt]]
            for image in images {
                let base64 = image.base64EncodedString()
                if claude {
                    parts.append(["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": base64]])
                } else {
                    parts.append(["type": "image_url", "image_url": ["url": "data:image/png;base64," + base64]])
                }
            }
            user["content"] = parts
        }
        var messages: [JSONObject]
        if claude {
            request.setValue(token, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            messages = [user]
            payload["system"] = system
            payload["max_tokens"] = 8192
        } else {
            if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            messages = [["role": "system", "content": system], user]
        }
        let definitions = tools.definitions
        if !definitions.isEmpty {
            payload["tools"] = definitions.map { spec -> JSONObject in
                if claude { return spec.definition(key: "input_schema") }
                return ["type": "function", "function": spec.definition(key: "parameters")]
            }
        }
        await update(.status("连接 " + label))
        var run = ToolRun(tools)
        var requestedSearch = false
        for round in 0...8 {
            try Task.checkCancellation()
            if round == 8 { payload["tools"] = nil }
            payload["messages"] = messages
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            var reply = try await fetch(request, claude: claude, update: update)
            let text = try reply.finish()
            if reply.calls.isEmpty {
                if !tools.required || run.retrievedExternal { return text }
                guard !requestedSearch && tools.definitions.contains(where: { ResearchTools.external.contains($0.name) }) else {
                    throw ReadingError("本轮没有取得联网证据。请检查文献检索或网页服务配置。")
                }
                requestedSearch = true
                messages.append(reply.assistantTurn)
                messages.append(["role": "user", "content": "请实际调用联网检索工具，取得来源后再回答。"])
                await update(.text(""))
                continue
            }
            guard payload["tools"] != nil else { throw ReadingError("模型请求了不可用的工具。") }
            messages.append(reply.assistantTurn)
            var results = [JSONObject]()
            for call in reply.calls {
                try Task.checkCancellation()
                let answer: String
                do {
                    let args = try call.input()
                    await update(tools.activity(call.name, args))
                    answer = try await run.call(call.name, arguments: args)
                } catch {
                    try Task.checkCancellation()
                    await update(.status("工具未完成 · " + error.localizedDescription))
                    answer = "Tool error: " + error.localizedDescription
                }
                if claude { results.append(["type": "tool_result", "tool_use_id": call.id, "content": answer]) }
                else { messages.append(["role": "tool", "tool_call_id": call.id, "content": answer]) }
            }
            if claude { messages.append(["role": "user", "content": results]) }
            await update(.text(""))
            await update(.status("模型正在整理资料"))
        }
        throw ReadingError("工具调用次数已用完。")
    }

    private func fetch(_ request: URLRequest, claude: Bool, update: @escaping AnswerUpdate) async throws -> ModelResponse {
        let (stream, response) = try await URLSession.shared.bytes(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            var detail = ""
            for try await line in stream.lines {
                detail += line
                if detail.count > 450 { break }
            }
            let object = try? JSONSerialization.jsonObject(with: Data(detail.utf8)) as? [String: Any]
            let reason = (object?["error"] as? [String: Any])?["message"] as? String ?? String(detail.prefix(250))
            throw ReadingError("\(provider.rawValue) 返回 \(code)。\(reason)")
        }
        await update(.status("模型思考中"))
        var reply = ModelResponse(claude: claude)
        var lastUpdate = Date.distantPast
        for try await line in stream.lines {
            try Task.checkCancellation()
            let previous = reply.text.utf8.count
            let summaries = reply.summary.utf8.count
            try reply.consume(line)
            if reply.summary.utf8.count != summaries { await update(.summary(reply.summary)) }
            if reply.complete { break }
            if reply.text.utf8.count > previous && Date().timeIntervalSince(lastUpdate) > 0.075 {
                lastUpdate = Date()
                await update(.text(reply.text))
            }
        }
        return reply
    }
}

struct ToolCall {
    var id = ""
    var name = ""
    var arguments = ""

    func input() throws -> JSONObject {
        guard let args = try JSONSerialization.jsonObject(with: Data(arguments.ifEmpty("{}").utf8)) as? JSONObject else {
            throw ReadingError("工具参数无效。")
        }
        return args
    }
}

// Some compatible endpoints ignore stream=true and return one JSON document.
struct ModelResponse {
    let claude: Bool
    private(set) var text = ""
    private(set) var complete = false
    private var document = ""
    private var fragments = [Int: ToolCall]()
    private(set) var summary = ""
    var calls: [ToolCall] { fragments.keys.sorted().compactMap { fragments[$0] } }

    var assistantTurn: JSONObject {
        if claude {
            var blocks: [JSONObject] = text.isEmpty ? [] : [["type": "text", "text": text]]
            for call in calls {
                blocks.append(["type": "tool_use", "id": call.id, "name": call.name, "input": (try? call.input()) ?? [:]])
            }
            return ["role": "assistant", "content": blocks]
        }
        let functions = calls.map { call -> JSONObject in
            ["id": call.id, "type": "function", "function": ["name": call.name, "arguments": call.arguments]]
        }
        return ["role": "assistant", "content": text, "tool_calls": functions]
    }

    init(claude: Bool) { self.claude = claude }

    mutating func consume(_ line: String) throws {
        guard line.hasPrefix("data:") else {
            if !document.isEmpty || line.trimmed.hasPrefix("{") { document += line + "\n" }
            return
        }
        let data = String(line.dropFirst(5)).trimmed
        if data.isEmpty { return }
        if data == "[DONE]" { complete = true; return }
        try decode(data)
    }

    mutating func finish() throws -> String {
        if !document.isEmpty {
            try decode(document)
            complete = true
        }
        if text.trimmed.isEmpty && calls.isEmpty { throw ReadingError("服务没有返回文字。请检查模型是否支持当前接口和流式输出。") }
        guard complete else { throw ReadingError("连接提前中断，回答不完整。请重新发送。") }
        return text.trimmed
    }

    private mutating func decode(_ data: String) throws {
        let object = try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any]
        if let error = object?["error"] as? [String: Any], let message = error["message"] as? String {
            throw ReadingError(message)
        }
        let reason: String?
        if claude {
            let delta = object?["delta"] as? [String: Any]
            let blocks = object?["content"] as? [[String: Any]]
            text += delta?["text"] as? String ?? blocks?.compactMap { $0["text"] as? String }.joined() ?? ""
            let index = object?["index"] as? Int ?? 0
            let start = object?["content_block"] as? JSONObject
            for (i, block) in (blocks ?? [start].compactMap { $0 }).enumerated() where block["type"] as? String == "tool_use" {
                var call = ToolCall(id: block["id"] as? String ?? "", name: block["name"] as? String ?? "")
                if let input = block["input"] as? JSONObject, !input.isEmpty {
                    call.arguments = String(decoding: try JSONSerialization.data(withJSONObject: input), as: UTF8.self)
                }
                fragments[blocks == nil ? index : i] = call
            }
            if let json = delta?["partial_json"] as? String { fragments[index]?.arguments += json }
            reason = (delta?["stop_reason"] ?? object?["stop_reason"]) as? String
            complete = object?["type"] as? String == "message_stop" || reason != nil
        } else {
            let choice = (object?["choices"] as? [[String: Any]])?.first
            let part = (choice?["delta"] ?? choice?["message"]) as? [String: Any]
            text += part?["content"] as? String ?? ""
            summary += part?["reasoning_summary"] as? String ?? ""
            for (i, item) in (part?["tool_calls"] as? [JSONObject] ?? []).enumerated() {
                let index = item["index"] as? Int ?? i
                var call = fragments[index] ?? ToolCall()
                if let id = item["id"] as? String { call.id = id }
                let function = item["function"] as? JSONObject
                call.name += function?["name"] as? String ?? ""
                call.arguments += function?["arguments"] as? String ?? ""
                fragments[index] = call
            }
            reason = choice?["finish_reason"] as? String
            complete = reason != nil || choice?["message"] != nil
        }
        if reason == "length" || reason == "max_tokens" {
            throw ReadingError("模型已达到输出长度上限。请缩小提问范围或分段翻译。")
        }
    }
}

enum KeyStore {
    // The existing items use the macOS file-based keychain. Its UI setting is
    // shared, so serialize access and restore it before leaving this scope.
    private static let lock = NSLock()
    static func withoutPrompt<T>(_ operation: () throws -> T) throws -> T {
        try lock.withLock {
            var previous: DarwinBoolean = false
            guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
                  SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
                throw ReadingError("无法静默访问钥匙串，已取消操作。")
            }
            defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
            return try operation()
        }
    }

    private static let authorizationRequired = [errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed]

    static func item(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.lljjcc426.AI4Paper",
         kSecAttrAccount as String: account]
    }

    private static func lookup(_ account: String) -> (OSStatus, Data?) {
        var query = item(account)
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        let code = SecItemCopyMatching(query as CFDictionary, &value)
        return (code, value as? Data)
    }

    static func read(_ connection: Connection) throws -> String {
        guard let device = DeviceKeys.local else { return try readKeychain(connection.account) }
        return try device.read(connection.credentialScope) {
            try readKeychain(connection.account)
        }
    }

    private static func readKeychain(_ account: String) throws -> String {
        let (code, value) = try withoutPrompt { lookup(account) }
        if code == errSecItemNotFound { return "" }
        if authorizationRequired.contains(code) {
            throw ReadingError("旧密钥无法自动迁移。请在「模型设置」填写一次 API Key 并保存，无需输入 Mac 密码。")
        }
        guard code == errSecSuccess, let data = value else {
            throw ReadingError("无法读取钥匙串（\(code)）。")
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ token: String, for connection: inout Connection) throws {
        if let device = DeviceKeys.local {
            try device.save(token, for: connection.credentialScope)
            return
        }
        var target = connection
        let status = try withoutPrompt {
            let query = item(target.account) as CFDictionary
            if token.isEmpty {
                let result = SecItemDelete(query)
                return result == errSecItemNotFound ? errSecSuccess : result
            }
            let data = [kSecValueData as String: Data(token.utf8)]
            // A file-based item can allow an update but refuse a subsequent read.
            let result = lookup(target.account).0
            if result == errSecSuccess { return SecItemUpdate(query, data as CFDictionary) }
            if authorizationRequired.contains(result) {
                // Re-signed builds may not own the old item. Store the newly
                // entered key separately, leaving the protected item untouched.
                target.keyID = UUID()
            } else if result != errSecItemNotFound { return result }
            let entry = item(target.account).merging(data) { _, new in new }
            return SecItemAdd(entry as CFDictionary, nil)
        }
        if authorizationRequired.contains(status) {
            throw ReadingError("钥匙串不允许静默更改密钥，未保存本次更改。")
        }
        if status != errSecSuccess { throw ReadingError("无法更新钥匙串（\(status)）。") }
        connection.keyID = target.keyID
    }
}

enum Codex {
    static var path: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let nvm = home + "/.nvm/versions/node"
        let nodeVersions = (try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []
        let folders = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin", "/Applications/Codex.app/Contents/Resources", "/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.npm-global/bin"]
            + nodeVersions.sorted { $0.localizedStandardCompare($1) == .orderedDescending }.map { nvm + "/" + $0 + "/bin" }
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":")
        return folders.map { $0 + "/codex" }.first(where: FileManager.default.isExecutableFile)
    }

    // The CLI owns the browser login and tokens. No credentials or prompts in shell arguments.
    private static func run(_ arguments: [String], input: String = "",
                            progress: ((JSONObject) async -> Void)? = nil) async throws -> (Int32, String) {
        guard let path else { throw ReadingError("找不到 Codex CLI。请安装 Codex 或在模型设置中选择 API。") }
        let process = process(path: path, arguments: arguments)
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        return try await collect(process, input: input, inputPipe: inputPipe, outputPipe: outputPipe, progress: progress)
    }

    static func process(path: String, arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (path as NSString).deletingLastPathComponent + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        for key in ["OPENAI_API_KEY", "CODEX_API_KEY", "OPENAI_BASE_URL"] { env.removeValue(forKey: key) }
        process.environment = env
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        return process
    }

    private static func collect(_ process: Process, input: String, inputPipe: Pipe, outputPipe: Pipe,
                                progress: ((JSONObject) async -> Void)?) async throws -> (Int32, String) {
        // A short-lived CLI may exit before the pipe reader finishes. Record its
        // exit before launching, without running a nested run loop on a Swift worker.
        let (statuses, completion) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { finished in
            completion.yield(finished.terminationStatus)
            completion.finish()
        }
        try Task.checkCancellation()
        try process.run()
        return try await withTaskCancellationHandler {
            let writer = Task.detached {
                defer { try? inputPipe.fileHandleForWriting.close() }
                try? inputPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            }
            let reader = Task.detached {
                let stream = outputPipe.fileHandleForReading
                guard let progress else { return try stream.readToEnd() ?? Data() }
                var result = Data()
                for try await line in stream.bytes.lines {
                    if line.first == "{", let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSONObject {
                        await progress(event)
                        if event["type"] as? String == "item.completed",
                           let item = event["item"] as? JSONObject, !["agent_message", "web_search", "mcp_tool_call"].contains(item["type"] as? String) { continue }
                    }
                    result.append(contentsOf: line.utf8)
                    result.append(10)
                }
                return result
            }
            var iterator = statuses.makeAsyncIterator()
            guard let status = await iterator.next() else { throw CancellationError() }
            let output = try await reader.value
            await writer.value
            try Task.checkCancellation()
            return (status, String(decoding: output, as: UTF8.self))
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    static func login(launch: Bool = false) async throws -> Bool {
        if launch {
            let (status, _) = try await run(["login"])
            if status != 0 { throw ReadingError("ChatGPT 登录未完成，请重新登录。") }
        }
        let (code, text) = try await run(["login", "status"])
        return code == 0 && text.localizedCaseInsensitiveContains("logged in using ChatGPT")
    }

    static func progress(_ event: JSONObject, tools: ResearchTools) -> AnswerEvent? {
        let kind = event["type"] as? String
        if kind == "turn.completed", let usage = event["usage"] as? JSONObject,
           let input = usage["input_tokens"] as? Int, let output = usage["output_tokens"] as? Int {
            return .usage(ModelUsage(input: input, cached: usage["cached_input_tokens"] as? Int ?? 0, output: output))
        }
        if kind == "turn.started" { return .status("模型思考中") }
        guard let item = event["item"] as? JSONObject else { return nil }
        let finished = kind == "item.completed"
        switch item["type"] as? String {
        case "reasoning":
            if finished, let text = item["text"] as? String, !text.isEmpty { return .summary(text) }
            return .status("模型思考中")
        case "web_search":
            let action = item["action"] as? JSONObject
            let source = (action?["url"] ?? action?["query"] ?? item["query"]) as? String ?? ""
            let label = action?["url"] == nil ? "搜索网页" : "阅读网页"
            return .status(source.isEmpty ? label : label + " · " + source)
        case "mcp_tool_call":
            if finished {
                return .status(item["status"] as? String == "failed" ? "工具调用失败" : "模型正在整理资料")
            }
            return tools.activity(item["tool"] as? String ?? "", item["arguments"] as? JSONObject ?? [:])
        case "agent_message":
            if finished, let text = item["text"] as? String { return .text(text) }
            return .status("正在生成回答")
        default: return nil
        }
    }

    static func reply(instruction: String, prompt: String, model: String, images: [Data],
                      tools: ResearchTools, update: @escaping AnswerUpdate, effort: String = "low", window: Int? = nil) async throws -> String {
        await update(.status("连接 ChatGPT"))
        guard try await login() else { throw ReadingError("请在模型设置中使用 ChatGPT 登录 Codex。") }
        var args = ["exec", "--json", "--ephemeral", "--ignore-user-config", "--skip-git-repo-check",
                    "--sandbox", "read-only", "-c", tools.online && tools.endpoint == nil ? "web_search=\"live\"" : "web_search=\"disabled\"",
                    "-c", "model_reasoning_effort=\"\(effort)\"", "-c", "model_reasoning_summary=\"auto\""]
        for feature in ["shell_tool", "multi_agent", "apps", "plugins", "hooks", "memories", "image_generation"] {
            args += ["--disable", feature]
        }
        if !model.isEmpty { args += ["--model", model] }
        if let window { args += ["-c", "model_context_window=\(window)"] }
        var clips: [URL] = []
        defer { for clip in clips { try? FileManager.default.removeItem(at: clip) } }
        var input = instruction + "\n\n" + prompt
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // An ephemeral reading session needs only the app's own reading guidance.
        // Keep login, sandbox and tool permissions identical to other requests.
        if instruction == Prompt.chat || tools.searchOnly {
            let role = FileManager.default.temporaryDirectory.appendingPathComponent("AI4Paper-\(UUID()).md")
            try instruction.write(to: role, atomically: true, encoding: .utf8)
            clips.append(role)
            let path = String(decoding: try encoder.encode(role.path), as: UTF8.self)
            args += ["-c", "model_instructions_file=\(path)", "-c", "features.skip_host_skill_discovery=true"]
            input = prompt
        }
        if !tools.definitions.isEmpty, let executable = Bundle.main.executableURL {
            let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent("AI4Paper-\(UUID()).json")
            try JSONEncoder().encode(tools).write(to: snapshot, options: .atomic)
            clips.append(snapshot)
            let command = String(decoding: try encoder.encode(executable.path), as: UTF8.self)
            let arguments = String(decoding: try encoder.encode(["--paper-tools", snapshot.path]), as: UTF8.self)
            args += ["-c", "mcp_servers.paper={command=\(command),args=\(arguments),tool_timeout_sec=55,env_vars=[\"HTTPS_PROXY\",\"https_proxy\",\"NO_PROXY\",\"no_proxy\"]}"]
        }
        for image in images {
            let clip = FileManager.default.temporaryDirectory.appendingPathComponent("AI4Paper-\(UUID()).png")
            try image.write(to: clip, options: .atomic)
            clips.append(clip)
            args += ["--image", clip.path]
        }
        let (code, output) = try await run(args + ["-"], input: input) { event in
            if let activity = progress(event, tools: tools) { await update(activity) }
        }
        var answer = ""
        var searched = false
        var reason = ""
        for line in output.split(separator: "\n") {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                if line.hasPrefix("error:") { reason = String(line) }
                continue
            }
            switch event["type"] as? String {
            case "item.completed":
                if let item = event["item"] as? JSONObject {
                    let type = item["type"] as? String
                    if type == "web_search" || (type == "mcp_tool_call" && item["status"] as? String != "failed" &&
                        ResearchTools.external.contains(item["tool"] as? String ?? "")) { searched = true }
                }
                if let item = event["item"] as? [String: Any], item["type"] as? String == "agent_message" {
                    answer = item["text"] as? String ?? ""
                }
            case "error": reason = event["message"] as? String ?? ""
            case "turn.failed": reason = (event["error"] as? [String: Any])?["message"] as? String ?? reason
            default: break
            }
        }
        guard code == 0, !answer.trimmed.isEmpty else {
            throw ReadingError("Codex 未返回回答。" + (reason.isEmpty ? "请检查登录、网络和 CLI 版本。" : String(reason.prefix(320))))
        }
        if tools.required && !searched { throw ReadingError("未取得实际联网检索结果，请重试。") }
        return answer.trimmed
    }
}
