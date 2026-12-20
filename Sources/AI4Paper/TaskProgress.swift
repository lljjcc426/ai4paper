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
    var failed = Set<Kind>()
    var traces = [Kind: [String]]()
    var completed: Int { tasks.filter { $0.state == .completed }.count }

    init(_ activity: AnswerActivity, current: String? = nil) {
        var previous = Kind.model
        let events = activity.steps + [current].compactMap { $0 }
        for text in events {
            let failed = text.hasPrefix("工具未完成") || text == "工具调用失败"
            let kind = failed ? previous : Kind(text)
            if failed { self.failed.insert(kind) }
            previous = kind
            if text == "搜索网页", traces[.web]?.last?.hasPrefix("搜索网页 · ") == true { continue }
            if traces[kind]?.contains(text) != true { traces[kind, default: []].append(text) }
        }
        tasks = activity.plan ?? []
        if current == nil {
            for i in tasks.indices where [.pending, .running].contains(tasks[i].state) { tasks[i].state = .unfinished }
        }
    }
}

struct PlanChange: Codable {
    let second: Int
    let tasks: [ReadingTask]

    var label: String {
        let count = tasks.filter { $0.state == .completed }.count
        let next = tasks.first { $0.state == .running } ?? tasks.first { $0.state != .completed }
        return "\(count)/\(tasks.count)  " + (next.map { $0.state.label + " · " + $0.title } ?? "已完成")
    }
}

struct PlanPanel: View {
    let tasks: [ReadingTask]
    @LocalState private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let count = tasks.filter { $0.state == .completed }.count
        let running = tasks.filter { $0.state == .running }
        let next = running.first ?? tasks.first { $0.state != .completed }
        let summary = running.count > 1 ? "并行 · " + running.map(\.title).joined(separator: "、") :
            next.map { $0.state == .running ? $0.title : $0.state.label + " · " + $0.title } ?? "已完成"
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(reduced ? nil : .easeInOut(duration: 0.16)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checklist").foregroundStyle(.secondary)
                    Text("任务清单").fontWeight(.semibold).fixedSize()
                    if !expanded {
                        if !running.isEmpty { ProgressView().controlSize(.mini) }
                        Text(summary).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 2)
                    Text("\(count)/\(tasks.count)").monospacedDigit().foregroundStyle(.secondary)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
                        .rotationEffect(.degrees(expanded ? 180 : 0)).foregroundStyle(.secondary)
                }.frame(minHeight: 24).contentShape(Rectangle())
            }.buttonStyle(HoverButton(radius: 7))
                .accessibilityLabel("任务清单，已完成 \(count) 项，共 \(tasks.count) 项" + (expanded ? "" : "，" + summary))
                .accessibilityValue(expanded ? "已展开" : "已收起")
            if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(tasks.indices, id: \.self) { i in
                        let item = tasks[i]
                        let tint: Color = switch item.state {
                        case .running: .inkBlue
                        case .blocked, .unfinished: .orange
                        case .completed: .green
                        default: .secondary
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Group {
                                if item.state == .running { ProgressView().controlSize(.mini) }
                                else { Image(systemName: item.state.icon).font(.system(size: 11, weight: .medium)) }
                            }.foregroundStyle(tint).frame(width: 15)
                            Text(item.title).lineLimit(2).help(item.title)
                                .fontWeight(item.state == .running ? .semibold : .regular)
                                .foregroundStyle(item.state == .completed ? Color.secondary : .primary)
                            Spacer(minLength: 0)
                            Text(item.state.label).font(.system(size: 11)).foregroundStyle(tint).fixedSize()
                        }.frame(minHeight: 20).accessibilityElement(children: .combine)
                    }
                }.padding(.leading, 10)
                    .overlay(alignment: .leading) { Color.secondary.opacity(0.2).frame(width: 1) }.padding(.leading, 6)
            }
            Divider()
        }.font(.system(size: 12)).padding(.horizontal, 4)
    }
}

struct TaskProgress: View {
    let activity: AnswerActivity
    var current: String?
    var body: some View {
        let data = ReadingProgress(activity, current: current)
        VStack(alignment: .leading, spacing: 9) {
            if current == nil, activity.plan?.isEmpty == false {
                PlanPanel(tasks: data.tasks)
                if let changes = activity.planChanges, changes.count > 1 {
                    DisclosureGroup("进度更新 · \(changes.count) 次") {
                        ForEach(changes.indices, id: \.self) { index in
                            let change = changes[index]
                            HStack(alignment: .firstTextBaseline) {
                                Text("\(change.second) 秒").monospacedDigit().foregroundStyle(.secondary)
                                Text(change.label).fixedSize(horizontal: false, vertical: true)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.foregroundStyle(.secondary)
                }
            }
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
                            if data.failed.contains(kind) {
                                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).help("有调用未完成")
                            }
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
