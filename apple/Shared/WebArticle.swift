import Foundation
import LuntaCore
import Paper2EpubKit

/// A web page's reading view: the core picks out the main text (`fetchWebPage` / `readWebPage`),
/// Paper2EpubKit fetches its images and writes the EPUB. As Lunta's `addWebPage`.
enum WebArticle {
    /// The page as the core reads it. `cookie`: a signed-in site's Cookie header (the page is then
    /// fetched here, with it; else the core fetches it anonymously).
    static func read(_ url: String, cookie: String?) async throws -> LuntaCore.WebPage {
        if let cookie, let u = URL(string: url), u.scheme == "https" {
            var r = URLRequest(url: u, timeoutInterval: 30)
            r.setValue(cookie, forHTTPHeaderField: "Cookie")
            r.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            r.httpShouldHandleCookies = false
            let (data, response) = try await URLSession.shared.data(for: r)
            let final = response.url?.absoluteString ?? url
            // only the same host keeps the cookie's page (a redirect elsewhere: read anonymously)
            if let h = response as? HTTPURLResponse, (200..<300).contains(h.statusCode), response.url?.host == u.host,
               let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
                return await Task.detached { readWebPage(html: html, url: final) }.value
            }
        }
        return try await Task.detached { try fetchWebPage(url: url) }.value
    }

    /// The EPUB and its plain text, or nil when the page has too little text for a reading view.
    static func epub(_ page: LuntaCore.WebPage) async -> (epub: Data, text: String)? {
        guard page.article.problem.isEmpty else { return nil }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ting-web-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let chapters: [Paper2Epub.WebChapter] = page.article.chapters.map { c in
            (title: c.title, html: c.html, headings: c.headings.map { (level: Int($0.level), id: $0.id, title: $0.title) })
        }
        let m = page.meta
        guard let r = try? await Paper2Epub.convert(webPage: chapters, imageURLs: page.article.images,
                                                    title: m.title.isEmpty ? page.url : m.title, authors: m.authors,
                                                    date: m.date, site: m.journal, url: page.url, into: tmp),
              let data = try? Data(contentsOf: r.file) else { return nil }
        return (data, r.fulltext)
    }
}
