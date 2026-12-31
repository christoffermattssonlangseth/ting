import SwiftUI
import WebKit
import LuntaCore
import LuntaReaderKit

/// Where a piece is read: Lunta's reading view (LuntaReaderKit) on the piece's EPUB, with
/// highlights, the reading place, find, read-aloud and the AI Summary card. Takes the paper id in
/// Ting's library.
struct ReaderHost: View {
    let paperID: String
    @ObservedObject private var center = FeedCenter.shared
    @State private var book: EpubBook?
    @State private var problem: String?

    var body: some View {
        Group {
            if let book, let lib = center.lib {
                PieceReader(paperID: paperID, book: book, store: TingReaderStore.store(for: lib),
                            shareURL: paper.flatMap { URL(string: $0.meta.url) })
                    .id(paperID)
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
        .task(id: paperID) { await load() }
    }

    private var paper: Paper? { center.lib?.paper(id: paperID) }

    private func load() async {
        book = nil
        problem = nil
        guard let lib = center.lib else { return }
        let id = paperID
        // in iCloud: the reading view is fetched first (the other device may have added the piece)
        guard await CloudLibrary.ensureLocal(lib.expectedFilePath(id: id, kind: .epub)) else {
            problem = "It couldn’t be downloaded from iCloud. Check that you’re online, then try again."
            return
        }
        do {
            book = try await Task.detached { try lib.openEpub(id: id) }.value
            try? lib.markOpened(id: id)
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Ting's side of the page (LuntaReaderKit's ReaderPageController). Ting has none of Lunta's own
/// kinds of page message (figures, explanations, the title page), so it adds nothing yet.
@MainActor
final class TingReaderController: ReaderPageController {
    /// Edit Note… on a highlight (the Mac's right-click menu).
    var onEditNote: ((String) -> Void)?
    /// Remove Highlight (the Mac's right-click menu).
    var onRemove: ((String) -> Void)?
    /// iPhone: the device was shaken (Undo).
    var onShake: (() -> Void)?
}

/// One piece in the reading view.
struct PieceReader: View {
    let paperID: String
    let book: EpubBook
    let store: TingReaderStore
    let shareURL: URL?

    @ObservedObject private var center = FeedCenter.shared
    @StateObject private var controller = TingReaderController()
    @StateObject private var position = PositionKeeper()
    @StateObject private var summary = SummaryMaker()
    @StateObject private var find = PaperFind()
    @StateObject private var narrator: Narrator
    @StateObject private var editor = HighlightEditor()
    /// A highlight's note being written.
    @State private var noteDraft: NoteDraft?
    @State private var showingHighlights = false
    /// iPhone: shaken, "Undo Highlight?"
    @State private var askUndo = false
    @State private var listening: Bool
    @AppStorage("readerTheme") private var themeName = ReaderTheme.automatic.rawValue
    @AppStorage("readerFontScale") private var fontScale = 1.0
    /// Turn pages instead of scrolling (LuntaReaderKit's PageTurn), remembered.
    @AppStorage("readerPaged") private var paged = false
    /// A highlight tapped in the page: another colour, or Remove.
    @State private var tapped: String?
    /// iPhone, iPad: the bars are away while reading (scrolling down, turning pages), as in Lunta.
    @State private var barsHidden = false
    @Environment(\.scenePhase) private var phase

    init(paperID: String, book: EpubBook, store: TingReaderStore, shareURL: URL?) {
        self.paperID = paperID; self.book = book; self.store = store; self.shareURL = shareURL
        // this piece is being read aloud (its reader was left): take the narration over
        let playing = NowPlaying.shared.narrator(for: paperID)
        _narrator = StateObject(wrappedValue: playing ?? Narrator())
        _listening = State(initialValue: playing != nil)
    }

    private var theme: ReaderTheme { ReaderTheme(rawValue: themeName) ?? .automatic }

    var body: some View {
        ZStack {
            if let page = theme.page { page.ignoresSafeArea() }
            ReaderPage(url: URL(fileURLWithPath: book.combined), readAccess: URL(fileURLWithPath: book.dir),
                       fontScale: fontScale, theme: theme, paged: paged, controller: controller, onBars: showBars)
                // pages stay put when the bars come and go: the page always fills the screen
                .ignoresSafeArea(edges: paged ? [.top, .bottom] : .bottom)
            if controller.pageGone || controller.pageStuck {
                VStack(spacing: 12) {
                    Text(controller.pageGone ? "This piece couldn’t be shown." : "This piece is taking a long time to open.")
                    Button("Try Again") { controller.retryPage() }
                }
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            } else if !controller.pageDrawn {
                ProgressView("Opening…")
            }
        }
        .modifier(FindOverlay(find: find, theme: theme))
        .overlay(alignment: .top) { ResumeNote(text: position.note).animation(.easeOut, value: position.note) }
        .safeAreaInset(edge: .bottom) {
            if listening { ListenBar(narrator: narrator, stop: stopListening) }
        }
        #if os(macOS)
        .modifier(ReaderFindHooks(find: find, backend: controller, webView: controller.webView))
        .background(ReaderUndoKeys(undo: editor.undo))
        #else
        .toolbarVisibility(barsHidden ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(barsHidden)
        .onChange(of: listening) { _, on in if on { showBars(.show) } }
        .onChange(of: find.shown) { _, on in if on { showBars(.show) } }
        #endif
        .toolbar { tools }
        .confirmationDialog("Highlight", isPresented: Binding(get: { tapped != nil }, set: { if !$0 { tapped = nil } })) {
            if let id = tapped {
                Button(editor.annotation(id)?.note.isEmpty == false ? "Edit Note…" : "Add Note…") { editNote(id) }
                ForEach(HighlightColor.allCases) { c in
                    Button(c.name) { editor.recolor(id, c) }
                }
                Button("Remove Highlight", role: .destructive) { editor.remove(id) }
            }
        }
        .sheet(item: $noteDraft) { d in
            NoteEditor(draft: d) { text in editor.setNote(d.id, text) }
        }
        .sheet(isPresented: $showingHighlights) {
            HighlightsList(highlights: store.highlights(paperID), missing: controller.missingAnnotations,
                           reveal: { controller.revealHighlight($0) },
                           editNote: { id in DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { editNote(id) } },
                           remove: { editor.remove($0) })
        }
        .alert("Undo \(editor.undoName)?", isPresented: $askUndo) {
            Button("Undo") { editor.undoLast() }
            Button("Cancel", role: .cancel) {}
        }
        .onAppear(perform: wire)
        .onDisappear {
            position.stop(paperID, controller: controller)
            summary.stop()
            find.close()
            NowPlaying.shared.readerDisappeared()
            // the narration plays on (NowPlaying holds it); the page no longer follows it
            narrator.onHighlight = nil
        }
        // a highlight of the piece already open, tapped in the Library beside it (Mac)
        .onChange(of: center.revealing?.highlight) { _, _ in
            if controller.pageDrawn, let h = center.takeReveal(paperID) { controller.revealHighlight(h) }
        }
        .onChange(of: phase) { _, p in
            if p != .active { position.saveNow(paperID, controller: controller) }
        }
    }

    /// The page asks for the bars or for the whole screen. They stay while listening, while finding,
    /// and with VoiceOver (which couldn't scroll to bring them back).
    private func showBars(_ ask: BarsAsk) {
        #if os(iOS)
        var hide = ask == .hide || (ask == .toggle && !barsHidden)
        if listening || find.shown || UIAccessibility.isVoiceOverRunning { hide = false }
        guard hide != barsHidden else { return }
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .easeInOut(duration: 0.22)) { barsHidden = hide }
        #endif
    }

    @ToolbarContentBuilder
    private var tools: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .primaryAction) {
            if editor.canUndo {
                Button { editor.undoLast() } label: { Label("Undo \(editor.undoName)", systemImage: "arrow.uturn.backward") }
            }
        }
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                ForEach(HighlightColor.allCases) { c in
                    Button(c.name) { Task { await editor.highlightSelection(c) } }
                }
                Divider()
                Button { Task { await addNote() } } label: { Label("Add Note…", systemImage: "note.text.badge.plus") }
                Divider()
                Button { showingHighlights = true } label: { Label("Highlights and Notes", systemImage: "list.bullet.rectangle") }
                #if os(macOS)
                Divider()
                Button("Undo \(editor.undoName)") { editor.undoLast() }.disabled(!editor.canUndo)
                Button("Redo") { editor.redoLast() }.disabled(!editor.canRedo)
                #endif
            } label: { Label("Highlight", systemImage: "highlighter") }
            .help("Highlight the selected text, add a note, or see the piece's highlights")
            Button { find.shown ? find.close() : find.open() } label: { Label("Find", systemImage: "magnifyingglass") }
                .help("Find in this piece")
            Button { listening ? stopListening() : startListening() } label: {
                Label(listening ? "Stop Listening" : "Listen", systemImage: listening ? "speaker.slash" : "headphones")
            }
            .help("Read aloud")
            Menu {
                Button { fontScale = ReaderTextSize.step(fontScale, by: -1) } label: { Label("Smaller Text", systemImage: "textformat.size.smaller") }
                    .disabled(ReaderTextSize.atSmallest(fontScale))
                Button { fontScale = ReaderTextSize.step(fontScale, by: 1) } label: { Label("Larger Text", systemImage: "textformat.size.larger") }
                    .disabled(ReaderTextSize.atLargest(fontScale))
                Button("Actual Size") { fontScale = 1 }.disabled(fontScale == 1)
                Divider()
                Toggle(isOn: $paged) { Label("Turn Pages", systemImage: "book") }
                    .help(paged ? "Scroll instead of turning pages" : "Turn pages (swipe, or the arrow keys and space)")
                Divider()
                let later = center.isLater(paperID)
                Button { center.setLater(paperID, !later) } label: {
                    Label(later ? "Remove from Later" : "Read Later", systemImage: later ? "bookmark.slash" : "bookmark")
                }
                Divider()
                Picker("Theme", selection: $themeName) {
                    ForEach(ReaderTheme.allCases) { Text($0.name).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
            } label: { Label("Text and Theme", systemImage: "textformat.size") }
            if let shareURL {
                ShareLink(item: shareURL, subject: Text(store.paperInfo(paperID)?.title ?? "")) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    // MARK: Wiring

    private func wire() {
        NowPlaying.shared.readerAppeared()
        let id = paperID, store = store
        let controller = controller, position = position, summary = summary, find = find, narrator = narrator
        controller.onPageReady = { [weak controller] in
            guard let controller else { return }
            controller.showHighlights(id, from: store)
            position.pageReady(id, store: store, controller: controller)
            summary.pageReady(id, store: store, controller: controller)
            if NowPlaying.shared.narrator(for: id) === narrator { follow(narrator, controller) }
            // the page's language put right, for hyphenation and VoiceOver
            Task { [weak controller] in
                guard let controller, let lang = PieceLanguage.of(await controller.narrationItems()) else { return }
                _ = try? await controller.webView?.evaluateJavaScript("document.documentElement.lang = '\(lang)'; true")
            }
        }
        editor.use(store, paper: id, controller: controller)
        let editor = editor
        controller.onMenu = { action in
            switch action {
            case .highlight(let c): Task { await editor.highlightSelection(c) }
            case .note: Task { await addNote() }
            case .explain: break
            }
        }
        controller.onAnnotation = { ann in
            guard !ann.hasPrefix("__") else { return }
            tapped = ann
        }
        controller.onRecolor = { ann, c in editor.recolor(ann, c) }
        controller.onEditNote = { ann in editNote(ann) }
        controller.onRemove = { ann in editor.remove(ann) }
        controller.onShake = { if editor.canUndo { askUndo = true } }
        position.onSettled = { [weak find, weak controller] in
            find?.pageSettled()
            // opened from a highlight in the Library: to it, not to where you left off
            if let h = FeedCenter.shared.takeReveal(id) { controller?.revealHighlight(h) }
        }
        find.use(controller)
    }

    // MARK: Highlights

    /// Add Note…: the selection highlighted (yellow, or as one with highlights it overlaps), then its note.
    private func addNote() async {
        guard let a = await editor.highlightSelection(.yellow) else { return }
        noteDraft = NoteDraft(id: a.id, quote: a.quote, note: a.note)
    }

    private func editNote(_ id: String) {
        guard let a = editor.annotation(id) else { return }
        noteDraft = NoteDraft(id: a.id, quote: a.quote, note: a.note)
    }

    // MARK: Listen

    private func startListening() {
        Task {
            let items = await controller.narrationItems()
            guard !items.isEmpty else { return }
            // the reading view says English for every web page: the text itself tells
            let page = await controller.pageLanguage()
            narrator.setLanguage(PieceLanguage.of(items) ?? page)
            narrator.load(items, title: store.paperInfo(paperID)?.title ?? "")
            narrator.paperID = paperID
            follow(narrator, controller)
            listening = true
            if let first = await controller.firstVisibleID(), let i = items.firstIndex(where: { $0.id == first }), i > 0 {
                narrator.play(from: i)
            } else {
                narrator.play(from: 0)
            }
        }
    }

    /// The page follows the voice, and a tapped paragraph is read from.
    private func follow(_ narrator: Narrator, _ controller: ReaderPageController) {
        narrator.onHighlight = { [weak controller] id in controller?.highlight(id) }
        controller.onTapParagraph = { [weak narrator] id in narrator?.play(fromID: id) }
        controller.setListening(true)
        if narrator.items.indices.contains(narrator.index) { controller.highlight(narrator.items[narrator.index].id) }
    }

    private func stopListening() {
        narrator.stop()
        controller.setListening(false)
        controller.onTapParagraph = nil
        listening = false
    }
}

/// The player under the page while listening.
struct ListenBar: View {
    @ObservedObject var narrator: Narrator
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Button { narrator.previous() } label: { Image(systemName: "backward.fill") }
                .accessibilityLabel("Previous Paragraph")
            Button { narrator.toggle() } label: { Image(systemName: narrator.playing ? "pause.fill" : "play.fill").font(.title3) }
                .accessibilityLabel(narrator.playing ? "Pause" : "Play")
            Button { narrator.next() } label: { Image(systemName: "forward.fill") }
                .accessibilityLabel("Next Paragraph")
            VStack(alignment: .leading, spacing: 2) {
                Text(narrator.title).font(.footnote.weight(.medium)).lineLimit(1)
                if let note = narrator.note ?? narrator.languageNote {
                    Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    ProgressView(value: narrator.progress).progressViewStyle(.linear)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: stop) { Image(systemName: "xmark") }
                .accessibilityLabel("Stop Listening")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .padding(.horizontal, 12).padding(.bottom, 8)
    }
}

// MARK: - The web view

/// What the page asks of the bars above it: scrolled or turned on (hide), scrolled back or at the
/// top (show), its middle tapped in page mode (toggle).
enum BarsAsk { case show, hide, toggle }

/// The reading view's page, wired as Lunta's readers wire theirs (EpubWebView, EpubWebViewIOS):
/// only the reader's own scripts, the reading style, narration, theme, highlights, the Summary
/// card, find, pages (scrolling; its script also sets the text size) and the "drawn" signal last.
@MainActor
private func readerConfiguration(_ controller: ReaderPageController, theme: ReaderTheme, fontScale: Double,
                                 paging: PagedState, coordinator: ReaderPageCoordinator) -> WKWebViewConfiguration {
    let cfg = WKWebViewConfiguration()
    cfg.onlyLuntasScripts()   // the piece's own scripts never run (ReaderLinks.swift)
    cfg.websiteDataStore = .nonPersistent()
    let ucc = cfg.userContentController
    ucc.addUserScript(WKUserScript(source: ReaderAssets.basicStyleScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    ucc.addUserScript(WKUserScript(source: ReaderAssets.trackingJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    ucc.addUserScript(WKUserScript(source: ReaderAssets.narrationJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    ucc.add(coordinator, name: "pos")
    let narr = NarrationMessageHandler()
    narr.controller = controller
    ucc.add(narr, name: "narr")
    ucc.addUserScript(WKUserScript(source: theme.js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    cfg.addHighlights(controller)
    cfg.addSummary(controller)
    #if os(iOS)
    ucc.addUserScript(WKUserScript(source: "window.luntaFindZone = [0.18, 0.55];" + ReaderAssets.findJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    ucc.addUserScript(WKUserScript(source: "document.documentElement.style.setProperty('--m-scale', '\(fontScale)');", injectionTime: .atDocumentStart, forMainFrameOnly: true))
    #else
    ucc.addUserScript(WKUserScript(source: ReaderAssets.findJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    #endif
    coordinator.paging = cfg.addPaging(paging)
    coordinator.applied = paging
    cfg.addDrawnSignal(controller)   // (last: after the other scripts)
    return cfg
}

/// The page's "pos" messages (the heading at the top; Ting has no contents list to follow it) and
/// its navigation: links open in the browser, never in the reader (ReaderLinks.decision).
final class ReaderPageCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var controller: ReaderPageController?
    var paging: PageMessageHandler?
    /// The page mode (and its margins) the page has now.
    var applied: PagedState?
    var theme: ReaderTheme = .automatic
    var textScale: Double = 1
    var loaded: URL?
    private var lastGone = Date.distantPast

    #if os(iOS)
    var onBars: (BarsAsk) -> Void = { _ in }
    var paged = false
    private var offsetWatch: NSKeyValueObservation?
    private var lastY: CGFloat = 0
    private var dragFrom: CGFloat?
    private var quietUntil = Date.distantPast
    private var topRoom: (screen: CGSize, top: CGFloat) = (.zero, 0)

    /// The room above the pages: the bars' height, kept when they are hidden so the text isn't laid
    /// out again each time (worked out anew when the screen turns).
    @MainActor func top(_ v: UIView) -> CGFloat {
        let screen = v.window?.bounds.size ?? .zero
        if topRoom.screen != screen { topRoom = (screen, 0) }
        topRoom.top = max(topRoom.top, v.safeAreaInsets.top)
        return topRoom.top
    }

    /// Hides the bars on scrolling down or turning a page, and shows them on scrolling up (Lunta's
    /// EpubWebViewIOS; there pages need a tap).
    @MainActor func watch(_ sv: UIScrollView) {
        offsetWatch = sv.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            MainActor.assumeIsolated { self?.scrolled(sv) }
        }
    }

    @MainActor private func scrolled(_ sv: UIScrollView) {
        if paged {
            guard sv.isDragging else { dragFrom = nil; return }
            let from = dragFrom ?? sv.contentOffset.x
            dragFrom = from
            if abs(sv.contentOffset.x - from) > 40 { onBars(.hide) }
            return
        }
        let y = sv.contentOffset.y + sv.adjustedContentInset.top
        let dy = y - lastY
        lastY = y
        guard sv.isTracking || sv.isDecelerating, Date() > quietUntil else { return }
        let ask: BarsAsk
        if y < 40 { ask = .show } else if dy > 6 { ask = .hide } else if dy < -10 { ask = .show } else { return }
        // the bar's own animation moves the content: not a scroll
        quietUntil = Date().addingTimeInterval(0.35)
        onBars(ask)
    }
    #endif

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {}

    /// Turns pages on or off, or moves their margins, if that changed.
    @MainActor
    func apply(_ state: PagedState, to v: WKWebView) {
        guard state != applied else { return }
        applied = state
        paging?.state = state
        v.evaluateJavaScript(state.call)
    }

    @MainActor
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let d = ReaderLinks.decision(url: action.request.url, linkActivated: action.navigationType == .linkActivated,
                                     fromMainFrame: action.sourceFrame.isMainFrame, intoMainFrame: action.targetFrame?.isMainFrame ?? true)
        switch d {
        case .allow: return .allow
        case .cancel, .lunta: return .cancel
        case .openOutside:
            if let url = action.request.url {
                #if os(iOS)
                await UIApplication.shared.open(url)
                #else
                NSWorkspace.shared.open(url)
                #endif
            }
            return .cancel
        }
    }

    /// The web process ended (out of memory): loaded again, or, twice in a short time, the reader says so.
    @MainActor
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if Date().timeIntervalSince(lastGone) < 30 { controller?.pageGone = true; return }
        lastGone = Date()
        controller?.retryPage()
    }
}

#if os(iOS)
/// The text selection menu: Highlight and its colours (ReaderMenuAction).
final class TingReaderWebView: WKWebView {
    weak var controller: ReaderPageController?
    /// The view's safe area changed (it came into a window, the bars moved): pages' margins again.
    var onInsets: ((WKWebView) -> Void)?

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        onInsets?(self)
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard controller?.onMenu != nil else { return }
        let hl = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.controller?.onMenu?(.highlight(.yellow))
        }
        let colors = UIMenu(title: "Color", image: UIImage(systemName: "paintpalette"), children: HighlightColor.allCases.map { c in
            UIAction(title: c.name) { [weak self] _ in self?.controller?.onMenu?(.highlight(c)) }
        })
        let note = UIAction(title: "Add Note", image: UIImage(systemName: "note.text.badge.plus")) { [weak self] _ in
            self?.controller?.onMenu?(.note)
        }
        builder.insertChild(UIMenu(title: "", options: .displayInline, children: [hl, colors, note]), atStartOfMenu: .root)
    }

    /// Shake to undo the last highlight change (the reader asks first, as iOS does).
    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake, let c = controller as? TingReaderController, let shake = c.onShake { shake(); return }
        super.motionEnded(motion, with: event)
    }
}

private struct ReaderPage: UIViewRepresentable {
    let url: URL
    let readAccess: URL
    let fontScale: Double
    let theme: ReaderTheme
    let paged: Bool
    let controller: ReaderPageController
    var onBars: (BarsAsk) -> Void = { _ in }

    func makeCoordinator() -> ReaderPageCoordinator { ReaderPageCoordinator() }

    /// Pages' margins in CSS pixels: clear of the bars above the page and the home indicator, with
    /// room for the page number (as Lunta's reader on the iPhone).
    private func pagedState(_ v: UIView?, _ c: ReaderPageCoordinator) -> PagedState {
        let bottom = max(v?.window?.safeAreaInsets.bottom ?? 34, v?.safeAreaInsets.bottom ?? 0, 12)
        return PagedState(on: paged, top: (v.map { c.top($0) } ?? 0) + 14, bottom: bottom + 22, native: true)
    }

    /// The scroll view pages sideways in page mode (the script lays the text out in columns).
    private func configureScroll(_ sv: UIScrollView) {
        guard sv.isPagingEnabled != paged else { return }
        sv.isPagingEnabled = paged
        sv.contentInsetAdjustmentBehavior = paged ? .never : .automatic
        sv.alwaysBounceVertical = !paged
        sv.showsVerticalScrollIndicator = !paged
        sv.isDirectionalLockEnabled = paged
    }

    func makeUIView(context: Context) -> WKWebView {
        let c = context.coordinator
        c.controller = controller
        c.theme = theme
        c.textScale = fontScale
        let v = TingReaderWebView(frame: .zero, configuration: readerConfiguration(controller, theme: theme, fontScale: fontScale,
                                                                                  paging: pagedState(nil, c), coordinator: c))
        v.controller = controller
        // the margins come from where the page is on screen, known once it's in a window
        v.onInsets = { [weak c] v in
            guard let c, let state = c.applied else { return }
            let now = PagedState(on: state.on, top: c.top(v) + 14,
                                 bottom: max(v.window?.safeAreaInsets.bottom ?? 34, v.safeAreaInsets.bottom, 12) + 22, native: true)
            c.apply(now, to: v)
        }
        controller.webView = v
        v.isOpaque = false
        v.backgroundColor = .clear
        v.navigationDelegate = c
        v.overrideUserInterfaceStyle = Self.style(theme)
        v.scrollView.alwaysBounceHorizontal = false
        v.scrollView.showsHorizontalScrollIndicator = false
        v.scrollView.minimumZoomScale = 1
        v.scrollView.maximumZoomScale = 1
        configureScroll(v.scrollView)
        connectBars(c)
        c.watch(v.scrollView)
        controller.load(url, into: v, readAccess: readAccess)
        c.loaded = url
        return v
    }

    private func connectBars(_ c: ReaderPageCoordinator) {
        c.paged = paged
        c.onBars = onBars
        c.paging?.onChrome = { onBars(.toggle) }   // page mode: the middle of the page tapped
    }

    static func style(_ t: ReaderTheme) -> UIUserInterfaceStyle {
        switch t.scheme { case .some(.dark): return .dark; case .some(.light): return .light; default: return .unspecified }
    }

    func updateUIView(_ v: WKWebView, context: Context) {
        let c = context.coordinator
        if c.theme != theme {
            c.theme = theme
            v.evaluateJavaScript(theme.js)
            v.overrideUserInterfaceStyle = Self.style(theme)
        }
        if c.textScale != fontScale {
            c.textScale = fontScale
            v.evaluateJavaScript("luntaSetTextScale(\(fontScale))")
        }
        connectBars(c)
        configureScroll(v.scrollView)
        c.apply(pagedState(v, c), to: v)
        if c.loaded != url {
            c.loaded = url
            controller.load(url, into: v, readAccess: readAccess)
        }
    }
}
#else
/// The text selection menu: Highlight, its colours, and Change Highlight Color on a highlight.
final class TingReaderWebView: WKWebView {
    weak var controller: ReaderPageController?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard controller?.onMenu != nil else { return }
        let hl = NSMenuItem(title: "Highlight", action: #selector(highlightYellow), keyEquivalent: "")
        hl.target = self
        let sub = NSMenu()
        for c in HighlightColor.allCases {
            let i = NSMenuItem(title: c.name, action: #selector(highlightColor(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = c.rawValue
            i.image = ColorSwatch.image(c)
            sub.addItem(i)
        }
        let colors = NSMenuItem(title: "Highlight in Color", action: nil, keyEquivalent: "")
        colors.submenu = sub
        let note = NSMenuItem(title: "Add Note…", action: #selector(addNote), keyEquivalent: "")
        note.target = self
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(note, at: 0)
        menu.insertItem(colors, at: 0)
        menu.insertItem(hl, at: 0)
        if let id = controller?.contextAnnotation, controller?.onRecolor != nil {
            let re = NSMenu()
            for c in HighlightColor.allCases {
                let i = NSMenuItem(title: c.name, action: #selector(recolor(_:)), keyEquivalent: "")
                i.target = self; i.representedObject = [id, c.rawValue]
                i.image = ColorSwatch.image(c)
                re.addItem(i)
            }
            let item = NSMenuItem(title: "Change Highlight Color", action: nil, keyEquivalent: "")
            item.submenu = re
            let edit = NSMenuItem(title: "Edit Note…", action: #selector(editNote(_:)), keyEquivalent: "")
            edit.target = self; edit.representedObject = id
            let remove = NSMenuItem(title: "Remove Highlight", action: #selector(removeHighlight(_:)), keyEquivalent: "")
            remove.target = self; remove.representedObject = id
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(remove, at: 0)
            menu.insertItem(item, at: 0)
            menu.insertItem(edit, at: 0)
        }
    }

    @objc private func addNote() { controller?.onMenu?(.note) }
    @objc private func editNote(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        (controller as? TingReaderController)?.onEditNote?(id)
    }
    @objc private func removeHighlight(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        (controller as? TingReaderController)?.onRemove?(id)
    }

    @objc private func highlightYellow() { controller?.onMenu?(.highlight(.yellow)) }
    @objc private func highlightColor(_ sender: NSMenuItem) {
        controller?.onMenu?(.highlight(HighlightColor(rawValue: sender.representedObject as? String ?? "") ?? .yellow))
    }
    @objc private func recolor(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? [String], p.count == 2, let c = HighlightColor(rawValue: p[1]) else { return }
        controller?.onRecolor?(p[0], c)
    }
}

private struct ReaderPage: NSViewRepresentable {
    let url: URL
    let readAccess: URL
    let fontScale: Double
    let theme: ReaderTheme
    let paged: Bool
    let controller: ReaderPageController
    var onBars: (BarsAsk) -> Void = { _ in }

    func makeCoordinator() -> ReaderPageCoordinator { ReaderPageCoordinator() }

    /// Pages' margins in CSS pixels (the page is zoomed by the text size), as Lunta's Mac reader.
    private func pagedState(_ zoom: Double) -> PagedState {
        let z = max(zoom, 0.5)
        return PagedState(on: paged, top: 30 / z, bottom: 40 / z, native: false)
    }

    func makeNSView(context: Context) -> WKWebView {
        let c = context.coordinator
        c.controller = controller
        c.theme = theme
        let v = TingReaderWebView(frame: .zero, configuration: readerConfiguration(controller, theme: theme, fontScale: fontScale,
                                                                                  paging: pagedState(fontScale), coordinator: c))
        v.controller = controller
        v.setValue(false, forKey: "drawsBackground")
        v.navigationDelegate = c
        v.appearance = Self.appearance(theme)
        v.pageZoom = fontScale
        controller.webView = v
        controller.load(url, into: v, readAccess: readAccess)
        c.loaded = url
        return v
    }

    static func appearance(_ t: ReaderTheme) -> NSAppearance? {
        t.scheme.map { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) } ?? nil
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        let c = context.coordinator
        if c.theme != theme {
            c.theme = theme
            v.evaluateJavaScript(theme.js)
            v.appearance = Self.appearance(theme)
        }
        if v.pageZoom != fontScale { v.pageZoom = fontScale }
        let state = pagedState(fontScale)
        if state != c.applied {
            let turnedOn = state.on && c.applied?.on != true
            c.apply(state, to: v)
            // the arrow keys and space go to the page
            if turnedOn { v.window?.makeFirstResponder(v) }
        }
        if c.loaded != url {
            c.loaded = url
            controller.load(url, into: v, readAccess: readAccess)
        }
    }
}
#endif
