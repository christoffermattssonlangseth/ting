import SwiftUI
import WebKit
import LuntaCore

/// Where a piece is read. A stand-in until LuntaReaderKit's reader (Lunta's reading view with
/// highlights, read-aloud and summaries) is extracted: swap `SimpleReader` for it here and nothing
/// else changes. Takes the paper id in Ting's library.
struct ReaderHost: View {
    let paperID: String
    @ObservedObject private var center = FeedCenter.shared
    @State private var book: EpubBook?
    @State private var problem: String?

    var body: some View {
        Group {
            if let book {
                SimpleReader(book: book)
            } else if let problem {
                ContentUnavailableView("Can’t show this piece", systemImage: "doc.questionmark", description: Text(problem))
            } else {
                ProgressView()
            }
        }
        .navigationTitle(paper?.meta.title ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if let url = paper.flatMap({ URL(string: $0.meta.url) }) {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: url, subject: Text(paper?.meta.title ?? "")) { Label("Share", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .task(id: paperID) { await load() }
    }

    private var paper: Paper? { center.lib?.paper(id: paperID) }

    private func load() async {
        book = nil
        problem = nil
        guard let lib = center.lib else { return }
        let id = paperID
        do {
            book = try await Task.detached { try lib.openEpub(id: id) }.value
            try? lib.markOpened(id: id)
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// The unpacked EPUB's combined chapters in a web view, with a reading style.
struct SimpleReader: View {
    let book: EpubBook
    var body: some View { ReaderWebView(file: URL(fileURLWithPath: book.combined), dir: URL(fileURLWithPath: book.dir)) }
}

private let readerCSS = """
:root { color-scheme: light dark; }
html { -webkit-text-size-adjust: 100%; }
body { font: -apple-system-body; font-family: ui-serif, Georgia, serif; font-size: 19px; line-height: 1.55;
       max-width: 38em; margin: 0 auto; padding: 1.2em 1.1em 4em; }
h1, h2, h3, h4 { font-family: -apple-system, system-ui, sans-serif; line-height: 1.25; }
img, svg, figure { max-width: 100%; height: auto; }
figure { margin: 1.2em 0; }
figcaption { font-size: 0.85em; opacity: 0.75; }
a { color: #b8332a; }
@media (prefers-color-scheme: dark) { body { background: #1c1c1e; color: #e8e6e3; } a { color: #ff7b6e; } }
"""

private func readerConfiguration() -> WKWebViewConfiguration {
    let c = WKWebViewConfiguration()
    let js = "var s=document.createElement('style');s.textContent=`\(readerCSS)`;document.head.appendChild(s);"
    c.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    // the book is local; nothing it links to opens inside the reader
    c.websiteDataStore = .nonPersistent()
    return c
}

/// Links open in the browser, not in the reader.
final class ReaderNavigation: NSObject, WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.isFileURL { return .allow }
        if action.navigationType == .linkActivated {
            #if os(iOS)
            await UIApplication.shared.open(url)
            #else
            NSWorkspace.shared.open(url)
            #endif
        }
        return .cancel
    }
}

#if os(iOS)
private struct ReaderWebView: UIViewRepresentable {
    let file: URL, dir: URL
    func makeCoordinator() -> ReaderNavigation { ReaderNavigation() }
    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: readerConfiguration())
        w.navigationDelegate = context.coordinator
        w.loadFileURL(file, allowingReadAccessTo: dir)
        return w
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
private struct ReaderWebView: NSViewRepresentable {
    let file: URL, dir: URL
    func makeCoordinator() -> ReaderNavigation { ReaderNavigation() }
    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: readerConfiguration())
        w.navigationDelegate = context.coordinator
        w.loadFileURL(file, allowingReadAccessTo: dir)
        return w
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
