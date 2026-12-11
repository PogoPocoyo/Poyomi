#!/usr/bin/env bash
# Builds Poyomi for the simulator, launches a few states and captures screenshots.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/Release/Screenshots}"
DERIVED="$ROOT/build/sim"
mkdir -p "$OUT"
UDID="$(python3 "$ROOT/scripts/select-simulator.py")"
xcodebuild -project "$ROOT/Poyomi.xcodeproj" -scheme Poyomi -configuration Debug -sdk iphonesimulator \
  -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO build -quiet
APP="$DERIVED/Build/Products/Debug-iphonesimulator/Poyomi.app"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4 || true
xcrun simctl install "$UDID" "$APP"
BUNDLE=com.pogopocoyo.poyomi

shot() {
  local name="$1" wait="$2"; shift 2
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$UDID" "$BUNDLE" "$@" >/dev/null
  sleep "$wait"
  xcrun simctl io "$UDID" screenshot "$OUT/$name.png" >/dev/null
  echo "captured $name"
}

shot 00-empty 4
shot 01-library 14 -PoyomiDemo
shot 02-desk 5 -PoyomiDemo -PoyomiTab desk
shot 03-insights 5 -PoyomiDemo -PoyomiTab insights
shot 04-detail 5 -PoyomiDemo -PoyomiOpenBook 3
shot 05-detail-reading 5 -PoyomiDemo -PoyomiOpenBook 0
# The search sheet before typing: recent searches or suggestions, and which sources it covers.
shot 06-search-idle 40 -PoyomiDemo -PoyomiInstallSource multi.mangadex -PoyomiSearchSheet
shot 07-discover-empty 4 -PoyomiDemo -PoyomiTab discover
# Real Aidoku sources through the Rust engine (live sites). Discover opens on each source's home page. Installed in the order a user might add them, so later
# launches run with several sources installed and exercise switching between them.
shot 08-discover-comix 50 -PoyomiDemo -PoyomiTab discover -PoyomiInstallSource en.comix
shot 09-discover-weebcentral 40 -PoyomiDemo -PoyomiTab discover -PoyomiInstallSource en.weebcentral
shot 10-discover-mangadex 40 -PoyomiDemo -PoyomiTab discover -PoyomiInstallSource multi.mangadex
shot 11-series-comix 40 -PoyomiDemo -PoyomiTab discover -PoyomiInstallSource en.comix -PoyomiOpenFirstSeries
shot 12-reader-mangadex 45 -PoyomiDemo -PoyomiTab discover -PoyomiInstallSource multi.mangadex -PoyomiListingIndex 1 -PoyomiOpenFirstSeries -PoyomiOpenReader
shot 13-see-all-mangadex 40 -PoyomiDemo -PoyomiTab discover -PoyomiInstallSource multi.mangadex -PoyomiOpenSeeAll
shot 14-see-all-comix 40 -PoyomiDemo -PoyomiTab discover -PoyomiInstallSource en.comix -PoyomiOpenSeeAll
# New-chapter updates feed (demo library has no series, so this shows the feed's header, notification toggle and empty state).
shot 15-updates 5 -PoyomiDemo -PoyomiOpenUpdates
# Global search across the sources installed above (MangaDex selected, so its row comes first); sources answer one by one.
shot 16-global-search 60 -PoyomiDemo -PoyomiTab discover -PoyomiInstallSource multi.mangadex -PoyomiGlobalSearch "one piece"
# Settings page: reader defaults, library, updates, storage, sources, backup and about.
shot 17-settings 5 -PoyomiDemo -PoyomiOpenSettings
# The tab bar's search sheet searching every installed source (MangaDex installed above); one row per title.
shot 18-search-sheet 60 -PoyomiDemo -PoyomiInstallSource multi.mangadex -PoyomiSearchSheet "frieren"
# Searching by tag: every installed source's genre filter, merged into one list of titles with the tag.
shot 19-tag-search 60 -PoyomiDemo -PoyomiInstallSource multi.mangadex -PoyomiSearchSheet -PoyomiSearchTags "Romance"
# The idle search sheet with a recent search longer than the screen: it must truncate, with the sheet still in bounds.
shot 20-search-long-recent 40 -PoyomiDemo -PoyomiInstallSource multi.mangadex -PoyomiSeedRecentSearch "The Girls Who Traumatized Me Keep Glancing at Me, but Alas, It's Too Late" -PoyomiSearchSheet
# Discover narrowed to one source's own tags, under its search field.
shot 21-discover-tags 50 -PoyomiDemo -PoyomiTab discover -PoyomiInstallSource multi.mangadex -PoyomiDiscoverTags "Romance"

# Optional screen recording of the library re-deal animation (RECORD_VIDEO=1).
if [ -n "${RECORD_VIDEO:-}" ]; then
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  xcrun simctl io "$UDID" recordVideo --codec=h264 --force "$OUT/../poyomi-preview.mp4" >/dev/null 2>&1 &
  REC=$!
  sleep 1
  xcrun simctl launch "$UDID" "$BUNDLE" -PoyomiDemo -PoyomiCycleFilters >/dev/null
  sleep 12
  kill -INT "$REC" 2>/dev/null || true
  wait "$REC" 2>/dev/null || true
fi
xcrun simctl spawn "$UDID" log show --last 15m --info --debug --style compact \
  --predicate 'subsystem == "com.pogopocoyo.poyomi"' > "$OUT/../sources.log" 2>/dev/null || true
echo "---- source operations (os.Logger, com.pogopocoyo.poyomi) ----"
tail -150 "$OUT/../sources.log" 2>/dev/null || true
