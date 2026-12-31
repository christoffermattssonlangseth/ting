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

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(.ting)
                .task { await FeedCenter.shared.start() }
        }
        .defaultSize(width: 1100, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        Settings {
            NavigationStack { SettingsView() }
                .frame(width: 480, height: 420)
        }
    }
}

/// The feed beside the piece you read.
struct RootView: View {
    @State private var reading: String?
    /// Beside the piece: the Library instead of the feed.
    @State private var library = false
    /// The one source the feed shows; all at each launch.
    @State private var sourceID: String?

    var body: some View {
        NavigationSplitView {
            Group {
                if library { LibraryView { reading = $0 } } else { FeedList(read: { reading = $0 }, sourceID: $sourceID) }
            }
                .safeAreaInset(edge: .top, spacing: 0) {
                    Picker("Show", selection: $library) {
                        Text("Feed").tag(false)
                        Text("Library").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }
                .navigationSplitViewColumnWidth(min: 340, ideal: 400, max: 520)
        } detail: {
            if let reading {
                NavigationStack { ReaderHost(paperID: reading) }
            } else {
                ContentUnavailableView("Ting", systemImage: "text.bubble",
                                       description: Text("Double-click a piece to read it. It is kept in your library."))
            }
        }
    }
}
