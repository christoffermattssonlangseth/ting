import SwiftUI
import LuntaCore
import LuntaReaderKit
#if os(macOS)
import AppKit
#endif

/// A piece's highlights changed in its reader, with Undo and Redo (as Lunta's: a highlight,
/// one folded into others, a colour, a note, a removal is one change each). Every change is kept
/// as the highlights before and after it, so undoing puts back the ones before (with their ids).
@MainActor
final class HighlightEditor: ObservableObject {
    let undo = UndoManager()
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// "Highlight", "Note", "Color": for "Undo Highlight".
    @Published private(set) var undoName = ""

    private var store: TingReaderStore?
    private var paperID = ""
    private weak var controller: ReaderPageController?
    private var observers: [NSObjectProtocol] = []

    init() {
        undo.levelsOfUndo = 50
        let nc = NotificationCenter.default
        for n in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
                  .NSUndoManagerDidOpenUndoGroup] {
            observers.append(nc.addObserver(forName: n, object: undo, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.changed() }
            })
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func use(_ store: TingReaderStore, paper: String, controller: ReaderPageController) {
        self.store = store
        self.paperID = paper
        self.controller = controller
    }

    private func changed() {
        canUndo = undo.canUndo
        canRedo = undo.canRedo
        undoName = undo.undoActionName
    }

    private func redraw() { if let store { controller?.showHighlights(paperID, from: store) } }

    func annotation(_ id: String) -> Annotation? { store?.annotation(paperID, id: id) }

    // MARK: Changes

    /// Highlights the page's selection; one that overlaps highlights already there becomes one with
    /// them (their notes kept), as in Lunta. The new highlight, or nil.
    @discardableResult
    func highlightSelection(_ color: HighlightColor, note: String = "") async -> Annotation? {
        guard let store, let controller, let sel = await controller.pageSelection(),
              !sel.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var passage = sel
        var olds: [Annotation] = []
        if sel.location == "epub", let (ids, merged) = await controller.mergeRange(sel) {
            olds = store.annotations(paperID).filter { ids.contains($0.id) && $0.location == "epub" }
            if !olds.isEmpty { passage = merged }
        }
        let notes = (olds.map(\.note) + [note]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let a = Annotation(id: "", paperId: paperID, kind: .highlight, color: color.rawValue,
                           location: passage.location, position: String(passage.start), quote: passage.quote,
                           prefix: passage.prefix, suffix: passage.suffix, note: notes.joined(separator: "\n\n"),
                           created: 0, modified: 0, spans: passage.spans ?? "")
        for o in olds { store.removeHighlight(paperID, id: o.id) }
        guard let saved = store.save(a) else {
            for o in olds { store.save(o) }
            redraw()
            return nil
        }
        controller.clearSelection()
        record(saved.note.isEmpty ? "Highlight" : "Note", before: olds, after: [saved])
        redraw()
        return saved
    }

    func remove(_ id: String) {
        guard let store, let old = annotation(id) else { return }
        store.removeHighlight(paperID, id: id)
        record(old.note.isEmpty ? "Highlight" : "Note", before: [old], after: [])
        redraw()
    }

    func recolor(_ id: String, _ c: HighlightColor) {
        guard let store, let old = annotation(id), old.color != c.rawValue else { return }
        var n = old
        n.color = c.rawValue
        guard let saved = store.save(n) else { return }
        record("Color", before: [old], after: [saved])
        redraw()
    }

    func setNote(_ id: String, _ note: String) {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let store, let old = annotation(id), old.note.trimmingCharacters(in: .whitespacesAndNewlines) != text else { return }
        var n = old
        n.note = text
        guard let saved = store.save(n) else { return }
        record("Note", before: [old], after: [saved])
        redraw()
    }

    /// Undo takes `after` away and puts `before` back; Redo the other way round.
    private func record(_ name: String, before: [Annotation], after: [Annotation]) {
        undo.registerUndo(withTarget: self) { e in
            MainActor.assumeIsolated {
                e.put(before, replacing: after)
                e.record(name, before: after, after: before)
            }
        }
        undo.setActionName(name)
        changed()
    }

    private func put(_ list: [Annotation], replacing gone: [Annotation]) {
        guard let store else { return }
        let keep = Set(list.map(\.id))
        for g in gone where !keep.contains(g.id) { store.removeHighlight(paperID, id: g.id) }
        for a in list { store.save(a) }
        redraw()
    }

    func undoLast() { if undo.canUndo { undo.undo() } }
    func redoLast() { if undo.canRedo { undo.redo() } }
}

// MARK: - The note editor

/// A highlight's note being written (Add Note…, Edit Note…).
struct NoteDraft: Identifiable {
    let id: String
    let quote: String
    var note: String
}

struct NoteEditor: View {
    @State var draft: NoteDraft
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(draft.quote).font(.callout).foregroundStyle(.secondary).lineLimit(6)
                }
                Section("Note") {
                    TextEditor(text: $draft.note)
                        .focused($focused)
                        .frame(minHeight: 140)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Note")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(draft.note); dismiss() }
                }
            }
            .onAppear { focused = true }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 340)
        #endif
    }
}

// MARK: - The piece's highlights

/// The open piece's highlights and notes, in the order they come in it; one tapped is shown in the page.
struct HighlightsList: View {
    let highlights: [ReaderHighlight]
    let missing: Set<String>
    let reveal: (String) -> Void
    let editNote: (String) -> Void
    let remove: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private var ordered: [ReaderHighlight] {
        highlights.sorted { ($0.inSummary ? 0 : 1, $0.start) < ($1.inSummary ? 0 : 1, $1.start) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if highlights.isEmpty {
                    ContentUnavailableView("No Highlights", systemImage: "highlighter",
                                           description: Text("Select text in the piece and choose Highlight."))
                } else {
                    List {
                        ForEach(ordered) { h in
                            Button {
                                dismiss()
                                let id = h.id
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { reveal(id) }
                            } label: { row(h) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(h.note.isEmpty ? "Add Note…" : "Edit Note…") { dismiss(); editNote(h.id) }
                                Button("Remove Highlight", role: .destructive) { remove(h.id) }
                            }
                            .swipeActions {
                                Button("Remove", role: .destructive) { remove(h.id) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Highlights")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 420)
        #endif
    }

    private func row(_ h: ReaderHighlight) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill((HighlightColor(rawValue: h.color) ?? .yellow).color)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 4) {
                Text(h.quote).font(.callout).lineLimit(4)
                if !h.note.isEmpty {
                    Text(h.note).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                }
                if missing.contains(h.id) {
                    Text("Not found in the text").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

#if os(macOS)
/// ⌘Z and ⇧⌘Z undo and redo the reader's highlight changes (not while typing), as Lunta's
/// ReaderUndoKeys: the web view would otherwise take the keys.
struct ReaderUndoKeys: NSViewRepresentable {
    let undo: UndoManager

    func makeNSView(context: Context) -> KeyView { let v = KeyView(); v.undo = undo; return v }
    func updateNSView(_ v: KeyView, context: Context) { v.undo = undo }

    final class KeyView: NSView {
        var undo: UndoManager?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, let win = self.window, e.window === win, let undo = self.undo,
                      e.charactersIgnoringModifiers?.lowercased() == "z" else { return e }
                let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
                guard mods == .command || mods == [.command, .shift] else { return e }
                if let t = win.firstResponder as? NSTextView, t.isEditable { return e }   // typing
                if mods == .command { if undo.canUndo { undo.undo() } } else if undo.canRedo { undo.redo() }
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
#endif
