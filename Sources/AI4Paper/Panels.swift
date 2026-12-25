import SwiftUI

struct EditPanel: View {
    let item: EditTarget
    @Environment(Workspace.self) private var w
    @Environment(\.dismiss) private var dismiss
    @LocalState private var name = ""
    @LocalState private var authors = ""
    @LocalState private var folderIDs: [UUID] = []
    @LocalState private var parent: UUID?
    var title: String {
        switch item {
        case .newFolder(let id, _): return id == nil ? "新建文件夹" : "新建子文件夹"
        case .folder: return "编辑文件夹"
        case .paper: return "编辑题录"
        case .chat: return "重命名对话"
        }
    }
    private var parentChoices: [Library.FolderRow]? {
        switch item {
        case .newFolder: return w.library.folderRows()
        case .folder(let folder):
            // A folder cannot become a child of itself or of one of its descendants.
            return w.library.folderRows(collapsed: [folder.id]).filter { $0.id != folder.id }
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text(title).font(.system(size: 18, weight: .semibold))
            TextField("名称", text: $name, axis: .vertical).lineLimit(1...4)
            if let parentChoices {
                Picker("位置", selection: $parent) {
                    Text("我的书库").tag(nil as UUID?)
                    ForEach(parentChoices) { row in Text(row.path).tag(Optional(row.id)) }
                }
                if case .newFolder(_, let ids) = item, !ids.isEmpty {
                    Text("同时添加所选的 \(ids.count) 篇论文").foregroundStyle(.secondary)
                }
            }
            if case .paper(let paper) = item {
                TextField("作者", text: $authors)
                Menu {
                    ForEach(w.library.folderRows()) { row in
                        Toggle(row.path, isOn: Binding(get: { folderIDs.contains(row.id) }, set: {
                            if $0 { folderIDs.append(row.id) } else { folderIDs.removeAll { $0 == row.id } }
                        }))
                    }
                } label: {
                    let names = w.library.folderRows().filter { folderIDs.contains($0.id) }.map(\.path)
                    Label(names.joined(separator: "、").ifEmpty("未分类"), systemImage: "folder").lineLimit(1)
                }.disabled(w.library.folders.isEmpty)
                Text(paper.filename).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    switch item {
                    case .newFolder(_, let ids):
                        let folder = Folder(name: name.trimmed, parent: parent)
                        w.library.folders.append(folder)
                        if !ids.isEmpty { w.file(ids, in: folder.id) }
                        if ids.isEmpty || w.shelf != nil { w.shelf = .folder(folder.id) }
                    case .folder(let folder):
                        if let i = w.library.folders.firstIndex(where: { $0.id == folder.id }) {
                            w.library.folders[i] = Folder(id: folder.id, name: name.trimmed, parent: parent)
                        }
                    case .paper(let paper):
                        w.updatePaper(paper.id) { $0.title = name.trimmed; $0.authors = authors.trimmed; $0.folderIDs = folderIDs }
                    case .chat(let chat):
                        if let i = w.library.chats.firstIndex(where: { $0.id == chat.id }) { w.library.chats[i].name = name.trimmed }
                    }
                    w.save()
                    dismiss()
                }.disabled(name.trimmed.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(24).frame(width: 410)
        .onAppear {
            switch item {
            case .newFolder(let id, _): parent = id
            case .folder(let folder): name = folder.name; parent = folder.parent
            case .paper(let paper): name = paper.title; authors = paper.authors; folderIDs = paper.folderIDs
            case .chat(let chat): name = chat.title
            }
        }
    }
}

struct ModelPanel: View {
    @Environment(Workspace.self) private var w
    @Environment(\.dismiss) private var dismiss
    @LocalState private var connection = Provider.chatGPT.preset
    @LocalState private var key = ""
    @LocalState private var removeKey = false
    @LocalState private var status = ""
    @LocalState private var failed = false
    @LocalState private var tools = false
    @LocalState private var memory = false
    @LocalState private var endpoint = ""
    @LocalState private var proxyPort = ""
    @Environment(\.accessibilityReduceMotion) private var reduced
    @LocalState private var action: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Mark(size: 26)
                Text("模型设置").font(.system(size: 17, weight: .semibold))
                Spacer()
                IconButton("xmark", "关闭", size: 12) { dismiss() }.glassPlate(Circle(), interactive: true)
            }.padding(.horizontal, 22).frame(height: 64)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 4) {
                    ForEach(Provider.allCases) { provider in
                        let selected = !tools && connection.provider == provider
                        Button { tools = false; load(provider) } label: {
                            HStack(spacing: 9) {
                                Image(systemName: provider == .chatGPT ? "person.crop.circle" : "key.horizontal")
                                    .frame(width: 17)
                                Text(provider.rawValue).font(.system(size: 13, weight: selected ? .semibold : .regular))
                                Spacer()
                                if provider == w.library.provider { Image(systemName: "checkmark").font(.system(size: 11)) }
                            }
                            .foregroundStyle(selected ? Color.inkBlue : Color.primary)
                            .padding(.horizontal, 11).frame(height: 35)
                            .background(selected ? Color.inkBlue.opacity(0.12) : Color.clear, in: Capsule())
                        }.buttonStyle(HoverButton(radius: 18)).disabled(action != nil)
                    }
                    Spacer()
                    Divider().padding(.horizontal, 8)
                    Button { tools = true; status = "" } label: {
                        Label("工具与记忆", systemImage: "slider.horizontal.3")
                            .font(.system(size: 13, weight: tools ? .semibold : .regular))
                            .padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 35, alignment: .leading)
                            .foregroundStyle(tools ? Color.inkBlue : Color.primary)
                            .background(tools ? Color.inkBlue.opacity(0.12) : Color.clear, in: Capsule())
                    }.buttonStyle(HoverButton(radius: 18)).disabled(action != nil)
                }.padding(9).frame(width: 179)
                    .glassPlate(RoundedRectangle(cornerRadius: 19, style: .continuous))
                    .padding(.leading, 10).padding(.vertical, 10)
                VStack(alignment: .leading, spacing: 14) {
                    if tools {
                        Text("工具与记忆").font(.system(size: 17, weight: .semibold))
                        VStack(alignment: .leading, spacing: 7) {
                            Toggle("跨会话记忆", isOn: $memory).toggleStyle(.switch)
                                .font(.system(size: 13, weight: .medium))
                            Text("关闭时，仅本轮用 @ 指定或明确提及且能唯一匹配标题的会话可读。开启后，模型可按需查找其他会话，包括已归档的消息和引文。")
                                .fixedSize(horizontal: false, vertical: true)
                        }.padding(12).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
                        field("网页检索服务 · 可选") { TextField("http://127.0.0.1:4496/mcp", text: $endpoint) }
                        field("Crossref 本机 HTTP 代理端口 · 可选") {
                            TextField("留空跟随系统，仅用于文献检索", text: $proxyPort)
                        }
                        Text("各档位均可按需查证。明确要求联网会检索，要求离线会关闭联网工具。搜索服务会收到查询词。")
                            .foregroundStyle(.secondary).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    } else if connection.provider == .chatGPT {
                        Text("使用 ChatGPT 订阅").font(.system(size: 17, weight: .semibold))
                        Text("通过本机 Codex CLI 使用 ChatGPT 的 Codex 额度。登录在浏览器完成，AI4Paper 不读取账号令牌。")
                            .foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        if let path = Codex.path {
                            HStack {
                                Circle().fill(w.loginState == true ? Color.green : Color.orange).frame(width: 8, height: 8)
                                Text(w.loginState == true ? "ChatGPT 已登录" : "尚未连接 ChatGPT")
                                Spacer()
                                if w.loginState == true { Button("刷新状态") { checkLogin() } }
                                else { Button("登录 ChatGPT") { checkLogin(launch: true) } }
                            }.disabled(action != nil).padding(12)
                                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
                            Text(path).font(.caption).lineLimit(2).truncationMode(.middle).foregroundStyle(.secondary).textSelection(.enabled)
                        } else {
                            Link("安装 Codex CLI 后重新打开设置", destination: URL(string: "https://developers.openai.com/codex/cli/")!)
                        }
                        if w.models.isEmpty {
                            field("模型 ID（可选）") { TextField("使用桌面端默认模型", text: $connection.model) }
                        } else {
                            DesktopPicker(connection: $connection, models: w.models)
                        }
                    } else {
                        Text(connection.provider == .anthropic ? "Anthropic Messages" : "OpenAI 兼容接口")
                            .font(.system(size: 17, weight: .semibold))
                        field("服务地址") {
                            TextField("https://…/v1", text: $connection.base)
                                .onChange(of: connection.base) {
                                    let stored = w.library.settings[connection.provider.id]
                                    connection.keyID = stored?.base.trimmed == connection.base.trimmed ? stored?.keyID : nil
                                    key = ""
                                    removeKey = false
                                }
                        }
                        field("模型 ID") {
                            TextField("输入服务商提供的模型 ID", text: Binding(get: { connection.model }, set: { id in
                                if id.trimmed != connection.model.trimmed { connection.effort = nil }
                                connection.model = id
                            }))
                        }
                        if !connection.apiEfforts.isEmpty {
                            HStack {
                                Picker("推理强度", selection: $connection.effort) {
                                    Text("跟随服务默认").tag(nil as String?)
                                    ForEach(connection.apiEfforts, id: \.self) { level in
                                        Text(ChatModel.effortName(level)).tag(Optional(level))
                                    }
                                }.fixedSize()
                                Text("支持的档位由模型和服务决定").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        field("API Key") {
                            HStack {
                                if removeKey {
                                    Text("保存后移除该地址的密钥").foregroundStyle(.red)
                                    Spacer()
                                    Button("撤销") { removeKey = false }
                                } else {
                                    let stored = w.library.settings[connection.provider.id]?.account == connection.account
                                    let configured = DeviceKeys.local.map { $0.hasKey(for: connection.credentialScope) == true } ?? stored
                                    let hint = connection.provider == .custom ? "本机服务可留空"
                                        : DeviceKeys.local == nil ? "只保存在 macOS 钥匙串"
                                        : stored ? "请在此填写一次 API Key，保存后更新可沿用" : "在本机加密保存，更新后自动沿用"
                                    SecureField(configured ? "已保存，留空沿用原密钥" : hint, text: $key)
                                    if configured && key.isEmpty {
                                        Button("移除密钥") { removeKey = true }.buttonStyle(.link)
                                    }
                                }
                            }
                        }
                        Text("发送与翻译会将相关文字传给所选服务，按供应商规则计费。修改地址后需单独配置密钥。")
                            .font(.caption).lineSpacing(2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if !status.isEmpty {
                        Text(status).lineLimit(3).foregroundStyle(failed ? Color.red : Color.secondary)
                            .font(.system(size: 12)).textSelection(.enabled)
                    }
                }.padding(.horizontal, 22).padding(.vertical, 17).font(.system(size: 12.5))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 410)
                .animation(reduced ? nil : .snappy(duration: 0.18), value: tools)
            Divider()
            HStack(spacing: 12) {
                if action != nil {
                    ProgressView().controlSize(.small)
                    Button("停止") { action?.cancel() }
                } else if !tools {
                    Button("测试连接") { test() }.help("向模型发送一条简短测试消息，可能使用额度。")
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tools ? "保存" : "保存并使用") {
                    do {
                        if !endpoint.trimmed.isEmpty {
                            try Connection(provider: .custom, base: endpoint.trimmed, model: "agent-web-search").validate()
                        }
                        if !proxyPort.trimmed.isEmpty && !(1...65535).contains(Int(proxyPort.trimmed) ?? 0) {
                            throw ReadingError("请输入 1 到 65535 之间的端口号。")
                        }
                        if !tools { try connection.validate() }
                        if !tools && connection.provider != .chatGPT && (removeKey || !key.trimmed.isEmpty) {
                            try KeyStore.save(removeKey ? "" : key.trimmed, for: &connection)
                        }
                        w.library.memoryEnabled = memory
                        w.library.literatureProxyPort = Int(proxyPort.trimmed)
                        w.library.searchEndpoint = endpoint.trimmed.isEmpty ? nil : endpoint.trimmed
                        if !tools {
                            w.library.settings[connection.provider.id] = connection
                            w.library.provider = connection.provider
                        }
                        w.save()
                        dismiss()
                    } catch { failed = true; status = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(action != nil)
            }.padding(.horizontal, 22).frame(height: 60)
        }
        .frame(width: 668)
        .onAppear {
            memory = w.library.memoryEnabled == true
            endpoint = w.library.searchEndpoint ?? ""
            proxyPort = w.library.literatureProxyPort.map(String.init) ?? ""
            load(w.library.provider)
        }
        .onDisappear { action?.cancel() }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 12, weight: .medium))
            content().textFieldStyle(.plain).padding(.horizontal, 11).frame(height: 32)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func load(_ provider: Provider) {
        connection = w.library.connection(for: provider)
        failed = false
        status = ""
        // Changing model settings shouldn't request access to a stored secret.
        key = ""
        removeKey = false
    }
    private func checkLogin(launch: Bool = false) {
        status = launch ? "请在浏览器中完成登录。" : "正在读取登录状态…"
        failed = false
        action = Task {
            defer { action = nil }
            do { w.loginState = try await Codex.login(launch: launch); await w.refreshModels(); status = "" }
            catch { failed = true; status = error.localizedDescription }
        }
    }
    private func test() {
        failed = false
        status = "正在测试连接…"
        action = Task {
            defer { action = nil }
            do {
                let testKey = removeKey ? "" : (key.trimmed.isEmpty ? nil : key.trimmed)
                _ = try await connection.answer(system: "Reply briefly without using tools.", prompt: "只回复 OK", testKey: testKey)
                status = "连接成功，已收到模型回复。"
            } catch { failed = true; status = Task.isCancelled ? "已停止" : error.localizedDescription }
        }
    }
}
