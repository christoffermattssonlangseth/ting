import Foundation
import LuntaCore
import LuntaReaderKit
#if os(iOS)
import UIKit
#else
import IOKit
#endif

// The reading view's store (ReaderStore, LuntaReaderKit) for Ting, kept as Lunta keeps it so a piece
// sent to Lunta later keeps its highlights, place and summary:
// - highlights and notes: the library's annotations (the Rust core's op log), as Lunta's
//   LibraryReaderStore saves them (location "epub", or "summary" in the Summary card);
// - reading places: positions/<device>.json in the library folder (Lunta's ReadingPositions);
// - the Summary card: summary.json in the paper's folder (Lunta's SummaryStore).

@MainActor
final class TingReaderStore: ReaderStore {
    let lib: Library
    private let root: URL

    private static var made: (lib: Library, store: TingReaderStore)?

    /// The store for the library (one per library); also where Highlight Sentence saves.
    static func store(for lib: Library) -> TingReaderStore {
        if let m = made, m.lib === lib { return m.store }
        let s = TingReaderStore(lib)
        made = (lib, s)
        NowPlaying.shared.store = s
        return s
    }

    private init(_ lib: Library) {
        self.lib = lib
        root = Storage.libraryURL()
    }

    func paperInfo(_ paperID: String) -> ReaderPaperInfo? {
        guard let p = lib.paper(id: paperID) else { return nil }
        // no abstract: a piece's is the feed's teaser, and its summary is made from the piece itself
        return ReaderPaperInfo(title: p.meta.title, abstract: "", keptFromAI: p.keepFromAi)
    }

    // MARK: Reading place

    func readingPlace(_ paperID: String) async -> ReaderPlace? {
        guard let found = await ReadingPlaces.shared.find(paperID, root: root) else { return nil }
        return ReaderPlace(offset: found.spot.offset, savedAt: found.spot.at, device: found.spot.device, savedOn: found.savedOn)
    }

    func restoredReadingPlace(_ paperID: String, _ place: ReaderPlace) {
        ReadingPlaces.shared.restored(paperID, at: place.savedAt)
    }

    func saveReadingPlace(_ paperID: String, offset: Int, force: Bool, wait: Bool) {
        ReadingPlaces.shared.save(paperID, offset: offset, root: root, force: force, wait: wait)
    }

    func whenReadingPlacesWritten(_ done: @escaping @MainActor () -> Void) {
        ReadingPlaces.whenWritten(done)
    }

    // MARK: Summary card (summary.json beside the paper's EPUB, as Lunta's SummaryStore)

    private func summaryURL(_ id: String) -> URL {
        URL(fileURLWithPath: lib.expectedFilePath(id: id, kind: .epub)).deletingLastPathComponent().appendingPathComponent("summary.json")
    }

    func savedSummary(_ paperID: String) async -> PaperSummary? {
        let u = summaryURL(paperID)
        // in iCloud: fetched first, briefly (a dataless file blocks when read)
        if Storage.inCloud, FileManager.default.fileExists(atPath: u.path) || FileManager.default.fileExists(atPath: u.deletingLastPathComponent().appendingPathComponent(".summary.json.icloud").path) {
            guard await CloudLibrary.download(u, timeout: 6) else { return nil }
        }
        return await Task.detached(priority: .utility) {
            guard let d = try? Data(contentsOf: u) else { return nil }
            return PaperSummary.decode(d)
        }.value
    }

