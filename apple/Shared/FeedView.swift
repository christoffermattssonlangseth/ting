import SwiftUI
import LuntaCore
import TingCore

/// The home screen: the pieces, new today first, then earlier; pull (or Refresh) for the latest.
struct FeedList: View {
    @ObservedObject private var center = FeedCenter.shared
    /// A piece is ready to read (its paper id in the library).
    var read: (String) -> Void
    /// Opens the Library (iPhone, iPad; the Mac has it beside the feed).
    var library: (() -> Void)?
    /// The one source shown (its id), nil for all. Only what is shown: every source that is on is
    /// still looked at. Kept by the window, as the Mac's Library takes the feed's place.
    @Binding var sourceID: String?
    @State private var sources = false
    @State private var settings = false

    private var enabled: [OpinionSourceView] { center.view?.sources.filter(\.on) ?? [] }

    var body: some View {
        let selected = enabled.first { $0.id == sourceID }
        let shown = (center.view?.items ?? []).filter { selected == nil || $0.sourceId == selected?.id }
        List {
            if let p = center.startProblem {
                Text(p).foregroundStyle(.orange)
            }
            if let v = center.view {
                #if os(iOS)
                // in the list, not pinned: a pinned bar fills the title's and the spinner's space too
                if enabled.count > 1 {
                    Section {
                        SourceFilter(sourceID: $sourceID, enabled: enabled, items: v.items)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    .listSectionSpacing(.compact)
                }
                #endif
                if let p = center.lookProblem ?? (center.running ? nil : v.problem) {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Couldn’t get every list", systemImage: "exclamationmark.triangle")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                            Text(p).font(.callout).foregroundStyle(.secondary)
                            Button { Task { await center.run() } } label: { Label("Retry", systemImage: "arrow.clockwise") }
                                .buttonStyle(.bordered).tint(.ting)
                        }
                        .padding(.vertical, 4)
                    }
                }
                if shown.isEmpty {
                    Section {
                        if let selected {
                            Text(center.running ? "Looking for the latest pieces…"
                                 : "No pieces from \(selected.name) in the last ten days.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else if !v.sources.contains(where: \.on) {
                            Text("Every source is off.").font(.callout).foregroundStyle(.secondary)
                            Button("Choose Sources…") { sources = true }.buttonStyle(.borderless).tint(.ting)
                        } else {
                            Text(center.running ? "Looking for the latest pieces…"
                                 : v.lastRun == nil ? Self.howToLook : "No new pieces in the last ten days.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                let (today, earlier) = Self.split(shown)
                if !today.isEmpty {
                    Section {
                        ForEach(today) { FeedRowLink(item: $0, read: read) }
                    } header: { Text("New Today") }
                }
                if !earlier.isEmpty {
                    Section {
                        ForEach(earlier) { FeedRowLink(item: $0, read: read) }
                    } header: { Text("Earlier") } footer: {
                        Text("Each piece comes straight from its site; Ting asks no other service.\(selected == nil ? " \(v.subtitle)." : "")")
                    }
                }
            } else if center.startProblem == nil {
                VStack(spacing: 8) {
                    ProgressView()
                    if let note = center.startNote { Text(note).font(.callout).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity)
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .refreshable { await center.run() }
        #if os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            if enabled.count > 1 {
                SourceFilter(sourceID: $sourceID, enabled: enabled, items: center.view?.items ?? [])
                    .padding(.horizontal, 20)
                    .background(.bar)
                    .overlay(alignment: .bottom) { Divider() }
            }
        }
        #endif
        // the source shown was turned off or removed, here or on another device
        .onChange(of: enabled.map(\.id)) { _, ids in
            if let id = sourceID, !ids.contains(id) { sourceID = nil }
        }
        .safeAreaInset(edge: .bottom) {
            if let item = center.dismissed.last {
                UndoBar(text: "Hidden: “\(item.title)”", id: item.key) { center.undoDismiss() } done: { center.dismissed = [] }
            }
        }
        .navigationTitle("Ting")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if center.running {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await center.run() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        .help("Look for the latest pieces now")
                        .keyboardShortcut("r", modifiers: .command)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { sources = true } label: { Label("Sources", systemImage: "slider.horizontal.3") }
                    .help("Choose where the pieces come from, add a site")
            }
            #if os(iOS)
            ToolbarItem(placement: .topBarLeading) {
                Button { settings = true } label: { Label("Settings", systemImage: "gearshape") }
            }
            ToolbarItem(placement: .topBarLeading) {
                if let library { Button(action: library) { Label("Library", systemImage: "books.vertical") } }
            }
            #endif
        }
        .sheet(isPresented: $sources) {
            NavigationStack {
                SourcesView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { sources = false } } }
            }
            #if os(macOS)
            .frame(minWidth: 480, minHeight: 520)
            #endif
        }
        #if os(iOS)
        .fullScreenCover(item: $center.page) { p in
            SitePageView(url: p.url) { center.page = nil }.ignoresSafeArea()
        }
        .sheet(isPresented: $settings) {
            NavigationStack {
                SettingsView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { settings = false } } }
            }
        }
        #endif
    }

