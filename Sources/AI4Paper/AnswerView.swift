import SwiftUI
import WebKit

@MainActor enum Typesetting {
    static let math = script("katex.min.js")
    static let markdown = script("markdown-it.min.js")
    static let visuals = script("AnswerVisuals.js")
    static let template = Result { try String(contentsOf: Assets.url("Answer.html"), encoding: .utf8) }

    private static func script(_ file: String) -> Result<WKUserScript, Error> {
        Result {
            let source = try String(contentsOf: Assets.url(file), encoding: .utf8)
            return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        }
    }
}

struct AnswerBody: View {
    let text: String
    var deferOffscreen = false
    var streaming = false
    var checkedTasks: [Int]?
    var note: String?
    var pages: [Int] = []
    var onNote: ((String) -> Void)?
    var onPage: ((Int, Int) -> Void)?
    var onCheck: (([Int]) -> Void)?
    @LocalState private var nearby = false
    @LocalState private var height: CGFloat = 24
    @LocalState private var failed = false

    var body: some View {
        let rich = text.contains("\n") || text.contains(#"\("#) || text.contains(#"\["#) || (!pages.isEmpty && text.contains("页]"))
            || text.contains("$") || text.contains("→") || text.contains("**") || text.contains("~~") || text.contains("`")
            || text.contains(#/^\s*(?:#{1,6}\s|>|[-+*]\s|\d+[.)]\s|---)/#)
        if !failed && rich {
            // Retain measured heights in long transcripts, but only keep WebKit
            // documents for the visible answers and one screen on either side.
            VStack(spacing: 0) {
                if !deferOffscreen || nearby {
                    AnswerView(text: text, height: $height, failed: $failed, streaming: streaming, checkedTasks: checkedTasks,
                               note: note, pages: pages, onNote: onNote, onPage: onPage, onCheck: onCheck)
                        .frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
                } else {
                    Color.clear.frame(height: height)
                }
            }
            .onGeometryChange(for: Bool.self) { proxy in
                guard let viewport = proxy.bounds(of: .scrollView) else { return true }
                return viewport.maxY >= -viewport.height && viewport.minY <= proxy.size.height + viewport.height
            } action: { nearby = $0 }
        } else {
            let markdown = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            Text(failed ? AttributedString(text) : markdown ?? AttributedString(text))
                .font(.system(size: 16)).lineSpacing(6).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// Use one self-sizing document for mixed prose and math. Vertical scrolling belongs
// to the transcript, while long equations and code can pan sideways independently.
struct AnswerView: NSViewRepresentable {
    let text: String
    @Binding var height: CGFloat
    @Binding var failed: Bool
    var streaming = false
    var checkedTasks: [Int]?
    var note: String?
    var pages: [Int] = []
    var onNote: ((String) -> Void)?
    var onPage: ((Int, Int) -> Void)?
    var onCheck: (([Int]) -> Void)?

    final class Document: WKWebView {
        // WKContentView captures wheel events before WKWebView.scrollWheel.
        // Let the transcript handle vertical gestures from the first hit test.
        override func hitTest(_ point: NSPoint) -> NSView? {
            if let event = NSApp.currentEvent, event.type == .scrollWheel,
               abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) { return nil }
            return super.hitTest(point)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView { makeDocument(context.coordinator) }

    func makeDocument(_ coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let scripts = config.userContentController
        scripts.add(coordinator, name: "answer")
        let web = Document(frame: .zero, configuration: config)
        web.navigationDelegate = coordinator
        web.setValue(false, forKey: "drawsBackground")
        do {
            scripts.addUserScript(try Typesetting.math.get())
            scripts.addUserScript(try Typesetting.markdown.get())
            scripts.addUserScript(try Typesetting.visuals.get())
            web.loadHTMLString(try Typesetting.template.get(), baseURL: nil)
        } catch { DispatchQueue.main.async { failed = true } }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        let coordinator = context.coordinator
        let changed = text != coordinator.owner.text || streaming != coordinator.owner.streaming || checkedTasks != coordinator.owner.checkedTasks
            || note != coordinator.owner.note || pages != coordinator.owner.pages
        coordinator.owner = self
        if changed {
            coordinator.sizes.removeAll()
            if coordinator.ready { coordinator.render(in: web) }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WKWebView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        // On a pane toggle, fit the last measurement for that width in the first
        // layout pass. WebKit only reports the new line wraps on the next frame.
        let known = context.coordinator.sizes.last { abs($0.width - width) < 0.5 }
        return CGSize(width: width, height: known?.height ?? height)
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.navigationDelegate = nil
        web.configuration.userContentController.removeScriptMessageHandler(forName: "answer")
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var owner: AnswerView
        var ready = false
        var sizes = [CGSize]()
        init(_ owner: AnswerView) { self.owner = owner }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            render(in: webView)
        }

        func render(in web: WKWebView) {
            let args: [String: Any] = ["source": owner.text, "checked": owner.checkedTasks as Any? ?? NSNull(),
                                       "interactive": owner.onCheck != nil, "streaming": owner.streaming,
                                       "note": owner.note as Any? ?? NSNull(), "pages": owner.pages, "canEdit": owner.onNote != nil]
            web.callAsyncJavaScript("render(source, checked, interactive, streaming, note, pages, canEdit)", arguments: args, in: nil, in: .page) { result in
                if case .failure = result { self.owner.failed = true }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let code = (message.body as? [String: String])?["copy"] {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                return
            }
            if let checked = (message.body as? [String: [Int]])?["checked"] {
                owner.checkedTasks = checked
                owner.onCheck?(checked)
                return
            }
            if let note = (message.body as? [String: String])?["note"] {
                owner.onNote?(note)
                return
            }
            if let link = message.body as? [String: Int], let index = link["index"], let page = link["page"] {
                owner.onPage?(index, page)
                return
            }
            if let box = (message.body as? [String: [CGFloat]])?["image"], box.count == 4, let web = message.webView {
                let rect = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
                Task { await exportFigure(in: web, rect: rect) }
                return
            }
            guard let size = message.body as? [String: CGFloat], let width = size["width"],
                  let h = size["height"], width > 0, h > 2 else { return }
            sizes.removeAll { $0.width == width }
            if sizes.count == 2 { sizes.removeFirst() }
            sizes.append(CGSize(width: width, height: h))
            if h != owner.height { owner.height = h }
        }

        private func exportFigure(in web: WKWebView, rect: CGRect) async {
            let config = WKSnapshotConfiguration()
            config.rect = rect.integral
            var saved = false
            defer { web.evaluateJavaScript("AnswerVisuals.finishExport(\(saved))", completionHandler: nil) }
            do {
                let image = try await web.takeSnapshot(configuration: config)
                guard let pixels = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: pixels)?.representation(using: .png, properties: [:]) else {
                    throw ReadingError("未能生成图表图片。")
                }
                let name = "AI4Paper-图解-\(Int(Date().timeIntervalSince1970 * 1000)).png"
                try png.write(to: URL.downloadsDirectory.appending(path: name), options: .withoutOverwriting)
                saved = true
            } catch { NSApp.presentError(error) }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated, let url = action.request.url, ["https","http"].contains(url.scheme) {
                NSWorkspace.shared.open(url)
            }
            return action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
        }
    }
}
