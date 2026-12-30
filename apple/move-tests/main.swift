import Foundation

// Tests of the one-time move of a local library into iCloud (Shared/CloudLibrary.swift), on plain
// folders: run scripts/test-cloud-move.sh. iCloud's own downloads aren't covered.

/// Stands in for the app's Storage, which needs the iCloud container.
enum Storage { static var inCloud: Bool { false } }

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("ting-move-\(UUID().uuidString)")
var failures = 0

func url(_ p: String) -> URL { root.appendingPathComponent(p) }
func put(_ p: String, _ text: String) throws {
    try fm.createDirectory(at: url(p).deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url(p), atomically: true, encoding: .utf8)
}
func get(_ p: String) -> String? { try? String(contentsOf: url(p), encoding: .utf8) }
func has(_ p: String) -> Bool { fm.fileExists(atPath: url(p).path) }
func check(_ name: String, _ ok: Bool) {
    print(ok ? "ok  " : "FAIL", name)
    if !ok { failures += 1 }
}
/// The move as the app starts it; true when there was something to move.
@discardableResult
func move(_ c: String) -> Bool {
    var started = false
    CloudLibrary.moveIfNeeded(from: url("\(c)/local"), to: url("\(c)/cloud"), backup: url("\(c)/backup")) { _ in started = true }
    return started
}

do {
    try put("plain/local/ops/d1.jsonl", "1\n2\n")
    try put("plain/local/ting.json", "{}")
    try put("plain/local/papers/x y/å.epub", "book")
    move("plain")
    check("every file is moved", get("plain/cloud/ops/d1.jsonl") == "1\n2\n"
          && get("plain/cloud/papers/x y/å.epub") == "book" && get("plain/cloud/ting.json") == "{}")
    check("then the local library is removed", !has("plain/local"))

    // sources chosen or pieces dismissed, no piece opened: no change log yet
    for d in ["ops", "papers"] { try fm.createDirectory(at: url("feed/local/\(d)"), withIntermediateDirectories: true) }
    try put("feed/local/ting.json", "mine")
    move("feed")
    check("ting.json alone is moved", get("feed/cloud/ting.json") == "mine" && !has("feed/local"))

    try put("feed2/local/ting.json", "mine")
    try put("feed2/cloud/ting.json", "theirs")
    move("feed2")
    check("ting.json alone, iCloud has one: iCloud's stays, the local one is kept aside",
          get("feed2/cloud/ting.json") == "theirs" && get("feed2/backup/ting.json") == "mine" && !has("feed2/local"))

    check("no local library: nothing to move", !move("none"))
    try fm.createDirectory(at: url("empty/local/ops"), withIntermediateDirectories: true)
    try put("empty/local/.DS_Store", "x")
    check("empty folders and hidden files: nothing to move", !move("empty") && !has("empty/cloud"))

    try put("logs/local/ops/d1.jsonl", "1\n2\n")
    try put("logs/cloud/ops/d1.jsonl", "2\n3")
    move("logs")
    check("a log in both is joined, each line once", get("logs/cloud/ops/d1.jsonl") == "2\n3\n1\n" && !has("logs/local"))

    try put("locked/local/ops/d1.jsonl", "1\n")
    try put("locked/local/papers/p/f", "f")
    try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: url("locked/local/papers/p").path)
    move("locked")
    check("a folder that can't be read: the local library stays", has("locked/local/ops/d1.jsonl") && !has("locked/cloud/papers/p/f"))
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url("locked/local/papers/p").path)
    move("locked")
    check("the next start finishes the move", get("locked/cloud/papers/p/f") == "f" && !has("locked/local"))
} catch { check("set up: \(error)", false) }

try? fm.removeItem(at: root)
print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