    #if os(iOS)
    private static let howToLook = "Pull down to look for the latest pieces."
    #else
    private static let howToLook = "Choose Refresh to look for the latest pieces."
    #endif

    /// Published today (local date) and the rest.
    static func split(_ items: [OpinionItemView]) -> ([OpinionItemView], [OpinionItemView]) {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let today = f.string(from: Date())
        return (items.filter { $0.date == today }, items.filter { $0.date != today })
    }
}

/// A row that reads its piece when tapped (iPhone, iPad) or double-clicked (Mac).
private struct FeedRowLink: View {
    @ObservedObject private var center = FeedCenter.shared
    @Environment(\.openURL) private var openURL
    let item: OpinionItemView
    let read: (String) -> Void

    var body: some View {
        FeedRow(item: item, read: open)
            .contentShape(Rectangle())
            #if os(iOS)
            .onTapGesture { open() }
            #else
            .onTapGesture(count: 2) { open() }
            #endif
            .swipeActions(edge: .leading) { LaterButton(item: item).tint(.ting) }
            .swipeActions { Button("Not for Me", systemImage: "hand.thumbsdown") { center.dismiss(item) }.tint(.gray) }
            .contextMenu { FeedItemMenu(item: item, read: open) }
    }

    private func open() {
        Task {
            if let id = await center.prepare(item) {
                read(id)
            } else if center.onSiteOnly.contains(item.key), let page = SitePage(item) {
                #if os(iOS)
                center.page = page
                #else
                openURL(page.url)
                #endif
            }
        }
    }
}

/// Above the feed: which source is shown, all or one, each with how many pieces it has.
struct SourceFilter: View {
    @Binding var sourceID: String?
    let enabled: [OpinionSourceView]
    let items: [OpinionItemView]

