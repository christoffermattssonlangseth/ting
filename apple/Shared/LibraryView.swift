import SwiftUI
import LuntaCore
import LuntaReaderKit

/// What the Library shows, read off the main thread.
@MainActor
final class LibraryModel: ObservableObject {
    struct Notes: Identifiable, Sendable {
        let paper: Paper
        let list: [Annotation]
        var id: String { paper.id }
    }
    struct Found: Identifiable, Sendable {
        let paper: Paper
        let snippet: String
        var id: String { paper.id }
    }

    @Published private(set) var loaded = false
    @Published private(set) var later: [Paper] = []
    @Published private(set) var opened: [Paper] = []
    @Published private(set) var lastRead: [String: Date] = [:]
    @Published private(set) var notes: [Notes] = []
    @Published private(set) var found: [Found] = []

    func load(_ query: String) async {
        guard let lib = FeedCenter.shared.lib else { return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = await Task.detached(priority: .userInitiated) {
            let root = Storage.libraryURL()
            let all = lib.papers(filter: PaperFilter(collection: nil, tag: nil, starredOnly: false, unreadOnly: false), sort: .added)
                .filter(\.hasEpub)
            let times = ReadingPlaces.lastRead(root)
            func when(_ p: Paper) -> Date { times[p.id] ?? Date(timeIntervalSince1970: Double(p.added) / 1000) }
            let later = all.filter(\.mustRead)
            // Later is for reading without a network: on this device too, if another one saved it
            if Storage.inCloud {
                for p in later {
                    let u = URL(fileURLWithPath: lib.expectedFilePath(id: p.id, kind: .epub))
                    if !CloudLibrary.isDownloaded(u) { CloudLibrary.startDownload(u) }
                }
            }
            let opened = all.filter(\.read).sorted { when($0) > when($1) }
            // the pieces' highlights and notes, the piece with the newest first
            let marks = lib.findAnnotations(filter: AnnotationFilter(paper: nil, color: nil, tag: nil, collection: nil, query: q.isEmpty ? nil : q))
                .filter { ($0.kind == .highlight || $0.kind == .note) && !$0.quote.isEmpty }
            let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var order: [String] = [], grouped: [String: [Annotation]] = [:]
            for a in marks where byID[a.paperId] != nil {
                if grouped[a.paperId] == nil { order.append(a.paperId) }
                grouped[a.paperId, default: []].append(a)
            }
            let notes = order.map { id in
                Notes(paper: byID[id]!, list: grouped[id]!.sorted { (Int($0.position) ?? 0) < (Int($1.position) ?? 0) })
            }
            let hits = q.isEmpty ? [] : (try? lib.search(query: q, limit: 60)) ?? []
            let found = hits.filter(\.paper.hasEpub).map { Found(paper: $0.paper, snippet: Self.plain($0.snippet)) }
            return (later, opened, times, notes, found)
        }.value
        guard !Task.isCancelled else { return }
        (later, opened, lastRead, notes, found) = r
        loaded = true
    }

    /// The search marks its matches with brackets.
    private nonisolated static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// The pieces you keep: Later, the ones you opened (latest first, to go on with), and every highlight
/// and note. The feed drops a piece after ten days; here it stays until you remove it.
struct LibraryView: View {
    enum Shelf: String, CaseIterable, Identifiable {
        case later = "Later", opened = "Opened", highlights = "Highlights"
        var id: String { rawValue }
    }

    /// A piece to read (its paper id).
    var read: (String) -> Void
    @ObservedObject private var center = FeedCenter.shared
    @StateObject private var model = LibraryModel()
    @AppStorage("libraryShelf") private var shelf = Shelf.later
    @State private var query = ""
    /// Just removed: Undo.
    @State private var removed: Paper?

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        List {
            if searching { results } else {
                Section {
                    Picker("Show", selection: $shelf) {
                        ForEach(Shelf.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                .listRowBackground(Color.clear)
                switch shelf {
                case .later: pieces(model.later, empty: "Nothing for later", "Swipe a piece in the feed to the right, or tap its bookmark. It is fetched at once, so you can read it without a network.")
                case .opened: pieces(model.opened, empty: "Nothing opened yet", "Pieces you open are kept here, the latest first, also after the feed has dropped them.")
                case .highlights:
                    if model.notes.isEmpty { nothing("No highlights yet", "Select text in a piece and choose Highlight or Add Note.") } else { marks }
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .navigationTitle("Library")
        .searchable(text: $query, prompt: "Pieces, highlights and notes")
        .task(id: "\(center.libraryChanges) \(center.lib == nil) \(query)") {
            if searching { try? await Task.sleep(for: .milliseconds(250)) }   // still typing
            if !Task.isCancelled { await model.load(query) }
        }
        .onAppear { Task { await model.load(query) } }   // back from a piece: read or marked meanwhile
        .safeAreaInset(edge: .bottom) {
            if let p = removed {
                HStack {
                    Text("Removed “\(p.meta.title)”").lineLimit(1)
                    Spacer()
                    Button("Undo") { center.putBack(p.id); removed = nil }.fontWeight(.semibold)
                }
                .font(.callout).padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.horizontal, 12).padding(.bottom, 8)
                .task(id: p.id) {
                    try? await Task.sleep(for: .seconds(8))
                    if !Task.isCancelled { removed = nil }
                }
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        if model.found.isEmpty, model.notes.isEmpty { nothing("Nothing found", "Searches the pieces you keep, their highlights and your notes.") }
        if !model.found.isEmpty {
            Section("Pieces") { ForEach(model.found) { f in row(f.paper, detail: f.snippet) } }
        }
        marks
    }

    @ViewBuilder
    private func pieces(_ list: [Paper], empty: String, _ hint: String) -> some View {
        if list.isEmpty { nothing(empty, hint) } else {
            Section { ForEach(list, id: \.id) { p in row(p, detail: "") } }
        }
    }

    @ViewBuilder
    private func nothing(_ title: String, _ hint: String) -> some View {
        if model.loaded {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(hint).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private func row(_ p: Paper, detail: String) -> some View {
        Button { read(p.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(p.tags.first ?? p.meta.journal).font(.caption.weight(.semibold)).foregroundStyle(Color.ting)
                    if let d = model.lastRead[p.id] {
                        Text("Read \(d.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                    }
                    if p.mustRead { Image(systemName: "bookmark.fill").font(.caption2).foregroundStyle(Color.ting).accessibilityLabel("In Later") }
                    if p.annotationCount > 0 {
                        Label("\(p.annotationCount)", systemImage: "highlighter").font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel("\(p.annotationCount) highlights")
                    }
                }
                .lineLimit(1)
                Text(p.meta.title).font(.headline).lineLimit(3)
                if !p.meta.authors.isEmpty {
                    Text(p.meta.authors.prefix(3).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading) { laterButton(p).tint(.ting) }
        .swipeActions(allowsFullSwipe: false) { Button("Remove", systemImage: "trash", role: .destructive) { remove(p) } }
        .contextMenu {
            laterButton(p)
            if let url = URL(string: p.meta.url), !p.meta.url.isEmpty {
                Link(destination: url) { Label("Open in Browser", systemImage: "safari") }
                ShareLink(item: url, subject: Text(p.meta.title))
            }
            Divider()
            Button("Remove from Library", systemImage: "trash", role: .destructive) { remove(p) }
        }
    }

    private func laterButton(_ p: Paper) -> some View {
        Button(p.mustRead ? "Remove from Later" : "Read Later", systemImage: p.mustRead ? "bookmark.slash" : "bookmark") {
            center.setLater(p.id, !p.mustRead)
        }
    }

    private func remove(_ p: Paper) {
        center.removePiece(p.id)
        removed = p
    }

    /// Every highlight and note, by piece; one tapped opens the piece at it.
    private var marks: some View {
        ForEach(model.notes) { n in
            Section(n.paper.meta.title) {
                ForEach(n.list, id: \.id) { a in
                    Button {
                        center.reveal(a.id, in: a.paperId)
                        read(a.paperId)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill((HighlightColor(rawValue: a.color) ?? .yellow).color)
                                .frame(width: 4)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(a.quote).font(.callout).lineLimit(5)
                                if !a.note.isEmpty { Text(a.note).font(.footnote).foregroundStyle(.secondary).lineLimit(4) }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Copy with Source", systemImage: "doc.on.doc") { copy(a, from: n.paper) }
                    }
                }
            }
        }
    }

    /// The quotation with who wrote it, where and when, and its link.
    private func copy(_ a: Annotation, from p: Paper) {
        let source = [p.meta.authors.prefix(3).joined(separator: ", "), p.meta.title, p.tags.first ?? p.meta.journal, p.meta.date]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        let text = "“\(a.quote)”\n\(source)" + (p.meta.url.isEmpty ? "" : "\n\(p.meta.url)")
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