    func saveSummary(_ summary: PaperSummary, for paperID: String) {
        let u = summaryURL(paperID)
        guard let d = summary.encoded() else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: u, options: .atomic)
        }
    }

    /// A summary of the whole piece written in Lunta (an explanation that quotes no passage).
    func hasWholePaperSummary(_ paperID: String) -> Bool {
        lib.annotations(paper: paperID).contains { $0.kind == .explanation && $0.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var keptFromAIMessage: String { keptFromAiMessage() }

    // MARK: Highlights

    func annotations(_ paperID: String) -> [Annotation] { lib.annotations(paper: paperID) }

    func highlights(_ paperID: String) -> [ReaderHighlight] {
        annotations(paperID)
            .filter { !($0.kind == .figureMark || $0.location == "figure") && !$0.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(\.readerHighlight)
    }

    func addHighlight(_ paperID: String, _ selection: PageSelection, color: HighlightColor, note: String) -> ReaderHighlight? {
        let hasNote = !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let a = Annotation(id: "", paperId: paperID, kind: hasNote ? .note : .highlight, color: color.rawValue,
                           location: selection.location, position: String(selection.start), quote: selection.quote,
                           prefix: selection.prefix, suffix: selection.suffix, note: note, created: 0, modified: 0,
                           spans: selection.spans ?? "")
        do { return try lib.saveAnnotation(a: a).readerHighlight } catch {
            NSLog("Ting: highlight not saved: %@", "\(error)")
            return nil
        }
    }

    func removeHighlight(_ paperID: String, id: String) {
        try? lib.deleteAnnotation(paper: paperID, id: id)
    }

    func annotation(_ paperID: String, id: String) -> Annotation? {
        annotations(paperID).first { $0.id == id }
    }

    /// Saves a highlight as it is (a new one, or one put back with its id): a note if it has one.
    @discardableResult
    func save(_ a: Annotation) -> Annotation? {
        var a = a
        if a.kind == .highlight || a.kind == .note {
            a.kind = a.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .highlight : .note
        }
        do { return try lib.saveAnnotation(a: a) } catch {
            NSLog("Ting: highlight not saved: %@", "\(error)")
            return nil
        }
    }

    /// A highlight's colour changed (kept as Lunta keeps it: the same annotation, saved again).
    func recolor(_ paperID: String, id: String, to color: HighlightColor) {
        guard var a = annotations(paperID).first(where: { $0.id == id }) else { return }
        a.color = color.rawValue
        _ = try? lib.saveAnnotation(a: a)
    }

    // MARK: Read aloud

    func highlightHeard(_ paperID: String, paragraph: String, heard: String, fraction: Double) async -> String? {
        let lib = self.lib
        do {
            let a = try await Task.detached { try lib.highlightHeard(paper: paperID, paragraph: paragraph, heard: heard, fraction: fraction) }.value
            return a.quote.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        } catch {
            NSLog("Ting: Highlight Sentence: %@", "\(error)")
            return nil
        }
    }
}

extension Annotation {
    /// As the reading view draws it (Lunta's Annotation.readerHighlight).
    var readerHighlight: ReaderHighlight {
        let inSummary = location == PageSelection.summarySpace
        return ReaderHighlight(id: id, color: color, quote: quote, prefix: prefix, suffix: suffix, note: note,
                               start: location == "epub" || inSummary ? Int(position) ?? 0 : 0,
                               inSummary: inSummary, isExplanation: kind == .explanation)
    }
}

// MARK: - Reading places (Lunta's ReadingPositions: positions/<device>.json)

/// One paper's place as each device writes it (Lunta's ReadingSpot: the same keys, so Lunta reads
/// Ting's files and the other way round; the PDF's page fields are kept as they were).
struct ReadingSpot: Codable, Equatable {
    var offset: Int
    var at: Date
    var device: String
    var model: String? = nil
    var page: Int? = nil
    var pageAt: Date? = nil
    var pageY: Double? = nil
}

struct FoundSpot {
    var spot: ReadingSpot
    var mine: Bool
    var ofKind: Int

    /// "your Mac", "your other iPhone"; nil when saved on this device.
    @MainActor var savedOn: String? {
        guard !mine else { return nil }
        let kind = spot.device
        let same = kind == ReadingPlaces.deviceLabel
        guard ofKind > 1 || same else { return "your \(kind)" }
        // two of a kind told apart by their models (Lunta's whereSaved): "your MacBook Air"
        if let m = spot.model, !m.isEmpty, m != ReadingPlaces.deviceModel { return "your \(m)" }
        return same ? "your other \(kind)" : "one of your \(kind)s"
    }
}

@MainActor
final class ReadingPlaces {
    static let shared = ReadingPlaces()
    private var mine: [String: ReadingSpot]?
    private var root: URL?
    private var restoredAt: [String: Date] = [:]
    private nonisolated static let writer = DispatchQueue(label: "ting.positions", qos: .utility)

    #if os(macOS)
    static let deviceLabel = "Mac"
    #else
    static let deviceLabel = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    #endif

    /// This device's model, for telling two of a kind apart (`ReadingSpot.model`), as Lunta records it.
    static let deviceModel: String? = DeviceModel.name

    private func folder(_ root: URL) -> URL { root.appendingPathComponent("positions", isDirectory: true) }
    private var ownName: String { "\(Storage.deviceID).json" }

    private func own(_ root: URL) -> [String: ReadingSpot] {
        if mine == nil || self.root != root { mine = Self.read(folder(root).appendingPathComponent(ownName)); self.root = root }
        return mine ?? [:]
    }

    /// Small moves are skipped unless `force` (closing the piece, leaving the app).
    func save(_ paper: String, offset: Int, root: URL, force: Bool, wait: Bool) {
        var all = own(root)
        let since = restoredAt[paper] ?? .distantPast
        if !force, let old = all[paper], abs(old.offset - offset) < 40, old.at >= since { return }
        if let old = all[paper], old.offset == offset, old.at >= since, Date().timeIntervalSince(old.at) < 2 { return }
        var spot = all[paper] ?? ReadingSpot(offset: offset, at: Date(), device: Self.deviceLabel)
        spot.offset = offset
        spot.at = Date()
        spot.device = Self.deviceLabel
        spot.model = Self.deviceModel
        all[paper] = spot
        mine = all
        let dir = folder(root), name = ownName
        let data = try? JSONEncoder().encode(all)
        let write: @Sendable () -> Void = {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data?.write(to: dir.appendingPathComponent(name), options: .atomic)
        }
        if wait { Self.writer.sync(execute: write) } else { Self.writer.async(execute: write) }
    }

    static func whenWritten(_ done: @escaping @MainActor () -> Void) {
        writer.async { DispatchQueue.main.async { MainActor.assumeIsolated { done() } } }
    }

    func restored(_ paper: String, at: Date) { restoredAt[paper] = at }

    /// The newest reading-view place from any device.
    func find(_ paper: String, root: URL) async -> FoundSpot? {
        let dir = folder(root), ownName = self.ownName
        let (best, bestMine, kinds) = await Task.detached(priority: .userInitiated) { () -> (ReadingSpot?, Bool, [String: Int]) in
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            // other devices' files: iCloud placeholders, or local copies older than iCloud's (the
            // other device read further): asked for at once and waited for together, briefly
            let urls = Set(files.compactMap { f -> URL? in
                let u = f.pathExtension == "icloud" && f.lastPathComponent.hasPrefix(".") ? CloudLibrary.realURL(forPlaceholder: f.path) : f
                return u.pathExtension == "json" ? u : nil
            }).sorted { $0.path < $1.path }
            let others = urls.filter { $0.lastPathComponent != ownName }
            others.forEach(CloudLibrary.startDownload)
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline, others.contains(where: { !CloudLibrary.isCurrent($0) }) {
                try? await Task.sleep(for: .milliseconds(150))
            }
            var best: ReadingSpot?, bestMine = false, kinds: [String: Int] = [:]
            for u in urls where CloudLibrary.isDownloaded(u) {     // (a dataless file would block the read)
                let all = Self.read(u)
                let mine = u.lastPathComponent == ownName
                if !mine, let kind = all.values.max(by: { $0.at < $1.at })?.device { kinds[kind, default: 0] += 1 }
                if let s = all[paper], s.at > .distantPast, s.at > (best?.at ?? .distantPast) { (best, bestMine) = (s, mine) }
            }
            return (best, bestMine, kinds)
        }.value
        let allKinds = kinds.merging([Self.deviceLabel: 1]) { $0 + $1 }
        if let m = own(root)[paper], m.at > .distantPast, m.at > (best?.at ?? .distantPast) {
            return FoundSpot(spot: m, mine: true, ofKind: allKinds[m.device] ?? 1)
        }
        guard let best else { return nil }
        return FoundSpot(spot: best, mine: bestMine, ofKind: allKinds[best.device] ?? 1)
    }

    /// When each piece was last read, on any device (from the places' files that are here).
    nonisolated static func lastRead(_ root: URL) -> [String: Date] {
        let dir = root.appendingPathComponent("positions", isDirectory: true)
        var out: [String: Date] = [:]
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            guard f.pathExtension == "json" else {
                if f.pathExtension == "icloud" { CloudLibrary.startDownload(CloudLibrary.realURL(forPlaceholder: f.path)) }
                continue
            }
            guard CloudLibrary.isDownloaded(f) else { CloudLibrary.startDownload(f); continue }   // (a dataless file would block)
            for (paper, spot) in read(f) where spot.at > out[paper] ?? .distantPast { out[paper] = spot.at }
        }
        return out
    }

    nonisolated static func read(_ url: URL) -> [String: ReadingSpot] {
        guard let d = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: ReadingSpot].self, from: d)) ?? [:]
    }
}