    var body: some View {
        let counts = Dictionary(grouping: items, by: \.sourceId).mapValues(\.count)
        let selected = enabled.first { $0.id == sourceID }
        let name = selected?.name ?? "All Sources"
        let count = selected.map { counts[$0.id] ?? 0 } ?? items.count
        HStack(spacing: 8) {
            Menu {
                Picker("Show pieces from", selection: $sourceID) {
                    Text("All Sources (\(items.count))").tag(String?.none)
                    ForEach(enabled) { s in
                        Text("\(s.name) (\(counts[s.id] ?? 0))").tag(Optional(s.id))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                #if os(iOS)
                HStack(spacing: 6) {
                    Text(name).fontWeight(.medium).lineLimit(1)
                    Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .foregroundStyle(selected == nil ? Color.primary : Color.ting)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                .frame(minHeight: Self.height)
                .contentShape(Rectangle())
                #else
                Label("\(name) (\(count))", systemImage: selected == nil ? "line.3.horizontal.decrease.circle"
                      : "line.3.horizontal.decrease.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
                    .contentShape(Rectangle())
                #endif
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Show pieces from")
            .accessibilityValue("\(name), \(count) pieces")
            if selected != nil {
                Button { sourceID = nil } label: {
                    Text("Show All").font(.subheadline).frame(minHeight: Self.height).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Show all sources")
            }
            #if os(iOS)
            Spacer(minLength: 0)
            #endif
        }
        .tint(.ting)
    }

    #if os(iOS)
    private static let height: CGFloat = 44
    #else
    private static let height: CGFloat = 30
    #endif
}

/// What was just taken away, with Undo, for a few seconds.
struct UndoBar: View {
    let text: String
    let id: String
    let undo: () -> Void
    /// The time to undo it is over.
    let done: () -> Void

    var body: some View {
        HStack {
            Text(text).lineLimit(1)
            Spacer()
            Button("Undo", action: undo).fontWeight(.semibold)
        }
        .font(.callout).padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .padding(.horizontal, 12).padding(.bottom, 8)
        .task(id: id) {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { done() }
        }
    }
}

/// Later: fetches the piece and keeps it in the Library's Later list, or takes it off.
struct LaterButton: View {
    @ObservedObject private var center = FeedCenter.shared
    let item: OpinionItemView

    var body: some View {
        if let p = center.kept(item), p.mustRead {
            Button("Remove from Later", systemImage: "bookmark.slash") { center.setLater(p.id, false) }
        } else {
            Button("Read Later", systemImage: "bookmark") { Task { await center.later(item) } }
        }
    }
}

/// A piece's secondary click or long press: Read, Open in Browser, Not for Me, Share.
struct FeedItemMenu: View {
    @ObservedObject private var center = FeedCenter.shared
    @Environment(\.openURL) private var openURL
    let item: OpinionItemView
    let read: () -> Void

    var body: some View {
        Button("Read", systemImage: "book", action: read)
        LaterButton(item: item)
        if let url = URL(string: item.link) {
            Button("Open in Browser", systemImage: "safari") { openURL(url) }
        }
        Button("Not for Me", systemImage: "hand.thumbsdown") { center.dismiss(item) }
        if let url = URL(string: item.link) {
            Divider()
            ShareLink(item: url, subject: Text(item.title)) { Label("Share…", systemImage: "square.and.arrow.up") }
        }
    }
}

/// One piece: its source and when, its title, who and what kind, its first lines, Read / Open in
/// Browser / Share / Not for Me.
struct FeedRow: View {
    @ObservedObject private var center = FeedCenter.shared
    @Environment(\.openURL) private var openURL
    let item: OpinionItemView
    let read: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(item.source).font(.caption.weight(.semibold)).foregroundStyle(Color.ting)
                if let w = item.when { Text(w).font(.caption).foregroundStyle(.secondary).layoutPriority(1) }
                if item.subscription {
                    Text("Subscription")
                        .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().strokeBorder(.secondary.opacity(0.5)))
                        .help("From a site you signed in to")
                } else if item.mayNeedAccess {
                    // not a Label: a list row spreads one out and starts its separator there
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 3) { Image(systemName: "lock"); Text("May need access") }
                        Image(systemName: "lock")
                    }
                        .font(.caption2).foregroundStyle(.secondary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("May need access")
                        .help("A subscription or your institution’s access may be needed to read it")
                }
            }
            .lineLimit(1)
            Text(item.title).font(.headline).lineLimit(3)
            if !item.byline.isEmpty { Text(item.byline).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            if !item.summary.isEmpty { Text(item.summary).font(.subheadline).lineLimit(3) }
            if let p = center.problem[item.key] { Text(p).font(.caption).foregroundStyle(.orange) }
            HStack(spacing: 4) {
                let busy = center.opening.contains(item.key)
                let kept = center.kept(item)
                Button(action: read) {
                    HStack(spacing: 4) {
                        if busy {
                            ProgressView().controlSize(.mini).tint(.white)
                        } else {
                            Image(systemName: kept == nil ? "book" : kept?.mustRead == true ? "bookmark.fill" : "checkmark.circle.fill")
                        }
                        Text(busy ? "Getting it…" : "Read")
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Capsule().fill(Color.ting))
                    .fixedSize()
                }
                .buttonStyle(.borderless).disabled(busy)
                .help("Read it in Ting (kept in your library)")
                Button {
                    if let kept, kept.mustRead { center.setLater(kept.id, false) } else { Task { await center.later(item) } }
                } label: { icon(kept?.mustRead == true ? "bookmark.fill" : "bookmark", Color.ting) }
                    .buttonStyle(.borderless).disabled(busy)
                    .accessibilityLabel(kept?.mustRead == true ? "Remove from Later" : "Read Later")
                    .help("Keeps it in the Library, to read later also without a network")
                if let url = URL(string: item.link) {
                    Button { openURL(url) } label: { icon("safari", Color.ting) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Open in Browser")
                        .help("Open the piece in your browser")
                    ShareLink(item: url, subject: Text(item.title)) { icon("square.and.arrow.up", Color.ting) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Share")
                }
                Spacer(minLength: 8)
                Button { center.dismiss(item) } label: { icon("hand.thumbsdown", .secondary) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Not for Me")
                    .help("Not for me: hides it")
            }
        }
        .padding(.vertical, 6)
    }

    private func icon(_ name: String, _ style: some ShapeStyle) -> some View {
        Image(systemName: name).foregroundStyle(style)
            .frame(minWidth: 40, minHeight: 32).contentShape(Rectangle())
    }
}
