import SwiftUI
import LuntaReaderKit

@main
struct TingApp: App {
    init() {
        // the reading view's words: "Find in Piece", "End of piece", "check it against the piece"
        ReaderWords.item = "piece"
        ReaderWords.app = "Ting"
        // summaries say what the writer argues
        SummaryWriter.kind = .opinion
    }

    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(.ting)
                .task { await FeedCenter.shared.start() }
        }
        .onChange(of: phase) { _, p in
            if p == .active { Task { await FeedCenter.shared.runIfDue() } }
        }
    }
}

/// The feed is home; a piece opens on top of it.
struct RootView: View {
    enum Place: Hashable { case library, piece(String) }
    @State private var path: [Place] = []
    /// The one source the feed shows; all at each launch.
    @State private var sourceID: String?
    @ObservedObject private var playing = NowPlaying.shared

    var body: some View {
        NavigationStack(path: $path) {
            FeedList(read: { id in path = [.piece(id)] }, library: { path = [.library] }, sourceID: $sourceID)
                .navigationDestination(for: Place.self) { place in
                    switch place {
                    case .library: LibraryView { id in path.append(.piece(id)) }
                    case .piece(let id): ReaderHost(paperID: id)
                    }
                }
                // a piece read aloud after its reader was left: its player under the feed
                .safeAreaInset(edge: .bottom) {
                    if let n = playing.narrator, playing.readersShown == 0 {
                        ListenBar(narrator: n, stop: { n.stop() })
                            .onTapGesture { if !n.paperID.isEmpty { path = [.piece(n.paperID)] } }
                    }
                }
        }
    }
}
