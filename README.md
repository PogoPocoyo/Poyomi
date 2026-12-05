# Poyomi

A personal library for iPhone and iPad — books, manga, manhwa and manhua in one place. Written natively in SwiftUI, dark and typographic, with motion that follows your fingers.

**Download:** grab `Poyomi-unsigned.ipa` from the [latest release](https://github.com/PogoPocoyo/Poyomi/releases/tag/latest). It's unsigned: sign and install it with Feather, Sideloadly or AltStore using your own certificate. Requires iOS 17 or later.

## Features

- **Library**: a collapsing parallax title, a 3D "pick up where you left off" cover-flow with reflections, and a glass filter lens (status, comics, favourites, your shelves). Covers flip and deal in whenever you change the filter, sort or layout, and tilt as they scroll. Long-press a cover for quick actions.
- **Manga, manhwa & manhua via Aidoku sources**: install Aidoku-compatible `.aix` sources from community repositories (or add your own repository URL), browse their listings, search, open series, add them to your library and read. Runs real Aidoku packages in a Rust/Wasm engine (`engine/`).
- **Source home pages**: sources that provide one (Comix, Weeb Central, MangaDex…) open on their own home page in Discover — featured carousels, latest-chapter lists, rows with "See all", ranked lists, banners and filter shortcuts — with the source's listings as tabs beside it.
- **Reader**: vertical webtoon scroll, or paged right-to-left / left-to-right with pinch and double-tap zoom. Controls hide automatically, there's a page scrubber and chapter skipping, and pages load in priority order around your position. Finished chapters count as reading sessions, so stats and streaks include comics. **Sharpen pages** upscales low-resolution scans with an on-device AI model (Real-ESRGAN's anime model on the Neural Engine): the page shows at once and the sharp version fades in a moment later. Turn it on in the reader's settings for a series, or for every series in Settings.
- **One search for every source**: the tab bar's search button searches all installed sources at once. A title found on several sources is one row; tap it and pick the source to read from.
- **Book page**: a cover you can tilt in 3D with a sliding glare, a backdrop tinted from the cover's colours, status switcher, progress ring, rating, description, subjects, shelves, notes and quotes, and a reading log.
- **Reading desk**: a carousel of what you're reading with 3D page-flip scrolling, quick page logging, a 7-day activity chart, your streak and an "Up next" row.
- **Reading sessions**: a full-screen timer that keeps the screen awake and estimates time left from your own pace.
- **Insights**: a yearly goal ring with pace, pages and hours read, pages-by-month chart, library breakdown and most-shelved authors.
- **Your data stays on the device**: export and import a full JSON backup (covers, sources, repositories and settings included; importing merges reading progress and reinstalls missing sources), turn on daily or weekly automatic backups that appear in the Files app, or load a sample library.

## Repository layout

```
Poyomi/            iOS app (SwiftUI), generated into an Xcode project by XcodeGen
  project.yml      XcodeGen spec
  Sources/         App, Model, Design, Views (+ Views/Discover), Sources (Aidoku bridge), Bridge
  Resources/       Asset catalog
  scripts/         Simulator screenshot capture
engine/            Rust Aidoku source engine (Wasmi + Boa), built as a static library
tools/upscaler/    Converts Real-ESRGAN's anime weights into the bundled Core ML model
scripts/           build-engine.sh — Xcode build phase that compiles the engine for the active SDK
.github/workflows/ ios.yml — builds the unsigned IPA and publishes it as a release
```

## How sources work

```
SwiftUI views ──► SourceManager (@MainActor)
                    │  repositories, install/update/remove, metadata/home/list/search/details/pages/image
                    ▼
                 SourceEngine ── one dedicated thread ──► poyomi_engine_request (Rust, engine/)
                                                            │ runs the source's main.wasm in Wasmi
                                                            ▼
                 SourceHost ◄── host callback ── network requests, hidden WKWebViews, cookies
```

- Installed sources live in `Application Support/Sources/<hash>`; images are cached in `Caches/SourceImages`.
- Cookies from the in-app website view (globe button) are copied to the networking stack, so Cloudflare-style checks can be solved once and reused.
- Poyomi doesn't ship or host any sources or content. 18+ sources stay hidden unless enabled.

## Building

The **Poyomi IPA** workflow (`.github/workflows/ios.yml`) runs on macOS with Xcode 26.2. It compiles the Rust engine (cached between runs), builds an unsigned Release app for arm64 devices, packages `Payload/Poyomi.app` as an IPA, captures simulator screenshots, uploads them as a workflow artifact and publishes the IPA to the `latest` release.

To build locally on a Mac:

```sh
brew install xcodegen
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
cd Poyomi && xcodegen generate && open Poyomi.xcodeproj
```

Bundle identifier: `com.pogopocoyo.poyomi`.

### Launch arguments (demos and screenshots)

| Argument | Effect |
| --- | --- |
| `-PoyomiDemo` | Use a separate demo library seeded with sample books |
| `-PoyomiTab library\|discover\|desk\|insights` | Start on a tab |
| `-PoyomiOpenBook N` | Open the Nth book |
| `-PoyomiSearchSheet ["query"]` | Open the search sheet, optionally searching (after `-PoyomiInstallSource`, once installed) |
| `-PoyomiInstallSource multi.mangadex` | Install a source from the default repositories and select it |
| `-PoyomiListingIndex N` | With the above, use the source's Nth listing |
| `-PoyomiOpenFirstSeries` | With the above, open the first series in that listing |
| `-PoyomiOpenSeeAll` | With `-PoyomiInstallSource`, open the first home section's "See all" page |
| `-PoyomiOpenReader` | With the above, open the reader at the first chapter |
| `-PoyomiCycleFilters` | Cycle library filters (to record the deal-in animation) |

## Licence

GPL-3.0-or-later — see [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md) for bundled third-party licences.
