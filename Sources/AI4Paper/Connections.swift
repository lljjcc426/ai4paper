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
    var account: String { provider.rawValue + "@" + base.trimmed }
    var label: String { model.trimmed.isEmpty ? provider.rawValue : model.trimmed }

    func validate() throws {
        if provider == .chatGPT { return }
        guard let url = URL(string: base.trimmed), let host = url.host,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host)) else {
            throw ReadingError("请填写 HTTPS 服务地址。本机服务也可以使用 http://localhost。")
        }
        if model.trimmed.isEmpty { throw ReadingError("请填写模型 ID。") }
    }

    func answer(system: String, prompt: String, images: [Data] = [], testKey: String? = nil,
                update: @escaping (String) async -> Void = { _ in }) async throws -> String {
        try validate()
        if provider == .chatGPT {
            return try await Codex.reply(instruction: system, prompt: prompt, model: model.trimmed, images: images)
        }
        let token = try testKey ?? KeyStore.read(account)
        if token.isEmpty && provider != .custom { throw ReadingError("请先在「模型设置」填写 \(provider.rawValue) 的 API Key。") }
        let claude = provider == .anthropic
        let path = claude ? "messages" : "chat/completions"
        let baseURL = URL(string: base.trimmed)!
        let endpoint = baseURL.path.hasSuffix(path) ? baseURL : baseURL.appendingPathComponent(path)
        var request = URLRequest(url: endpoint, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = ["model": model.trimmed, "stream": true]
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
        if claude {
            request.setValue(token, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            payload["messages"] = [user]
            payload["system"] = system
            payload["max_tokens"] = 8192
        } else {
            if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            payload["messages"] = [["role": "system", "content": system], user]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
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
        var reply = ModelResponse(claude: claude)
        var lastUpdate = Date.distantPast
        for try await line in stream.lines {
            try Task.checkCancellation()
            let previous = reply.text.utf8.count
            try reply.consume(line)
            if reply.complete { break }
            if reply.text.utf8.count > previous && Date().timeIntervalSince(lastUpdate) > 0.075 {
                lastUpdate = Date()
                await update(reply.text)
            }
        }
        return try reply.finish()
    }
}

// Some compatible endpoints ignore stream=true and return one JSON document.
struct ModelResponse {
    let claude: Bool
    private(set) var text = ""
    private(set) var complete = false
    private var document = ""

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
        if text.trimmed.isEmpty { throw ReadingError("服务没有返回文字。请检查模型是否支持当前接口和流式输出。") }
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
            reason = (delta?["stop_reason"] ?? object?["stop_reason"]) as? String
            complete = object?["type"] as? String == "message_stop" || reason != nil
        } else {
            let choice = (object?["choices"] as? [[String: Any]])?.first
            let part = (choice?["delta"] ?? choice?["message"]) as? [String: Any]
            text += part?["content"] as? String ?? ""
            reason = choice?["finish_reason"] as? String
            complete = reason != nil || choice?["message"] != nil
        }
        if reason == "length" || reason == "max_tokens" {
            throw ReadingError("模型已达到输出长度上限。请缩小提问范围或分段翻译。")
        }
    }
}

enum KeyStore {
    static func item(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.lljjcc426.AI4Paper",
         kSecAttrAccount as String: account]
    }

    static func read(_ account: String) throws -> String {
        var query = item(account)
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        let code = SecItemCopyMatching(query as CFDictionary, &value)
        if code == errSecItemNotFound { return "" }
        guard code == errSecSuccess, let data = value as? Data else {
            throw ReadingError("无法读取钥匙串（\(code)）。")
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ token: String, account: String) throws {
        let query = item(account)
        let data = [kSecValueData as String: Data(token.utf8)]
        var status: OSStatus
        if token.isEmpty {
            status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return }
        } else {
            status = SecItemUpdate(query as CFDictionary, data as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query.merging(data) { _, new in new } as CFDictionary, nil)
            }
        }
        if status != errSecSuccess { throw ReadingError("无法更新钥匙串（\(status)）。") }
    }
}

enum Codex {
    static var path: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let nvm = home + "/.nvm/versions/node"
        let nodeVersions = (try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.npm-global/bin"]
            + nodeVersions.sorted { $0.localizedStandardCompare($1) == .orderedDescending }.map { nvm + "/" + $0 + "/bin" }
            + ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin", "/Applications/Codex.app/Contents/Resources"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":")
        return folders.map { $0 + "/codex" }.first(where: FileManager.default.isExecutableFile)
    }

    // The CLI owns the browser login and tokens. No credentials or prompts in shell arguments.
    private static func run(_ arguments: [String], input: String = "") async throws -> (Int32, String) {
        guard let path else { throw ReadingError("找不到 Codex CLI。请安装 Codex 或在模型设置中选择 API。") }
        let process = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (path as NSString).deletingLastPathComponent + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        for key in ["OPENAI_API_KEY", "CODEX_API_KEY", "OPENAI_BASE_URL"] { env.removeValue(forKey: key) }
        process.environment = env
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = outputPipe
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
                try outputPipe.fileHandleForReading.readToEnd() ?? Data()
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

    static func reply(instruction: String, prompt: String, model: String, images: [Data]) async throws -> String {
        guard try await login() else { throw ReadingError("请在模型设置中使用 ChatGPT 登录 Codex。") }
        var args = ["exec", "--json", "--ephemeral", "--ignore-user-config", "--skip-git-repo-check",
                    "--sandbox", "read-only", "-c", "web_search=\"disabled\"", "-c", "model_reasoning_effort=\"low\""]
        for feature in ["shell_tool", "multi_agent", "apps", "plugins", "hooks", "memories", "image_generation"] {
            args += ["--disable", feature]
        }
        if !model.isEmpty { args += ["--model", model] }
        var clips: [URL] = []
        defer { for clip in clips { try? FileManager.default.removeItem(at: clip) } }
        for image in images {
            let clip = FileManager.default.temporaryDirectory.appendingPathComponent("AI4Paper-\(UUID()).png")
            try image.write(to: clip, options: .atomic)
            clips.append(clip)
            args += ["--image", clip.path]
        }
        let (code, output) = try await run(args + ["-"], input: instruction + "\n\n" + prompt)
        var answer = ""
        var reason = ""
        for line in output.split(separator: "\n") {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                if line.hasPrefix("error:") { reason = String(line) }
                continue
            }
            switch event["type"] as? String {
            case "item.completed":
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
        return answer.trimmed
    }
}
