import SwiftUI

struct ReadingTask: Codable, Equatable {
    enum State: String, Codable {
        case pending, running, completed, blocked, unfinished
        var label: String {
            switch self {
            case .pending: "待执行"
            case .running: "执行中"
            case .completed: "已完成"
            case .blocked: "受阻"
            case .unfinished: "未完成"
            }
        }
        var icon: String {
            switch self {
            case .pending: "circle"
            case .running: "circle.dotted"
            case .completed: "checkmark"
            case .blocked: "exclamationmark.circle"
            case .unfinished: "pause.circle"
            }
        }
    }

    var title: String
    var state: State
    init(_ title: String, _ state: State) { self.title = title; self.state = state }
}

// Local traces also work for saved conversations and providers without plans.
// Group repeated events into work items, preserving actual queries and URLs.
struct ReadingProgress {
    enum Kind: String, CaseIterable {
        case context = "整理上下文", paper = "查阅论文", history = "回查对话"
        case web = "联网检索", model = "分析资料", answer = "生成回答"
        var icon: String {
            switch self {
            case .context: "text.alignleft"
            case .paper: "book"
            case .history: "clock.arrow.circlepath"
            case .web: "globe"
            case .model: "sparkles"
            case .answer: "text.bubble"
            }
        }
        init(_ text: String) {
            switch text {
            case _ where text.hasPrefix("摘取 P") || text.hasPrefix("查找附件") || text.hasPrefix("读取附件"): self = .paper
            case _ where text.hasPrefix("回查") || text.hasPrefix("读取会话") || text.hasPrefix("查找会话"): self = .history
            case _ where text.hasPrefix("搜索网页") || text.hasPrefix("阅读网页") || text.hasPrefix("检索文献"): self = .web
            case _ where text.hasPrefix("连接 ") || text.hasPrefix("模型"): self = .model
            case "正在生成回答": self = .answer
            default: self = .context
            }
        }
    }

    var tasks = [ReadingTask]()
    var traces = [Kind: [String]]()
    var completed: Int { tasks.filter { $0.state == .completed }.count }

    init(_ activity: AnswerActivity, current: String? = nil) {
        let stopped = activity.interrupted == true
        var order = [Kind]()
        var failures = Set<Kind>()
        let events = activity.steps + [current].compactMap { $0 }
        for text in events {
            let failed = text.hasPrefix("工具未完成") || text == "工具调用失败"
            let kind = failed ? order.last ?? .model : Kind(text)
            if failed { failures.insert(kind) }
            if order.last != kind { order.append(kind) }
            if text == "搜索网页", traces[.web]?.last?.hasPrefix("搜索网页 · ") == true { continue }
            if traces[kind]?.contains(text) != true { traces[kind, default: []].append(text) }
        }
        if let plan = activity.plan, !plan.isEmpty {
            tasks = plan
            if current == nil {
                for i in tasks.indices where [.pending,.running].contains(tasks[i].state) { tasks[i].state = .unfinished }
            }
            return
        }
        let active = order.last
        let sequence = [.context] + order.filter { ![Kind.context, .model, .answer].contains($0) } + [.model, .answer]
        var seen = Set<Kind>()
        for kind in sequence where seen.insert(kind).inserted {
            let state: ReadingTask.State
            if failures.contains(kind) { state = .blocked }
            else if stopped && (active == kind || traces[kind] == nil) { state = .unfinished }
            else if current != nil && active == kind { state = .running }
            else if current != nil && (traces[kind] == nil || kind == .model && active != .answer) { state = .pending }
            else { state = .completed }
            let title: String
            switch kind {
            case .paper:
                let sources = traces[kind, default: []].filter { $0.hasPrefix("摘取 P") }
                title = sources.isEmpty ? "查找论文原文" : "提取 \(sources.count) 篇论文的相关段落"
            case .context: title = activity.omittedTurns ?? 0 > 0 ? "整理并压缩本轮上下文" : kind.rawValue
            case .model: title = "分析问题与资料"
            default: title = kind.rawValue
            }
            tasks.append(ReadingTask(title, state))
        }
    }
}

