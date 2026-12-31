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

/// What the sign-in page looked like while it was open: whether a sign-in was seen at all. Any site
/// sets cookies (a consent banner's, a visitor count's), so cookies alone don't say you signed in.
/// The script only tells whether there is a sign-in field or address, never what is in it.
@MainActor
final class SignInWatch: NSObject, WKScriptMessageHandler {
    private(set) var sawSignIn = false
    weak var webView: WKWebView?

    private static let field = """
        Array.from(document.querySelectorAll('input[type=password], input[autocomplete="one-time-code"]'))
          .some(function (e) { return e.offsetParent !== null; })
        """
    private static let script = """
        (function () {
          var at = /(log|sign)[-_]?(in|on)|logga-?in|logg-?inn|oauth|sso|konto|account/i.test(location.hostname + location.pathname);
          var said = false;
          function look() {
            if (said || !(at || \(field))) return;
            said = true;
            window.webkit.messageHandlers.signin.postMessage(true);
          }
          look();
          new MutationObserver(look).observe(document.documentElement, { childList: true, subtree: true, attributes: true });
        })();
        """

    func configuration() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .default()
        // out of the page's own scripts' reach
        c.userContentController.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentEnd,
                                                           forMainFrameOnly: false, in: .defaultClient))
        c.userContentController.add(self, contentWorld: .defaultClient, name: "signin")
        return c
    }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { sawSignIn = true }

    /// A password or code is still being asked for.
    func stillAsking() async -> Bool {
        guard let webView else { return false }
        return (try? await webView.evaluateJavaScript(Self.field, in: nil, contentWorld: .defaultClient)) as? Bool ?? false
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
    @State private var watch = SignInWatch()
    /// Done, but no sign-in was seen.
    @State private var unsure = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(.orange).padding(8)
                }
                if let url = URL(string: site.url) {
                    SignInWebView(url: url, watch: watch)
                }
            }
            .navigationTitle("Sign in to \(site.name)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(false) } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView().controlSize(.small) } else { Button("Done") { Task { await finish(sure: false) } } }
                }
            }
            .alert("Have you signed in?", isPresented: $unsure) {
                Button("Yes, I’m Signed In") { Task { await finish(sure: true) } }
                Button("Not Yet", role: .cancel) {}
            } message: {
                Text("Ting didn’t see a finished sign-in to \(site.name). If you go on without one, pieces for subscribers open cut short.")
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 640)
        #endif
    }

    private func finish(sure: Bool) async {
        saving = true
        defer { saving = false }
        let cookies = await SignInCookies.cookies(for: site)
        guard !cookies.isEmpty else {
            problem = "The site hasn’t signed you in yet. Sign in on the page, then tap Done."
            return
        }
        if !sure {
            let asking = await watch.stillAsking()
            if asking || !watch.sawSignIn { unsure = true; return }
        }
        if center.signedIn(site, cookies: cookies) { done(true) } else { problem = "Couldn’t keep the sign-in in the Keychain." }
    }
}

#if os(iOS)
private struct SignInWebView: UIViewRepresentable {
    let url: URL
    let watch: SignInWatch
    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: watch.configuration())
        watch.webView = w
        w.load(URLRequest(url: url))
        return w
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
private struct SignInWebView: NSViewRepresentable {
    let url: URL
    let watch: SignInWatch
    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: watch.configuration())
        watch.webView = w
        w.load(URLRequest(url: url))
        return w
    }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
