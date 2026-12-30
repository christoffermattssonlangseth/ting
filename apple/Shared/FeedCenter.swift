import Foundation
import SwiftUI
import LuntaCore
import TingCore
#if os(iOS)
import UIKit
#endif

/// The app's state: the library (a Lunta library in Ting's own folder), the feed on it, and what
/// is being opened. The core does the work (ting-core's `Feed`: the sources, free-only checks,
/// the last ten days, in `<library>/ting.json`); here: when to look, opening a piece, the views.
@MainActor
final class FeedCenter: ObservableObject {
    static let shared = FeedCenter()

    @Published private(set) var view: OpinionView?
    @Published private(set) var sites: [Site] = []
    @Published private(set) var running = false
    /// Why the last look stopped, when it couldn't save what it found.
    @Published private(set) var lookProblem: String?
    @Published private(set) var startProblem: String?
    /// While the library is being made ready: moved into iCloud, or fetched from it.
    @Published private(set) var startNote: String?
    /// Pieces being made ready to read (by key), and why one couldn't be.
    @Published private(set) var opening: Set<String> = []
    @Published var problem: [String: String] = [:]

    private(set) var lib: Library?
    private var feed: Feed?
    private var timer: Timer?
    /// iCloud: hears about the other device's changes as they arrive (CloudLibrary.swift).
    private var opsWatcher: CloudOpsWatcher?

    private static var tz: Int32 { Int32(TimeZone.current.secondsFromGMT() / 60) }
    private static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    // MARK: Start

