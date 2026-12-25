import SwiftUI

struct DesktopPicker: View {
    @Binding var connection: Connection
    let models: [ChatModel]

    var body: some View {
        let active = connection.resolved(models)
        HStack(spacing: 12) {
            Picker("模型", selection: Binding(get: { active.model }, set: { id in
                connection.model = id
                connection.effort = models.first { $0.id == id }?.recommended
                connection.window = nil
            })) {
                ForEach(models) { model in Text(model.name).tag(model.id) }
                if !models.contains(where: { $0.id == active.model }) { Text(active.label).tag(active.model) }
            }
            if let model = models.first(where: { $0.id == active.model }), !model.efforts.isEmpty {
                Picker("推理强度", selection: Binding(get: { active.effort ?? model.recommended },
                                                      set: { connection.effort = $0 })) {
                    ForEach(model.efforts, id: \.self) { Text(ChatModel.effortName($0)).tag($0) }
                }.fixedSize()
            }
        }
    }
}

struct ModelMenu: View {
    @Environment(Workspace.self) private var w
    var body: some View {
        let connection = w.connection
        let model = w.selectedModel
        let efforts = model?.efforts ?? connection.apiEfforts
        let effortName = connection.effort.map(ChatModel.effortName) ?? "默认"
        HStack(spacing: 6) {
            Menu {
                Section("ChatGPT 订阅") {
                    ForEach(w.models) { option in
                        Button {
                            w.library.provider = .chatGPT
                            w.configure {
                                $0.model = option.id
                                $0.effort = option.recommended
                                $0.window = nil
                            }
                        } label: {
                            if model?.id == option.id { Label(option.name, systemImage: "checkmark") }
                            else { Text(option.name) }
                        }
                    }
                    if w.models.isEmpty {
                        Button("ChatGPT") { w.library.provider = .chatGPT; w.save() }
                    }
                }
                ForEach(Provider.allCases.filter { $0 != .chatGPT && w.library.settings[$0.id] != nil }) { provider in
                    Button(provider.rawValue + " · " + w.library.connection(for: provider).label) {
                        w.library.provider = provider
                        w.save()
                    }
                }
                Divider()
                Button("刷新模型列表") { Task { await w.refreshModels() } }
                Button("模型设置…") { w.settings = true }
            } label: {
                HStack(spacing: 4) {
                    Text(model?.name ?? connection.label).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(maxWidth: 125).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("选择模型 " + (model?.name ?? connection.label))
                .help("选择模型 · " + connection.provider.rawValue)
            if !efforts.isEmpty {
                Menu {
                    Section("推理强度") {
                        if connection.provider != .chatGPT {
                            Button { w.configure { $0.effort = nil } } label: {
                                if connection.effort == nil { Label("跟随服务默认", systemImage: "checkmark") }
                                else { Text("跟随服务默认") }
                            }
                        }
                        ForEach(efforts, id: \.self) { level in
                            Button { w.configure { $0.effort = level } } label: {
                                let name = ChatModel.effortName(level) + (model?.recommended == level ? "（默认）" : "")
                                if level == connection.effort { Label(name, systemImage: "checkmark") }
                                else { Text(name) }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(effortName)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("推理强度 " + effortName)
                    .help(connection.provider == .chatGPT ? "推理强度 · 模型按需使用工具" : "推理强度 · 支持的档位由模型和 API 服务决定")
            }
        }.font(.system(size: 12.5, weight: .medium)).foregroundStyle(.secondary)
    }
}

struct ContextIndicator: View {
    @Environment(Workspace.self) private var w
    @LocalState private var open = false

    var body: some View {
        let activity = w.reply?.activity ?? w.chat.messages.last(where: \.isAnswer)?.activity
        let model = w.selectedModel
        let selected = w.connection
        let same = activity?.modelID == selected.model && activity?.requestedWindow == selected.window
        let last = same ? activity?.usage?.lastTokens : nil
        let estimate = (selected.window ?? model?.window).map { $0 * (model?.effectivePercent ?? 100) / 100 }
        let capacity = (same ? activity?.usage?.capacity : nil) ?? estimate
        let fraction = min(1, Double(last ?? 0) / Double(max(1, capacity ?? 1)))
        let percent = Int((fraction * 100).rounded())
        let used = percent == 0 && fraction > 0 ? "<1" : String(percent)
        let hint = last != nil && capacity != nil ? "上下文窗口 · 已用 \(used)%" : "上下文窗口"
        Button { open.toggle() } label: {
            ZStack {
                Circle().stroke(.secondary.opacity(0.25), lineWidth: 2.6)
                Circle().trim(from: 0, to: fraction)
                    .stroke(fraction > 0.85 ? Color.orange : .inkBlue, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if last == nil { Circle().fill(.secondary.opacity(0.48)).frame(width: 3, height: 3) }
            }.frame(width: 15, height: 15).frame(width: 27, height: 28)
        }.buttonStyle(HoverButton(radius: 14)).accessibilityLabel(hint).help(hint)
            .popover(isPresented: $open, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("上下文窗口").font(.headline)
                        Spacer()
                        if last != nil, capacity != nil { Text(percent == 0 && fraction > 0 ? "剩余 >99%" : "剩余 \(100 - percent)%").foregroundStyle(.secondary) }
                    }
                    if let capacity {
                        ProgressView(value: fraction).tint(.inkBlue)
                        if let last {
                            Text("已用 \(last) / \(capacity) tokens").monospacedDigit()
                        } else { Text("可用约 \(capacity) tokens").monospacedDigit() }
                    } else { Text("模型尚未返回窗口大小").foregroundStyle(.secondary) }
                    if let model, let base = model.window, let maxWindow = model.maximum, maxWindow > base {
                        Picker("窗口", selection: Binding(get: { selected.window != nil }, set: { value in
                            w.configure { $0.window = value ? maxWindow : nil }
                        })) {
                            Text("默认 \(base/1000)K").tag(false)
                            Text("扩展 \(maxWindow/1000)K").tag(true)
                        }.pickerStyle(.segmented)
                    }
                    Divider()
                    if let n = activity?.omittedTurns, n > 0 {
                        Label("已压缩 \(n) 轮，可按轮次或关键词找回", systemImage: "text.magnifyingglass")
                    }
                    Text("按最近一次模型输入与输出计算，不累计历史请求。长对话会自动压缩，完整消息保留在本机。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.font(.system(size: 12.5)).padding(17).frame(width: 296)
            }
    }
}
