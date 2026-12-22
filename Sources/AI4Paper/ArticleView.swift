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
        var marks: [PaperHighlight]
    }

    init(paper: Paper, workspace: Workspace, reader: ReaderState) {
        self.paper = paper
        self.workspace = workspace
        self.reader = reader
        busy = workspace.translating != nil || paper.isExample
        revision = reader.revision
        jump = reader.jump
        settings = Settings(mode: reader.style, size: reader.textSize, leading: reader.leading,
                            width: reader.columnWidth, marks: reader.marks)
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
            config.userContentController.addUserScript(try Typesetting.math.get())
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
                                           "marks": s.marks.compactMap { m -> JSONObject? in
                                               guard let index = m.paragraph else { return nil }
                                               return ["page": m.page - 1, "index": index, "translated": m.translated,
                                                       "start": m.start, "end": m.end, "color": m.color]
                                           }, "disabled": owner.busy]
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
            if action == "leave" { reader.leavePassage(); return }
            if action == "hide" { if !reader.toolsPinned && reader.target != nil { reader.target = nil }; return }
            if action == "clear" {
                if reader.toolsPinned { return }
                if reader.target?.manual == true { reader.target = nil }
                w.selection = nil
                return
            }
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
                    quote.equation = latex
                    quote.equationNumber = block.equationNumber
                }
            }
            switch action {
            case "selection", "drag", "hover":
                let hover = action == "hover"
                if reader.toolsPinned { return }
                reader.enterPassage()
                quote.paragraph = i
                quote.translated = body["translated"] as? Bool
                if !hover {
                    quote.text = body["text"] as? String ?? ""
                    quote.endPage = max(quote.endPage, (body["end"] as? Int ?? p)+1)
                    w.selection = quote
                } else if quote.translated == true { quote.text = block.translation ?? block.original }
                if action == "drag" { w.articleDrag = quote; reader.target = nil; return }
                guard let rect = body["rect"] as? [CGFloat], rect.count == 4 else { return }
                let spans = (body["spans"] as? [[Int]] ?? []).map {
                    PaperHighlight(page: $0[0] + 1, paragraph: $0[1], translated: $0[2] == 1, start: $0[3], end: $0[4])
                }
                let anchor = CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
                let translation = quote.translated == true ? block.original : block.translation
                reader.target = ReadingTarget(quote: quote, anchor: anchor, manual: !hover, ranges: spans, outlines: hover ? [anchor] : [],
                                              translation: hover && block.translatable ? translation : nil,
                                              blockRole: hover ? block.role : nil,
                                              prefersAbove: body["above"] as? Bool == true)
            case "image":
                let store = w.files, picture = quote
                Task { [weak web] in
                    let image = await Task.detached(priority: .userInitiated) { try? store.image(for: picture, maxEdge: 1460) }.value
                    if let image {
                        web?.callAsyncJavaScript("setImage(p,i,base64)", arguments: ["p":p, "i":i, "base64":image.base64EncodedString()],
                                                 in: nil, in: .page, completionHandler: nil)
                    } else { _ = try? await web?.evaluateJavaScript("missingImage(\(p),\(i))") }
                }
            case "translate": w.translate(paper: paper, only: .init(page: p, block: i))
            default: break
            }
        }
    }
}