    func start() async {
        guard feed == nil else { return }
        let note: @Sendable (String) -> Void = { text in Task { @MainActor in FeedCenter.shared.startNote = text } }
        // where the library is (iCloud, moving a local one into it the first time), off the main thread
        let (root, inCloud) = await Task.detached { Storage.resolve(report: note) }.value
        if inCloud { await CloudLibrary.prepareLogs(root, report: note) }
        startNote = nil
        do {
            let (lib, feed) = try await Task.detached { () throws -> (Library, Feed) in
                let local = Storage.localURL, cache = Storage.cacheURL
                for d in [root, local, cache] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
                let lib = try Library.open(root: root.path, cacheDir: cache.path, deviceId: Storage.deviceID)
                let feed = Feed(library: lib, libraryDir: root.path, localDir: local.path)
                feed.setCookieSource(source: CookieJar.shared)
                return (lib, feed)
            }.value
            self.lib = lib
            self.feed = feed
        } catch {
            startProblem = "Couldn’t open Ting’s library: \(error.localizedDescription)"
            return
        }
        if inCloud { opsWatcher = CloudOpsWatcher { FeedCenter.shared.refreshFromCloud() } }
        reload()
        if view?.lastRun == nil { await run() } else { await runIfDue() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { _ in
            Task { @MainActor in await FeedCenter.shared.runIfDue() }
        }
    }

    /// The other device changed the library (its change log, or ting.json): read again. iCloud is
    /// also asked for the newest version of the change logs here (a no-op when they are current).
    func refreshFromCloud() {
        guard let lib, Storage.inCloud else { return }
        let root = Storage.libraryURL()
        Task.detached(priority: .utility) {
            for p in lib.pendingDownloads() where p.contains("/ops/") {
                CloudLibrary.startDownload(CloudLibrary.realURL(forPlaceholder: p))
            }
            let ops = root.appendingPathComponent("ops")
            for f in (try? FileManager.default.contentsOfDirectory(at: ops, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "jsonl" {
                CloudLibrary.startDownload(f)
            }
            let feedFile = root.appendingPathComponent("ting.json")
            guard CloudLibrary.isDownloaded(feedFile) || !FileManager.default.fileExists(atPath: feedFile.path) else {
                CloudLibrary.startDownload(feedFile)
                return
            }
            _ = try? lib.refresh()
            await MainActor.run { FeedCenter.shared.reload() }
        }
    }

    func reload() {
        guard let feed else { return }
        view = feed.view(nowMs: Self.nowMs, tzMin: Self.tz)
        sites = feed.listSites()
    }

    // MARK: Looking

    /// Once a day at the morning time (a phone leaves the first two hours to a computer).
    func runIfDue() async {
        guard let feed else { return }
        refreshFromCloud()
        // no look has been finished yet (the app was left during the first): again
        if view != nil, view?.lastRun == nil { await run(); return }
        #if os(iOS)
        let phone = true
        #else
        let phone = false
        #endif
        if feed.isDue(nowMs: Self.nowMs, tzMin: Self.tz, phone: phone) { await run() } else { reload() }
    }

    /// Looks at every source now, off the main thread. The core saves each source's pieces when it
    /// is done, and the slow ones take a minute: they are shown as they come.
    func run() async {
        guard let feed, !running else { return }
        running = true
        lookProblem = nil
        #if os(iOS)
        // left during a look: iOS gives it a little longer
        var more = UIBackgroundTaskIdentifier.invalid
        more = UIApplication.shared.beginBackgroundTask(withName: "Looking for pieces") {
            UIApplication.shared.endBackgroundTask(more)
            more = .invalid
        }
        defer { if more != .invalid { UIApplication.shared.endBackgroundTask(more) } }
        #endif
        let now = Self.nowMs, tz = Self.tz
        let showing = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { reload() }
            }
        }
        do {
            _ = try await Task.detached { try feed.run(nowMs: now, tzMin: tz) }.value
        } catch {
            NSLog("Ting: the look stopped: %@", "\(error)")
            lookProblem = error.localizedDescription
        }
        showing.cancel()
        running = false
        reload()
    }

    // MARK: Sources and sites

    func setSource(_ id: String, on: Bool) {
        try? feed?.setSource(id: id, on: on)
        reload()
    }

    /// Finds a site's feed (or watches the page). Its pieces come with the next look, started here.
    func addSite(_ address: String) async -> Result<Site, Error> {
        guard let feed else { return .failure(TingError("Ting isn’t ready yet.")) }
        var url = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !url.contains("://") { url = "https://" + url }
        let u = url
        do {
            let site = try await Task.detached { try feed.addSite(url: u) }.value
            reload()
            Task { await run() }
            return .success(site)
        } catch { return .failure(error) }
    }

    func removeSite(_ site: Site) {
        signOut(site)
        try? feed?.removeSite(id: site.id)
        reload()
    }

    /// After the sign-in sheet: the site's cookies into the Keychain, then the core asks for them.
    func signedIn(_ site: Site, cookies: [HTTPCookie]) -> Bool {
        guard CookieJar.shared.save(cookies, for: site.id) else { return false }
        try? feed?.setLogin(id: site.id, login: true)
        reload()
        Task { await run() }
        return true
    }

    func signOut(_ site: Site) {
        CookieJar.shared.remove(site.id)
        if site.login { try? feed?.setLogin(id: site.id, login: false) }
        SignInCookies.clear(for: site)
        reload()
    }

    func site(_ id: String) -> Site? { sites.first { $0.id == id } }

    // MARK: Pieces

    func dismiss(_ item: OpinionItemView) {
        try? feed?.dismiss(key: item.key)
        reload()
    }

    /// In the library already: as filed, else by its DOI or its address.
    func libraryID(_ item: OpinionItemView) -> String? {
        guard let lib else { return nil }
        if let id = item.inLibrary, lib.paper(id: id) != nil { return id }
        if !item.doi.isEmpty, let p = lib.findByDoi(doi: item.doi) { return p.id }
        if !item.link.isEmpty, let p = lib.findByUrl(url: item.link) { return p.id }
        return nil
    }

    /// The piece in the library, ready to read: added the first time (by its DOI through the core,
    /// else its page made into a reading view), then filed with its source's tag. Its id, or nil
    /// (the reason is in `problem`).
    func prepare(_ item: OpinionItemView) async -> String? {
        guard let lib, let feed, !opening.contains(item.key) else { return nil }
        if let id = libraryID(item), lib.paper(id: id)?.hasEpub == true { return id }
        opening.insert(item.key)
        problem[item.key] = nil
        defer { opening.remove(item.key) }
        var id: String?
        do {
            if feed.itemMeta(key: item.key) != nil {
                let doi = item.doi
                let added = try await Task.detached { try lib.addFromInput(input: doi, progress: nil) }.value
                id = added.paper.id
                // no open full text for the DOI: the piece's page is its reading view
                if !added.paper.hasEpub, !item.link.isEmpty, let page = try? await WebArticle.read(item.link, cookie: cookie(item)),
                   let book = await WebArticle.epub(page) {
                    let pid = added.paper.id
                    _ = try? await Task.detached { try lib.addMissingFiles(id: pid, pdf: nil, epub: book.epub, fulltext: book.text) }.value
                }
            } else {
                id = try await addWebPage(item, lib: lib)
            }
        } catch {
            problem[item.key] = error.localizedDescription
        }
        guard let id else { return nil }
        let key = item.key
        try? await Task.detached { try feed.filed(key: key, id: id) }.value
        reload()
        if lib.paper(id: id)?.hasEpub != true { problem[item.key] = "Too little text on the page for a reading view. Open it in your browser." }
        return id
    }

    private func addWebPage(_ item: OpinionItemView, lib: Library) async throws -> String {
        guard !item.link.isEmpty else { throw TingError("This piece has no address.") }
        let page = try await WebArticle.read(item.link, cookie: cookie(item))
        if !page.scholarlyId.isEmpty {
            let sid = page.scholarlyId
            return try await Task.detached { try lib.addFromInput(input: sid, progress: nil) }.value.paper.id
        }
        if let p = lib.findByUrl(url: page.url), p.hasEpub { return p.id }
        var meta = page.meta
        if meta.title.isEmpty { meta.title = item.title }
        if meta.authors.isEmpty { meta.authors = item.authors }
        if meta.journal.isEmpty { meta.journal = item.source }
        let book = await WebArticle.epub(page)
        let m = meta
        if let existing = lib.findByUrl(url: page.url) {
            let eid = existing.id
            if let book { _ = try await Task.detached { try lib.addMissingFiles(id: eid, pdf: nil, epub: book.epub, fulltext: book.text) }.value }
            return eid
        }
        return try await Task.detached { try lib.addPaper(meta: m, pdf: nil, epub: book?.epub, fulltext: book?.text) }.value.id
    }

    /// A signed-in site's piece is fetched with its cookies.
    private func cookie(_ item: OpinionItemView) -> String? {
        guard item.subscription, let u = URL(string: item.link) else { return nil }
        return CookieJar.shared.header(forURL: u)
    }

    func item(_ key: String) -> OpinionItemView? { view?.items.first { $0.key == key } }
}

struct TingError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

extension OpinionItemView: @retroactive Identifiable {
    public var id: String { key }
}

extension OpinionSourceView: @retroactive Identifiable {}
extension Site: @retroactive Identifiable {}
