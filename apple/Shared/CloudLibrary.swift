import Foundation

/// The library in iCloud Drive, as Lunta keeps its own (Lunta's CloudLibrary.swift and
/// CloudOpsWatcher.swift): files not yet on this device are asked for before they are read (a
/// "dataless" file blocks when read), and other devices' change logs are fetched as soon as iCloud
/// announces them.
enum CloudLibrary {
    // MARK: Moving a local library into iCloud (once)

    /// True when the folder holds anything of the owner's: any file but hidden ones (sync
    /// bookkeeping). The change logs alone don't tell: a library where only sources were chosen or
    /// pieces dismissed has just ting.json. One that can't be listed counts, so the move is tried.
    static func hasFiles(_ lib: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: lib.path) else { return false }
        var unreadable = false
        guard let e = fm.enumerator(at: lib, includingPropertiesForKeys: [.isDirectoryKey], options: [],
                                    errorHandler: { _, _ in unreadable = true; return true }) else { return true }
        for case let u as URL in e where !u.lastPathComponent.hasPrefix(".") {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true { return true }
        }
        return unreadable
    }

    /// Moves the local library into iCloud if this device has one. Blocks: off the main thread.
    static func moveIfNeeded(from local: URL, to cloud: URL, backup: URL, report: (String) -> Void = { _ in }) {
        guard hasFiles(local) else { return }
        report("Moving your library into iCloud…")
        moveLocalLibrary(from: local, to: cloud, backup: backup)
    }

    /// Moves the library this device kept locally into iCloud: every file is copied (into a
    /// temporary name, then into place), and checked against the original; change logs that are
    /// in both are joined line by line; any other file iCloud already has in another version keeps
    /// iCloud's, the local one is kept in `backup`. Only when every file is safely across is the
    /// local folder removed; otherwise it stays, and the next start tries again (what is across
    /// already is then the same and skipped). Blocks: off the main thread.
    static func moveLocalLibrary(from local: URL, to cloud: URL, backup: URL) {
        let fm = FileManager.default
        var all = true
        // a folder that can't be listed: its files aren't across, so the local library must stay
        guard let e = fm.enumerator(at: local, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey], options: [],
                                    errorHandler: { u, error in
            NSLog("Ting: %@ couldn't be read for the move into iCloud: %@", u.lastPathComponent, "\(error)")
            all = false
            return true
        }) else { return }
        var backedUp = 0
        let base = local.resolvingSymlinksInPath().path
        for case let u as URL in e {
            guard let kind = try? u.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey]) else { all = false; continue }
            if kind.isDirectory == true { continue }
            guard kind.isRegularFile == true else { all = false; continue }
            var rel = u.resolvingSymlinksInPath().path
            guard rel.hasPrefix(base) else { all = false; continue }
            rel.removeFirst(base.count)
            while rel.hasPrefix("/") { rel.removeFirst() }
            if rel.isEmpty || (rel as NSString).lastPathComponent.hasPrefix(".") { continue }   // sync bookkeeping
            let dst = cloud.appendingPathComponent(rel)
            do {
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                let placeholder = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).icloud")
                let there = fm.fileExists(atPath: dst.path) || fm.fileExists(atPath: placeholder.path)
                if !there {
                    let tmp = dst.deletingLastPathComponent().appendingPathComponent(".ting-move-\(UUID().uuidString)")
                    try fm.copyItem(at: u, to: tmp)
                    try fm.moveItem(at: tmp, to: dst)
                    guard fm.contentsEqual(atPath: u.path, andPath: dst.path) else { all = false; continue }
                    continue
                }
                // the same file in iCloud already (an earlier, interrupted move)
                if isDownloadedNow(dst), fm.contentsEqual(atPath: u.path, andPath: dst.path) { continue }
                if dst.pathExtension == "jsonl", rel.hasPrefix("ops/") {
                    guard isDownloadedNow(dst) || downloadBlocking(dst) else { all = false; continue }
                    let have = try String(contentsOf: dst, encoding: .utf8)
                    let add = try String(contentsOf: u, encoding: .utf8)
                    let seen = Set(have.split(separator: "\n", omittingEmptySubsequences: true))
                    let missing = add.split(separator: "\n", omittingEmptySubsequences: true).filter { !seen.contains($0) }
                    if !missing.isEmpty {
                        var joined = have
                        if !joined.isEmpty, !joined.hasSuffix("\n") { joined += "\n" }
                        joined += missing.joined(separator: "\n") + "\n"
                        try joined.write(to: dst, atomically: true, encoding: .utf8)
                    }
                    continue
                }
                // iCloud's version stays; this device's is kept aside
                let keep = backup.appendingPathComponent(rel)
                try fm.createDirectory(at: keep.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: keep.path) { try fm.removeItem(at: keep) }
                try fm.copyItem(at: u, to: keep)
                backedUp += 1
            } catch {
                NSLog("Ting: moving %@ into iCloud: %@", rel, "\(error)")
                all = false
            }
        }
        if all {
            do { try fm.removeItem(at: local) } catch { NSLog("Ting: the local library stays: %@", "\(error)") }
            NSLog("Ting: the library moved into iCloud (%d local versions kept aside)", backedUp)
        } else {
            NSLog("Ting: not every file moved into iCloud: the local library stays, to try again")
        }
    }

    private static func isDownloadedNow(_ u: URL) -> Bool { isDownloaded(u) }

    private static func downloadBlocking(_ url: URL) -> Bool {
        startDownload(url)
        var err: NSError?
        var ok = false
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &err) { u in
            ok = FileManager.default.isReadableFile(atPath: u.path)
        }
        return ok && err == nil
    }

    // MARK: Downloads

    /// Waits until the library's change logs are on this device (they are what lists the pieces).
    static func prepareLogs(_ lib: URL, report: @escaping @Sendable (String) -> Void) async {
        let fm = FileManager.default
        let ops = lib.appendingPathComponent("ops")
        try? fm.createDirectory(at: ops, withIntermediateDirectories: true)
        startDownload(lib.appendingPathComponent("ting.json"))
        var waited = 0.0
        while true {
            let names = (try? fm.contentsOfDirectory(atPath: ops.path)) ?? []
            let logs = names.filter { $0.hasSuffix(".jsonl") || $0.hasSuffix(".jsonl.icloud") }
                .map { $0.hasSuffix(".icloud") ? realURL(forPlaceholder: ops.appendingPathComponent($0).path) : ops.appendingPathComponent($0) }
            if logs.isEmpty {
                if waited > 10 { return }   // nothing in iCloud yet (a new library): open empty
                report("Looking for your library in iCloud…")
            } else {
                let missing = logs.filter { !isDownloaded($0) }
                if missing.isEmpty || waited > 60 { break }
                missing.forEach(startDownload)
                report("Getting your library from iCloud… (\(logs.count - missing.count) of \(logs.count))")
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
            waited += 0.5
        }
        // ting.json (the feed's settings and pieces), briefly
        let feed = lib.appendingPathComponent("ting.json")
        if fm.fileExists(atPath: feed.path) || fm.fileExists(atPath: lib.appendingPathComponent(".ting.json.icloud").path) {
            _ = await download(feed, timeout: 10)
        }
    }

    /// The real file behind an iCloud placeholder path (".name.icloud" → "name").
    static func realURL(forPlaceholder path: String) -> URL {
        let u = URL(fileURLWithPath: path)
        var name = u.lastPathComponent
        if name.hasPrefix(".") { name.removeFirst() }
        if name.hasSuffix(".icloud") { name.removeLast(".icloud".count) }
        return u.deletingLastPathComponent().appendingPathComponent(name)
    }

    /// True when the file's contents are on this device (or it isn't in iCloud).
    static func isDownloaded(_ url: URL) -> Bool {
        var u = URL(fileURLWithPath: url.path)
        u.removeAllCachedResourceValues()
        guard FileManager.default.fileExists(atPath: u.path) else { return false }
        guard let v = try? u.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              v.isUbiquitousItem == true else { return true }
        return v.ubiquitousItemDownloadingStatus == .current || v.ubiquitousItemDownloadingStatus == .downloaded
    }

    /// True when the file is here and is iCloud's newest version (or isn't in iCloud).
    static func isCurrent(_ url: URL) -> Bool {
        var u = URL(fileURLWithPath: url.path)
        u.removeAllCachedResourceValues()
        guard FileManager.default.fileExists(atPath: u.path) else { return false }
        guard let v = try? u.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              v.isUbiquitousItem == true else { return true }
        return v.ubiquitousItemDownloadingStatus == .current
    }

    /// A local copy that iCloud says is older than the one in iCloud.
    static func isStale(_ url: URL) -> Bool {
        var u = URL(fileURLWithPath: url.path)
        u.removeAllCachedResourceValues()
        guard let v = try? u.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              v.isUbiquitousItem == true else { return false }
        return v.ubiquitousItemDownloadingStatus == .downloaded
    }

    /// Fetches the newest version of a file that is already here, waiting at most `timeout`.
    @discardableResult
    static func freshen(_ url: URL, timeout: TimeInterval = 8) async -> Bool {
        guard isStale(url) else { return false }
        startDownload(url)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !isStale(url) { return true }
        }
        return false
    }

    static func startDownload(_ url: URL) {
        try? FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: url.path))
    }

    /// Asks iCloud for the file and waits until it is on this device.
    static func download(_ url: URL, timeout: TimeInterval = 180) async -> Bool {
        if isDownloaded(url) { return true }
        startDownload(url)
        let path = url.path
        let coordinated = Task.detached(priority: .userInitiated) { () -> Bool in
            var err: NSError?
            var ok = false
            NSFileCoordinator().coordinate(readingItemAt: URL(fileURLWithPath: path), options: [], error: &err) { u in
                ok = FileManager.default.isReadableFile(atPath: u.path)
            }
            return ok && err == nil
        }
        let deadline = Date().addingTimeInterval(timeout)
        let done = Flag()
        Task { if await coordinated.value { done.set() } }
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if done.isSet || isDownloaded(url) { return true }
        }
        return false
    }

    /// A piece's file on this device before it is read: downloaded from iCloud (and, for a reading
    /// view another device remade, its newest version, briefly). False if it couldn't be.
    static func ensureLocal(_ path: String) async -> Bool {
        guard Storage.inCloud else { return true }
        let u = URL(fileURLWithPath: path)
        let placeholder = u.deletingLastPathComponent().appendingPathComponent(".\(u.lastPathComponent).icloud")
        guard FileManager.default.fileExists(atPath: u.path) || FileManager.default.fileExists(atPath: placeholder.path) else { return true }
        guard await download(u) else { return false }
        await freshen(u)
        return true
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Hears about changes to the library's change logs (ops/*.jsonl) and ting.json in iCloud as they
/// happen, from either device, and fetches them at once (iOS is slow to replace a file it has).
@MainActor
final class CloudOpsWatcher {
    private let query = NSMetadataQuery()
    private var observers: [NSObjectProtocol] = []
    private var pending: DispatchWorkItem?
    private var lastVersions: [String: Date] = [:]
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE '*.jsonl' OR %K == 'ting.json'", NSMetadataItemFSNameKey, NSMetadataItemFSNameKey)
        query.notificationBatchingInterval = 0.5
        let nc = NotificationCenter.default
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(nc.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            })
        }
        query.start()
    }

    deinit {
        query.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func look() {
        query.disableUpdates()
        defer { query.enableUpdates() }
        var changed = false
        for case let item as NSMetadataItem in query.results {
            guard let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  path.contains("/ops/") || path.hasSuffix("/ting.json") else { continue }
            let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String
            if status != NSMetadataUbiquitousItemDownloadingStatusCurrent {
                CloudLibrary.startDownload(URL(fileURLWithPath: path))
                continue
            }
            let date = item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date ?? .distantPast
            if lastVersions[path] != date { lastVersions[path] = date; changed = true }
        }
        guard changed else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
}
