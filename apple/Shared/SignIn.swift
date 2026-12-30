import SwiftUI
import WebKit
import TingCore

/// The cookies a sign-in left in the web views' store, for one site.
@MainActor
enum SignInCookies {
    static func domain(of site: Site) -> String? {
        guard let host = URL(string: site.url)?.host ?? URL(string: site.listUrl)?.host else { return nil }
        return CookieJar.siteDomain(host)
    }

    static func cookies(for site: Site) async -> [HTTPCookie] {
        guard let d = domain(of: site) else { return [] }
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return all.filter { CookieJar.domain(d, matches: $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) }
    }

    /// Sign Out: the site's cookies leave the web views too.
    static func clear(for site: Site) {
        Task {
            let store = WKWebsiteDataStore.default().httpCookieStore
            for c in await cookies(for: site) { await store.deleteCookie(c) }
        }
    }
}

/// "Sign in…": the site's own page in a web view. You sign in there as in a browser (Ting never
/// sees the password); Done keeps the cookies the site set, in the Keychain.
struct SignInSheet: View {
    let site: Site
    var done: (Bool) -> Void
    @ObservedObject private var center = FeedCenter.shared
    @State private var saving = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(.orange).padding(8)
                }
                if let url = URL(string: site.url) {
                    SignInWebView(url: url)
                }
            }
            .navigationTitle("Sign in to \(site.name)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(false) } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView().controlSize(.small) } else { Button("Done") { Task { await finish() } } }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 640)
        #endif
    }

    private func finish() async {
        saving = true
        defer { saving = false }
        let cookies = await SignInCookies.cookies(for: site)
        guard !cookies.isEmpty else {
            problem = "The site hasn’t signed you in yet. Sign in on the page, then tap Done."
            return
        }
        if center.signedIn(site, cookies: cookies) { done(true) } else { problem = "Couldn’t keep the sign-in in the Keychain." }
    }
}

#if os(iOS)
private struct SignInWebView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: SignInWebView.configuration())
        w.load(URLRequest(url: url))
        return w
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
private struct SignInWebView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: SignInWebView.configuration())
        w.load(URLRequest(url: url))
        return w
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif

extension SignInWebView {
    static func configuration() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .default()
        return c
    }
}
