<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/logo-mac-dark.svg">
    <img src="design/logo-mac.svg" width="180" alt="Ting’s logo: a ring of stones, one stepping forward to speak">
  </picture>
</p>

# Ting

A free iPhone, iPad and Mac reader for opinion pieces. A *ting* was the old Norse assembly where matters were argued out.

Ting gathers opinion pieces from newspapers and journals into one feed and opens them in a calm reading view. It shows free-to-read pieces by default.

- **Sources:** The Guardian, Fokus, Dagens industri, NRK Ytring, VG, Aftenposten, SvD, Aftonbladet, Nature, Science and Cell. Turn each on or off, and show all or just one in the feed.
- **AI, in one tap:** AI as Normal Technology, One Useful Thing, Hyperdimensional and Tech Policy Press. Off until you turn the group on.
- **Any other site:** add it by address. Ting finds its feed, or watches the page for new links.
- **Your subscriptions:** sign in on the site's own page. Ting never sees the password; the site's cookies stay in the device's Keychain.
- **Reading:** highlights and notes with undo, find, themes, text size, and scrolling or turning pages.
- **Library:** pieces saved for later (fetched at once, to read without a network), the ones you opened, and all your highlights and notes, with search. The feed drops a piece after ten days; the library keeps it.
- **Listen:** pieces read aloud, also with the iPhone's screen locked.
- **Summaries:** what the writer argues, in the piece's own language, made on the device with Apple Intelligence.
- **Sync:** the library is kept in your iCloud Drive and shared by your devices.

**Status:** early development (0.1.0), not released. Building needs a checkout of [Lunta](https://github.com/christoffermattssonlangseth/lunta) with its `LuntaReaderKit` package (branch `readerkit`, not published yet) at `../karolinska/projects/Lunta-wt-readerkit`.

## Build

You need Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and Rust with the targets `aarch64-apple-ios`, `aarch64-apple-ios-sim` and `aarch64-apple-darwin`.

```sh
cargo fetch --locked      # once: the scripts build offline
scripts/build-core.sh     # the Rust core as a Swift package
cd apple && xcodegen      # makes Ting.xcodeproj
open Ting.xcodeproj       # schemes TingiOS and TingMac
```

To run it on a device, set your own development team, bundle IDs and iCloud container in `apple/project.yml` and `apple/Shared/Storage.swift`.

## Tests

```sh
cargo test --offline -p ting-core   # the feed, on recorded responses
scripts/test-cloud-move.sh          # moving a local library into iCloud
```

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

- Use `view`, `item`, `setSource` and `dismiss` to display and manage the feed. On first open, call `run` if `lastRun` is nil. Afterwards, use `isDue` for daily refresh or `run` for a manual refresh. A run saves each source’s pieces as soon as that source is done, and sets `lastRun` when all are; if it is nil, run again. Times use Unix milliseconds and minutes east of UTC. The morning refresh is due from 07:00 local time. `undoDismiss` puts back a piece dismissed since the app started.
- Use `itemMeta` for DOI pieces. Otherwise add the link as a web page. After adding to the library, call `filed(key:id:)` to record the paper ID and tag it by source.
- `addSite(url:)` discovers an RSS or Atom feed, falling back to same-host article links. Run it and `run` off the main thread. The next refresh finds the pieces. Use `listSites`, `setSource`, `setLogin` and `removeSite` with the returned site ID.
- Install a thread-safe `CookieSource` with `setCookieSource(source:)`. Its `cookieHeader(host:)` returns a header value or nil. Only signed-in sites request cookies, limited to the original HTTPS origin. Their pieces carry `subscription`. Setting login to false removes those pieces until the next free check.

Feed settings, history and items live in `<library>/ting.json`. Validators, 4xx pauses and the latest error stay in `<local>/ting-local.json`. The app owns the cookies.

## App

`apple/project.yml` (XcodeGen) makes `TingiOS` (iPhone and iPad, iOS 18) and `TingMac` (macOS 15). Run `cd apple && xcodegen` and open `Ting.xcodeproj`. Paper2EpubKit comes by path from `../karolinska/projects/Lunta-wt-readerkit/apple/Paper2EpubKit`.

- The feed is home (`Shared/FeedView.swift`); `Shared/FeedCenter.swift` opens the library and the `Feed`, refreshes and opens pieces (by DOI through the core, else the page as an EPUB through Paper2EpubKit).
- Sign-in (`Shared/SignIn.swift`, `Shared/CookieJar.swift`): the site's own page in a web view; Done keeps that site's cookies in the Keychain and turns on its login. `CookieJar` is the core's `CookieSource`. No password is read or kept.
- `ReaderHost` (`Shared/Reader.swift`) shows a piece in LuntaReaderKit's reading view.
- The library lives in iCloud Drive (`iCloud.com.cmlangseth.ting`, Documents/Library), shared by the Mac and iPhone as Lunta shares its own; without iCloud it is in Application Support. A library kept locally before is moved in once (copied, checked, then removed). `scripts/test-cloud-move.sh` tests the move. `Shared/Storage.swift`, `Shared/CloudLibrary.swift`.
- `scripts/make-icon.py` draws the logo (`design/`) and the app icons: a ting seen from above, one stone stepping forward to speak.

## Licence

MIT, see [LICENSE](LICENSE).
