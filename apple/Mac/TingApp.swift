import SwiftUI

@main
struct TingApp: App {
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

    var body: some View {
        NavigationSplitView {
            FeedList { reading = $0 }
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
