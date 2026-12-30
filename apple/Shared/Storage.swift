import Foundation

/// Where Ting keeps its library (a Lunta library: the pieces you open, their reading views,
/// tags by source) and its device-only state.
enum Storage {
    static let containerID = "iCloud.com.cmlangseth.ting"
    /// TODO(iCloud): turn on once the iCloud.com.cmlangseth.ting container is registered and the
    /// entitlements are in project.yml. Before that the library lives in Application Support.
    /// Moving an existing local library into iCloud is not written yet either.
    static let useICloud = false

    private static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Ting", isDirectory: true)
    }

    /// The library folder (blocks on the first iCloud call: off the main thread).
    static func libraryURL() -> URL {
        if useICloud, let c = FileManager.default.url(forUbiquityContainerIdentifier: containerID) {
            return c.appendingPathComponent("Documents/Library", isDirectory: true)
        }
        return support.appendingPathComponent("Library", isDirectory: true)
    }

    /// Validators, pauses and the latest problem: this device only.
    static var localURL: URL { support.appendingPathComponent("Local", isDirectory: true) }

    static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Ting", isDirectory: true)
    }

    /// One id per install, as Lunta's devices have (the library's change logs are per device).
    static var deviceID: String {
        let d = UserDefaults.standard
        if let id = d.string(forKey: "deviceID") { return id }
        #if os(macOS)
        let prefix = "ting-mac"
        #else
        let prefix = "ting-ios"
        #endif
        let id = "\(prefix)-\(UUID().uuidString.prefix(8).lowercased())"
        d.set(id, forKey: "deviceID")
        return id
    }
}
