import SwiftUI

@main
struct TingApp: App {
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
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            FeedList { id in path = [id] }
                .navigationDestination(for: String.self) { ReaderHost(paperID: $0) }
        }
    }
}
