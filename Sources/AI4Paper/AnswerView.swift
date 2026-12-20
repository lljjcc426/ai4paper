import SwiftUI
import WebKit

@MainActor enum Typesetting {
    static let math = script("katex.min.js")
    static let markdown = script("markdown-it.min.js")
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
    @LocalState private var nearby = false
    @LocalState private var height: CGFloat = 24
    @LocalState private var failed = false

    var body: some View {
        if !failed && (text.contains(#"\("#) || text.contains(#"\["#) || text.contains("$") || text.contains("```") || text.contains(#/(?m)^\s*\|?\s*:?-{2,}:?\s*\|\s*:?-{2,}/#)) {
            // Retain measured heights in long transcripts, but only keep WebKit
            // documents for the visible answers and one screen on either side.
            VStack(spacing: 0) {
                if !deferOffscreen || nearby {
                    AnswerView(text: text, height: $height, failed: $failed)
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
            let formatted = text.replacingOccurrences(of: #"(?m)^#{1,5} (.+)$"#, with: "**$1**", options: .regularExpression)
            let markdown = try? AttributedString(markdown: formatted, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            Text(failed ? AttributedString(text) : markdown ?? AttributedString(text))
                .font(.system(size: 15)).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// Use one self-sizing document for mixed prose and math. Vertical scrolling belongs
// to the transcript, while long equations and code can pan sideways independently.
struct AnswerView: NSViewRepresentable {
    let text: String
    @Binding var height: CGFloat
    @Binding var failed: Bool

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
            web.loadHTMLString(try Typesetting.template.get(), baseURL: nil)
        } catch { DispatchQueue.main.async { failed = true } }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        let coordinator = context.coordinator
        let changed = text != coordinator.owner.text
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
            web.callAsyncJavaScript("render(source)", arguments: ["source": owner.text], in: nil, in: .page) { result in
                if case .failure = result { self.owner.failed = true }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let size = message.body as? [String: CGFloat], let width = size["width"],
                  let h = size["height"], width > 0, h > 2 else { return }
            sizes.removeAll { $0.width == width }
            if sizes.count == 2 { sizes.removeFirst() }
            sizes.append(CGSize(width: width, height: h))
            if h != owner.height { owner.height = h }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated, let url = action.request.url, ["https","http"].contains(url.scheme) {
                NSWorkspace.shared.open(url)
            }
            return action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
        }
    }
}
