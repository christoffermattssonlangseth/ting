import SwiftUI
import TingCore
#if os(iOS)
import SafariServices
#endif

/// A piece's own page on its site, for one Ting gets no text from.
struct SitePage: Identifiable {
    let url: URL
    var id: URL { url }

    /// nil without a web address (Safari's view takes no other).
    init?(_ item: OpinionItemView) {
        guard let u = URL(string: item.link), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil else { return nil }
        url = u
    }
}

#if os(iOS)
/// The page in Safari's own view: the site sees a browser, with you in it, and its sign-in works.
struct SitePageView: UIViewControllerRepresentable {
    let url: URL
    let done: () -> Void

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        var done: () -> Void
        init(done: @escaping () -> Void) { self.done = done }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { done() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let v = SFSafariViewController(url: url)
        v.delegate = context.coordinator
        v.preferredControlTintColor = UIColor(Color.ting)
        return v
    }

    func updateUIViewController(_ v: SFSafariViewController, context: Context) { context.coordinator.done = done }
}
#endif
