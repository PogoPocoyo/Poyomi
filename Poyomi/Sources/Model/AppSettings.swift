import Foundation
import SwiftUI

/// App-level preferences that aren't reader defaults. Values live in `UserDefaults`; views bind to the same keys
/// with `@AppStorage`, models read them through these accessors.
enum AppSettings {
    static let downloadsWifiOnlyKey = "downloads.wifiOnly"
    static let imageCacheLimitKey = "imageCache.limit"
    static let reduceMotionKey = "appearance.reduceMotion"
    /// Insights gets its own tab (off by default; the Library's profile button always opens it).
    static let insightsTabKey = "appearance.insightsTab"
    /// The main tabs' background takes its colour from the highlighted book (on by default).
    static let coverTintKey = "appearance.coverTint"
    /// Labels under the tab bar icons (on by default).
    static let tabLabelsKey = "appearance.tabLabels"
    /// The app's accent colour, an `AccentChoice` raw value.
    static let accentKey = "appearance.accent"
    static let libraryGridKey = "libraryGrid"
    static let librarySortKey = "librarySort"
    static let autoBackupFrequencyKey = "backup.frequency"
    static let autoBackupKeepKey = "backup.keep"
    /// Seconds since 1970, so `@AppStorage` can read it as a `Double`; 0 means never.
    static let lastAutoBackupKey = "backup.lastAuto"
    /// Recent global-search queries, newest first, one per line, so `@AppStorage` can bind to a plain string.
    static let recentSourceSearchesKey = "search.recentSources"
    static let recentSourceSearchLimit = 8

    /// Chapter downloads wait for Wi-Fi (or a wired connection) instead of using mobile data.
    static var downloadsWifiOnly: Bool {
        get { UserDefaults.standard.bool(forKey: downloadsWifiOnlyKey) }
        set { UserDefaults.standard.set(newValue, forKey: downloadsWifiOnlyKey) }
    }

    static var imageCacheLimit: ImageCacheLimit {
        get { imageCacheLimit(in: .standard) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: imageCacheLimitKey) }
    }

    static func imageCacheLimit(in defaults: UserDefaults) -> ImageCacheLimit {
        guard defaults.object(forKey: imageCacheLimitKey) != nil else { return .default }
        return ImageCacheLimit(rawValue: defaults.integer(forKey: imageCacheLimitKey)) ?? .default
    }

    static var reduceMotion: ReduceMotionSetting {
        get { reduceMotion(in: .standard) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: reduceMotionKey) }
    }

    static func reduceMotion(in defaults: UserDefaults) -> ReduceMotionSetting {
        defaults.string(forKey: reduceMotionKey).flatMap(ReduceMotionSetting.init(rawValue:)) ?? .system
    }

    /// The library shows covers (true, the default) or a list.
    static func libraryGrid(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: libraryGridKey) == nil ? true : defaults.bool(forKey: libraryGridKey)
    }

    static func librarySort(in defaults: UserDefaults) -> LibrarySort {
        defaults.string(forKey: librarySortKey).flatMap(LibrarySort.init(rawValue:)) ?? .recent
    }

    static var autoBackupFrequency: AutoBackupFrequency {
        get { UserDefaults.standard.string(forKey: autoBackupFrequencyKey).flatMap(AutoBackupFrequency.init(rawValue:)) ?? .off }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: autoBackupFrequencyKey) }
    }

    /// How many automatic backups to keep; one of `AutoBackup.keepOptions`.
    static var autoBackupKeep: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: autoBackupKeepKey)
            return AutoBackup.keepOptions.contains(stored) ? stored : AutoBackup.defaultKeep
        }
        set { UserDefaults.standard.set(newValue, forKey: autoBackupKeepKey) }
    }

    static func recentSourceSearches(from raw: String) -> [String] {
        raw.split(separator: "\n").map(String.init)
    }

    /// Remembers a query at the front of the list (moving it if already there), keeping the newest few.
    static func rememberSourceSearch(_ query: String) {
        let cleaned = query.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let defaults = UserDefaults.standard
        var list = recentSourceSearches(from: defaults.string(forKey: recentSourceSearchesKey) ?? "")
        list.removeAll { $0.caseInsensitiveCompare(cleaned) == .orderedSame }
        list.insert(cleaned, at: 0)
        defaults.set(list.prefix(recentSourceSearchLimit).joined(separator: "\n"), forKey: recentSourceSearchesKey)
    }

    static func forgetSourceSearch(_ query: String) {
        let defaults = UserDefaults.standard
        let list = recentSourceSearches(from: defaults.string(forKey: recentSourceSearchesKey) ?? "").filter { $0 != query }
        defaults.set(list.joined(separator: "\n"), forKey: recentSourceSearchesKey)
    }

    static func clearSourceSearches() {
        UserDefaults.standard.removeObject(forKey: recentSourceSearchesKey)
    }

    /// When a backup was last written to the Backups folder, automatically or with "Back up now".
    static var lastAutoBackup: Date? {
        get {
            let seconds = UserDefaults.standard.double(forKey: lastAutoBackupKey)
            return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        }
        set { UserDefaults.standard.set(newValue?.timeIntervalSince1970 ?? 0, forKey: lastAutoBackupKey) }
    }
}

