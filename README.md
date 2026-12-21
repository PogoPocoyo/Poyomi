# Poyomi

A personal library for iPhone and iPad — books, manga, manhwa and manhua in one place. Written natively in SwiftUI, dark and typographic, with motion that follows your fingers.

**Download:** grab `Poyomi-unsigned.ipa` from the [latest release](https://github.com/PogoPocoyo/Poyomi/releases/tag/latest). It's unsigned: sign and install it with Feather, Sideloadly or AltStore using your own certificate. Requires iOS 17 or later.

## Features

### Find and organise series

- **Discover** — Install Aidoku-compatible `.aix` sources from community repositories or add your own repository URL. Browse featured series, rankings and latest chapters where the source provides them.
- **Search across sources** — Search by title, tags or both. Matching titles appear together so you can choose where to read. Hold a tag to exclude it on sources that support exclusions, or tap a genre on a series page to find similar titles.
- **Library** — Pick up a recent read from the cover carousel. Switch between covers and a list, filter by status, favourites or shelf, and combine tags to show titles matching all of them.
- **Smart shelves** — Choose **New Smart Shelf** from the Library menu. Combine reading status, favourites, tag, minimum rating, days inactive and unread chapter limits. For a binge shelf, set the minimum to 20 unread chapters. Edit the rules from the same menu.
- **Switch sources** — Choose **Migrate to Another Source…** to preview which read chapters match and which are missing. Poyomi keeps your shelves, notes and sessions and transfers progress for matching chapters.

### Keep up with releases

- **Translation groups** — Tap the sliders beside **Chapters** to rank groups for a series. Poyomi shows one release for each volume, chapter number and language by default. Turn off **Hide duplicate chapters** to see all translations. Unnumbered chapters stay separate. Add the series to your library to keep its preferences.
- **Chapter updates** — Check the updates feed, sort by unread chapters or pull to refresh. Enable notifications or automatic downloads for new chapters. Background checks run when iOS allows them.
- **Offline reading** — Queue chapters and open downloaded chapters without a connection. The queue survives restarts. In **Settings → Downloads & storage**, manage downloads, limit the image cache or restrict downloads to Wi-Fi.

### Customise the reader

- **Continuous reading** — Scroll or swipe into the next chapter in vertical and paged modes. Poyomi starts loading it within five pages of the end, using a download when available. Locked or unavailable chapters retain manual navigation. Disable **Continuous reading** in reader settings to stop at every chapter.
- **Vertical scrolling** — Scroll through webtoons by hand or set an auto-scroll speed.
- **Paged reading** — Read right to left or left to right with curl, slide or fade transitions. Enable two-page spreads in landscape or all orientations. Covers and wide pages stay on their own.
- **Controls** — Pinch or double-tap to zoom, scrub through pages, skip chapters and reverse the tap zones. Keep the screen awake while a chapter is open.
- **Image quality** — Adjust page fit, trim plain black or white margins and apply display filters. **Sharpen pages** uses Real-ESRGAN on your device to upscale low-resolution scans while you read. Set defaults for the library or override fit, cropping and sharpening per series.

### Track your reading

- **History** — Browse by day and tap an entry to return to the saved page. If you finished the chapter, resume at the next one.
- **Reading Desk** — Log pages, see your last seven days of activity and choose what to read next. The session timer estimates time remaining from your pace.
- **Profile and Insights** — Set a yearly goal, follow your streak and review pages, hours and monthly activity. Finished chapters count as reading sessions. Keep ratings, notes and quotes alongside your reading log.
- **Appearance** — Choose an accent colour, tint backgrounds with cover art and optionally put Insights in the tab bar. Choose Calm motion to reduce parallax, cover animations and page curls.

### Privacy and backups

- **Incognito** — Turn it on from Library to read without adding history or changing your saved progress.
- **App lock** — Require Face ID, Touch ID or your device passcode when you return to Poyomi.
- **Backups** — Export a JSON backup or schedule daily or weekly backups in Files. Backups include covers, settings, source details and repositories. Import merges progress and asks before reinstalling missing sources. Downloaded chapters are excluded.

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