struct TaskProgress: View {
    let activity: AnswerActivity
    var current: String?
    @LocalState private var listOpen = true
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let data = ReadingProgress(activity, current: current)
        VStack(alignment: .leading, spacing: 9) {
            Button {
                withAnimation(reduced ? nil : .easeInOut(duration: 0.18)) { listOpen.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "checklist")
                    Text("任务清单").fontWeight(.semibold)
                    if !listOpen {
                        let next = data.tasks.first { $0.state == .running } ?? data.tasks.first { $0.state != .completed }
                        Text(next?.title ?? "已完成").lineLimit(1).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 2)
                    Text("\(data.completed)/\(data.tasks.count)").monospacedDigit().foregroundStyle(.secondary)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
                        .rotationEffect(.degrees(listOpen ? 180 : 0)).foregroundStyle(.secondary)
                }.frame(minHeight: 21).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("任务清单，已完成 \(data.completed) 项，共 \(data.tasks.count) 项")
                .accessibilityValue(listOpen ? "已展开" : "已收起")
            if listOpen {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(data.tasks.indices, id: \.self) { i in
                        let item = data.tasks[i]
                        let tint: Color = switch item.state {
                        case .running: .inkBlue
                        case .blocked, .unfinished: .orange
                        default: .secondary
                        }
                        HStack(alignment: .top, spacing: 7) {
                            Group {
                                if item.state == .running { ProgressView().controlSize(.mini) }
                                else { Image(systemName: item.state.icon).font(.system(size: 11, weight: .medium)) }
                            }.foregroundStyle(tint).frame(width: 15, height: 18)
                            Text(item.title).fixedSize(horizontal: false, vertical: true).frame(minHeight: 18)
                                .foregroundStyle(item.state == .pending ? Color.secondary : .primary)
                            Spacer(minLength: 0)
                            Text(item.state.label).font(.system(size: 11)).foregroundStyle(tint).frame(height: 18)
                        }.accessibilityElement(children: .combine)
                    }
                }
            }
            Divider()
            ForEach(ReadingProgress.Kind.allCases, id: \.self) { kind in
                if let lines = data.traces[kind], kind != .answer {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(lines, id: \.self) { line in
                                if let range = line.range(of: "https://"), let url = URL(string: String(line[range.lowerBound...])) {
                                    Link(String(line[range.lowerBound...]), destination: url).foregroundStyle(Color.inkBlue)
                                } else {
                                    Text(line).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: kind.icon).frame(width: 14)
                            Text(kind.rawValue)
                            Text("\(lines.count) 条").monospacedDigit()
                            if let last = lines.last, last != kind.rawValue {
                                let detail = last.components(separatedBy: " · ").last ?? last
                                Text(URL(string: detail)?.host ?? detail).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }.foregroundStyle(.secondary)
                }
            }
            if let summary = activity.summary, !summary.isEmpty {
                DisclosureGroup("思考摘要") {
                    Text(summary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            if activity.usage != nil || activity.firstTextMS != nil && current == nil || activity.searchUsage != nil {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    if let ms = activity.firstTextMS, current == nil {
                        Text("首段文字 " + String(format: "%.1f 秒", Double(ms) / 1000) + "  ·  总耗时 \(activity.seconds) 秒")
                    }
                    if let usage = activity.usage {
                        Text("输入 \(usage.input)  ·  命中缓存 \(usage.cached)  ·  输出 \(usage.output) tokens")
                    }
                    if let usage = activity.searchUsage {
                        Text("联网另用 \(usage.input) 输入  ·  命中缓存 \(usage.cached)  ·  \(usage.output) 输出")
                    }
                }.foregroundStyle(.secondary).monospacedDigit().font(.system(size: 11.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.font(.system(size: 12)).foregroundStyle(.primary)
            .padding(.vertical, 10).padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.42), in: RoundedRectangle(cornerRadius: 13))
    }
}
