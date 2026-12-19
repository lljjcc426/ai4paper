import SwiftUI
import WebKit

/// WebKit lays out one selectable, continuous document. The PDF and all image coordinates stay native.
struct ArticleView: NSViewRepresentable {
    let paper: Paper
    let workspace: Workspace
    let reader: ReaderState
    let busy: Bool
    let revision: Int
    let jump: Int
    let settings: Settings

    struct Settings: Equatable {
        var mode: ArticleStyle
        var size: CGFloat
        var leading: Double
        var width: Double
        var emphasis: Bool
    }

    init(paper: Paper, workspace: Workspace, reader: ReaderState) {
        self.paper = paper
        self.workspace = workspace
        self.reader = reader
        busy = workspace.translating != nil || paper.isExample
        revision = reader.revision
        jump = reader.jump
        settings = Settings(mode: reader.style, size: reader.textSize, leading: reader.leading,
                            width: reader.columnWidth, emphasis: reader.emphasis)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        makeReader(coordinator: context.coordinator)
    }

    func makeReader(coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(coordinator, name: "reader")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = coordinator
        reader.article = web
        do {
            let math = try String(contentsOf: Assets.url("katex.min.js"), encoding: .utf8)
            config.userContentController.addUserScript(WKUserScript(source: math, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            let template = try String(contentsOf: Assets.url("Article.html"), encoding: .utf8)
            web.loadHTMLString(template, baseURL: nil)
        } catch { workspace.error = error.localizedDescription }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        let coordinator = context.coordinator
        let old = coordinator.owner
        coordinator.owner = self
        if coordinator.ready {
            if old.revision != revision || old.settings != settings || old.busy != busy {
                coordinator.display(in: web, includeText: old.revision != revision)
            }
            if old.jump != jump { coordinator.scroll(in: web) }
        }
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.owner.workspace.articleDrag = nil
        web.configuration.userContentController.removeScriptMessageHandler(forName: "reader")
        web.navigationDelegate = nil
        if coordinator.owner.reader.article === web { coordinator.owner.reader.article = nil }
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var owner: ArticleView
        var ready = false
        init(_ owner: ArticleView) { self.owner = owner }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            display(in: webView, includeText: true)
            scroll(in: webView)
        }

        func display(in web: WKWebView, includeText: Bool) {
            let s = owner.settings
            let mode = s.mode == .parallel ? "parallel" : s.mode == .chinese ? "chinese" : "original"
            let settings: [String: Any] = ["size": s.size, "mode": mode, "leading": s.leading, "width": s.width,
                                           "emphasis": s.emphasis, "disabled": owner.busy]
            let json = includeText ? (try? JSONEncoder().encode(owner.reader.pages)).map { String(decoding: $0, as: UTF8.self) } : nil
            let w = owner.workspace
            web.callAsyncJavaScript("update(text ? JSON.parse(text) : null, settings)",
                                    arguments: ["text": json ?? "", "settings": settings], in: nil, in: .page) { result in
                if case .failure(let error) = result { w.error = "重排显示失败。\(error.localizedDescription)" }
            }
        }

        func scroll(in web: WKWebView) {
            let reader = owner.reader
            let page = reader.page - 1, index = reader.paragraphTarget ?? -1
            web.evaluateJavaScript("jump(\(page),\(index))")
            reader.paragraphTarget = nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let w = owner.workspace, reader = owner.reader, paper = owner.paper
            guard w.reader === reader, reader.bilingual, let web = message.webView, web === reader.article,
                  let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
            if action == "dragend" { w.articleDrag = nil; return }
            if action == "clear" { w.selection = nil; return }
            if action == "link", let value = body["url"] as? String, let url = URL(string: value),
               ["http", "https"].contains(url.scheme) { NSWorkspace.shared.open(url); return }
            guard let p = body["page"] as? Int, reader.pages.indices.contains(p) else { return }
            if action == "page" { reader.page = p+1; return }
            if action == "pdf" { reader.page = p+1; reader.bilingual = false; return }
            guard let i = body["index"] as? Int, reader.pages[p].indices.contains(i) else { return }
            let block = reader.pages[p][i]
            var quote = Quote(paperID: paper.id, title: paper.title, page: p+1, endPage: block.endPage ?? (p+1),
                              text: block.original, imageBox: block.box)
            if block.isVisual {
                quote.paragraph = i
                if let latex = block.visual?.latex {
                    quote.text = latex
                }
            }
            switch action {
            case "selection", "drag":
                quote.text = body["text"] as? String ?? ""
                quote.paragraph = i
                quote.translated = body["translated"] as? Bool
                quote.endPage = max(quote.endPage, (body["end"] as? Int ?? p)+1)
                w.selection = quote
                if action == "drag" { w.articleDrag = quote }
            case "image":
                let store = w.files, picture = quote
                Task { [weak web] in
                    let image = await Task.detached(priority: .userInitiated) { try? store.image(for: picture, maxEdge: 1460) }.value
                    if let image {
                        web?.callAsyncJavaScript("setImage(p,i,base64)", arguments: ["p":p, "i":i, "base64":image.base64EncodedString()],
                                                 in: nil, in: .page, completionHandler: nil)
                    } else { _ = try? await web?.evaluateJavaScript("missingImage(\(p),\(i))") }
                }
            case "explain", "quote":
                w.addQuote(quote)
                if action == "explain" && w.chat.draft.isEmpty {
                    w.chat.draft = "请结合上下文解释这处\(block.original)，包括关键符号、对比关系和作者想说明的结论。"
                }
            case "translate": w.translate(paper: paper, only: .init(page: p, block: i))
            default: break
            }
        }
    }
}
