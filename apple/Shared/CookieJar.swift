import Foundation
import Security
import TingCore

/// The cookies of the sites you signed in to, kept in the Keychain (one item per site) and handed
/// to the core as a Cookie header when it asks for a signed-in site's page. Only cookies: Ting
/// never sees or keeps a password (you type it into the site's own page in the sign-in sheet).
final class CookieJar: CookieSource, @unchecked Sendable {
    static let shared = CookieJar()

    struct Stored: Codable {
        var name: String
        var value: String
        var domain: String
        var path: String
        var expires: Date?
        var secure: Bool
    }

    private static let service = "com.cmlangseth.ting.cookies"
    private let lock = NSLock()
    /// site id -> its cookies (read from the Keychain once)
    private var cache: [String: [Stored]]?

    // MARK: CookieSource (called by the core, possibly on several threads)

    func cookieHeader(host: String) -> String? {
        let now = Date()
        let all = lock.withLock { loadedLocked() }
        var seen = Set<String>()
        var parts: [String] = []
        for cookies in all.values {
            for c in cookies where Self.domain(c.domain, matches: host) && (c.expires.map { $0 > now } ?? true) {
                if seen.insert(c.name).inserted { parts.append("\(c.name)=\(c.value)") }
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    // MARK: The app's side

    /// Whether this device is signed in to the site: it holds cookies for it that haven't run out.
    /// (The site's `login` is shared with the other devices; the cookies never leave this one.)
    func signedIn(_ site: Site) -> Bool {
        guard let host = URL(string: site.url)?.host else { return false }
        return cookieHeader(host: host) != nil
    }

    /// Keeps these cookies for the site (replacing what it had).
    func save(_ cookies: [HTTPCookie], for siteID: String) -> Bool {
        let stored = cookies.map {
            Stored(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path, expires: $0.expiresDate, secure: $0.isSecure)
        }
        guard let data = try? JSONEncoder().encode(stored) else { return false }
        return lock.withLock {
            var q = Self.query(siteID)
            SecItemDelete(q as CFDictionary)
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let ok = SecItemAdd(q as CFDictionary, nil) == errSecSuccess
            var all = loadedLocked()
            all[siteID] = ok ? stored : nil
            cache = all
            return ok
        }
    }

    func remove(_ siteID: String) {
        lock.withLock {
            SecItemDelete(Self.query(siteID) as CFDictionary)
            var all = loadedLocked()
            all[siteID] = nil
            cache = all
        }
    }

    /// The cookies for a host as a header (the app's own fetch of a signed-in piece).
    func header(forURL url: URL) -> String? {
        guard url.scheme == "https", let host = url.host else { return nil }
        return cookieHeader(host: host)
    }

    // MARK: Keychain

    private static func query(_ account: String?) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let account { q[kSecAttrAccount as String] = account }
        #if os(macOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }

    private func loadedLocked() -> [String: [Stored]] {
        if let cache { return cache }
        var q = Self.query(nil)
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        var all: [String: [Stored]] = [:]
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] {
            for item in items {
                guard let account = item[kSecAttrAccount as String] as? String,
                      let data = item[kSecValueData as String] as? Data,
                      let cookies = try? JSONDecoder().decode([Stored].self, from: data) else { continue }
                all[account] = cookies
            }
        }
        cache = all
        return all
    }

    // MARK: Domains

    /// RFC 6265 domain matching: ".example.com" (or "example.com") matches example.com and its subdomains.
    static func domain(_ domain: String, matches host: String) -> Bool {
        let d = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")), h = host.lowercased()
        return !d.isEmpty && (h == d || h.hasSuffix("." + d))
    }

    /// The part of a host that a site's sign-in cookies are set on: "www.nytimes.com" -> "nytimes.com",
    /// "www.thetimes.co.uk" -> "thetimes.co.uk". (A simple rule, not the public suffix list.)
    static func siteDomain(_ host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        let second = labels[labels.count - 2]
        let short = ["co", "com", "org", "net", "ac", "gov", "edu"].contains(second) && labels.last!.count == 2
        return labels.suffix(short ? 3 : 2).joined(separator: ".")
    }
}
