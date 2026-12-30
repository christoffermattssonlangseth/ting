import Foundation

/// Where Ting keeps its library (a Lunta library: the pieces you open, their reading views,
/// tags by source, ting.json) and its device-only state.
///
/// The library is in iCloud Drive (the iCloud.com.cmlangseth.ting container's Documents/Library),
/// shared by the owner's Mac and iPhone as Lunta shares its own: each device writes its own change
/// log (ops/<device>.jsonl) and its own reading places (positions/<device>.json), so the folder is
/// sync-safe. Without iCloud (signed out, or a build without the entitlement) it is a local folder
/// in Application Support. Validators, pauses, cookies and caches never leave the device.
enum Storage {
    static let containerID = "iCloud.com.cmlangseth.ting"
    static let useICloud = true

    private static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Ting", isDirectory: true)
    }

    /// The library on this device when iCloud isn't used.
    static var localLibraryURL: URL { support.appendingPathComponent("Library", isDirectory: true) }

    /// The library folder in iCloud Drive, or nil when iCloud isn't available (blocks: off the main thread).
    static func iCloudURL() -> URL? {
        guard useICloud else { return nil }
        return FileManager.default.url(forUbiquityContainerIdentifier: containerID)?
            .appendingPathComponent("Documents/Library", isDirectory: true)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var resolved: (url: URL, inCloud: Bool)?

    /// Works out where the library is (once): iCloud when it's available, moving a library this
    /// device kept locally into it the first time; else the local folder. Blocks on the first iCloud
    /// call and while moving: off the main thread.
    @discardableResult
    static func resolve(report: (String) -> Void = { _ in }) -> (url: URL, inCloud: Bool) {
        lock.lock(); let r = resolved; lock.unlock()
        if let r { return r }
        let result: (url: URL, inCloud: Bool)
        if let cloud = iCloudURL() {
            try? FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
            if CloudLibrary.hasLogs(localLibraryURL) {
                report("Moving your library into iCloud…")
                CloudLibrary.moveLocalLibrary(from: localLibraryURL, to: cloud,
                                              backup: support.appendingPathComponent("Library before iCloud", isDirectory: true))
            }
            result = (cloud, true)
        } else {
            result = (localLibraryURL, false)
        }
        lock.lock(); resolved = result; lock.unlock()
        return result
    }

    /// The library folder (after `resolve`; resolves it if not yet, which blocks).
    static func libraryURL() -> URL { resolve().url }

    /// True when the library is in iCloud Drive (files may have to be downloaded before reading).
    static var inCloud: Bool { resolve().inCloud }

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