/// How large the online image cache may grow before the least recently used images are removed.
/// Raw values are megabytes so `@AppStorage` can store them; 0 means no limit.
enum ImageCacheLimit: Int, CaseIterable, Identifiable {
    case off = 0
    case mb250 = 250
    case mb500 = 500
    case gb1 = 1000
    case gb2 = 2000

    static let `default` = ImageCacheLimit.gb1

    var id: Int { rawValue }

    /// Decimal units, matching how `Format.bytes` shows sizes. Nil when there's no limit.
    var bytes: Int64? {
        self == .off ? nil : Int64(rawValue) * 1_000_000
    }

    var title: String {
        switch self {
        case .off: "Off"
        case .mb250: "250 MB"
        case .mb500: "500 MB"
        case .gb1: "1 GB"
        case .gb2: "2 GB"
        }
    }
}

/// Accent colours to pick from in Settings → Appearance. Amber is the original.
enum AccentChoice: String, CaseIterable, Identifiable {
    case amber, coral, rose, lavender, sky, mint, lime

    var id: String { rawValue }

    var title: String { rawValue.capitalized }

    var color: Color {
        switch self {
        case .amber: Color(red: 0.925, green: 0.733, blue: 0.459)
        case .coral: Color(red: 0.965, green: 0.522, blue: 0.420)
        case .rose: Color(red: 0.957, green: 0.533, blue: 0.682)
        case .lavender: Color(red: 0.690, green: 0.600, blue: 0.965)
        case .sky: Color(red: 0.420, green: 0.714, blue: 0.965)
        case .mint: Color(red: 0.459, green: 0.859, blue: 0.698)
        case .lime: Color(red: 0.722, green: 0.871, blue: 0.392)
        }
    }

    static var current: AccentChoice {
        UserDefaults.standard.string(forKey: AppSettings.accentKey).flatMap(AccentChoice.init(rawValue:)) ?? .amber
    }
}

/// The two-way Motion switch in Settings: Full (every effect) or Calm (reduced motion).
enum MotionLevel: String, CaseIterable, Identifiable {
    case full, calm
    var id: String { rawValue }

    var title: String {
        switch self {
        case .full: "Full"
        case .calm: "Calm"
        }
    }
}

/// The app's own Reduce Motion choice, on top of the system accessibility setting.
enum ReduceMotionSetting: String, CaseIterable, Identifiable {
    case system, on, off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Follow system"
        case .on: "On"
        case .off: "Off"
        }
    }

    /// Whether motion should be reduced, given the system's Reduce Motion switch.
    func isReduced(system: Bool) -> Bool {
        switch self {
        case .system: system
        case .on: true
        case .off: false
        }
    }
}
