# Ting

A free iPhone and Mac reader for opinion pieces, with Lunta’s reading view, highlights, read-aloud and AI summaries.

## Core

The Cargo workspace contains `core/` (`ting-core`). It uses the sibling checkout at `../karolinska/projects/Lunta-wt-readerkit/core`. Lunta’s default features are off. Ting enables `convert` for the public HTML and XML parsers. Keep `Cargo.lock` for reproducible offline builds.

Run `cargo test --offline -p ting-core` from the workspace root. The tests use recorded responses from `core/src/testdata/opinion/` and record request spacing without sleeping.

## Swift

With Xcode, the three arm64 Rust targets and cached crates installed, run `scripts/build-core.sh`. Add the local package at `apple/TingCore` to the app. Its `TingCore` and `LuntaCore` products share one `TingCoreFFI.xcframework` containing both Rust crates. Use the package’s copy of LuntaCore throughout the app.

```swift
import LuntaCore
import TingCore

let library = try Library.open(root: root, cacheDir: cache, deviceId: deviceID)
let feed = Feed(library: library, libraryDir: root, localDir: local)
```

- Use `view`, `item`, `setSource` and `dismiss` to display and manage the feed. On first open, call `run` if `lastRun` is nil. Afterwards, use `isDue` for daily refresh or `run` for a manual refresh. Times use Unix milliseconds and minutes east of UTC. The morning refresh starts at 07:00 local time, with a two-hour delay on phones.
- Use `itemMeta` for DOI pieces. Otherwise add the link as a web page. After adding to the library, call `filed(key:id:)` to record the paper ID and tag it by source.
- `addSite(url:)` discovers an RSS or Atom feed, falling back to same-host article links. Run it and `run` off the main thread. The next refresh finds the pieces. Use `listSites`, `setSource`, `setLogin` and `removeSite` with the returned site ID.
- Install a thread-safe `CookieSource` with `setCookieSource(source:)`. Its `cookieHeader(host:)` returns a header value or nil. Only signed-in sites request cookies, limited to the original HTTPS origin. Their pieces carry `subscription`. Setting login to false removes those pieces until the next free check.

Feed settings, history and items live in `<library>/ting.json`. Validators, 4xx pauses and the latest error stay in `<local>/ting-local.json`. The app owns the cookies.