/// This device's model as people know it, without the name its owner gave it (Lunta's DeviceModel,
/// ReadingSpot.swift): "MacBook Pro" from the Mac's product name ("MacBook Pro (14-inch, 2021)", in
/// the I/O registry on Apple silicon) or else its model identifier ("MacBookPro18,3"). Nil where
/// neither says (an iPhone's or iPad's would take a table of every model, as in Lunta): two devices
/// of one kind are then "your other iPhone".
enum DeviceModel {
    static var name: String? {
        #if os(macOS)
        if let product = productName, let n = name(forProduct: product) { return n }
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 else { return nil }
        let id = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name(forIdentifier: id)
        #else
        return nil
        #endif
    }

    #if os(macOS)
    private static var productName: String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Data else { return nil }
        return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
    }
    #endif

    /// "MacBook Pro (14-inch, 2021)" → "MacBook Pro"; nil for what isn't a Mac's.
    static func name(forProduct product: String) -> String? {
        let family = product.split(separator: "(", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard family.hasPrefix("Mac") || family.hasPrefix("iMac"), family.count <= 24 else { return nil }
        return family
    }

    /// "MacBookAir10,1" → "MacBook Air"; nil for "Mac14,2" and what isn't a Mac's.
    static func name(forIdentifier id: String) -> String? {
        let names = [("MacBookPro", "MacBook Pro"), ("MacBookAir", "MacBook Air"), ("MacBook", "MacBook"),
                     ("iMacPro", "iMac Pro"), ("iMac", "iMac"), ("Macmini", "Mac mini"), ("MacPro", "Mac Pro")]
        guard let n = names.first(where: { id.hasPrefix($0.0) }) else { return nil }
        let rest = id.dropFirst(n.0.count)
        return rest.first.map { $0.isNumber } ?? false ? n.1 : nil
    }
}
