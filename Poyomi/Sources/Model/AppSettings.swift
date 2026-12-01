import Foundation

/// App-level preferences that aren't reader defaults. Values live in `UserDefaults`; views bind to the same keys
/// with `@AppStorage`, models read them through these accessors.
enum AppSettings {
    static let downloadsWifiOnlyKey = "downloads.wifiOnly"
    static let imageCacheLimitKey = "imageCache.limit"
    static let reduceMotionKey = "appearance.reduceMotion"
    static let libraryGridKey = "libraryGrid"
    static let librarySortKey = "librarySort"
    static let autoBackupFrequencyKey = "backup.frequency"
    static let autoBackupKeepKey = "backup.keep"
    /// Seconds since 1970, so `@AppStorage` can read it as a `Double`; 0 means never.
    static let lastAutoBackupKey = "backup.lastAuto"
    /// Recent global-search queries, newest first, one per line, so `@AppStorage` can bind to a plain string.
    static let recentSourceSearchesKey = "search.recentSources"
    static let recentSourceSearchLimit = 8
    /// Install source updates automatically, at most once a day.
    static let autoUpdateSourcesKey = "sources.autoUpdate"
    static let lastSourceAutoUpdateKey = "sources.lastAutoUpdate"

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

    static var autoUpdateSources: Bool {
        get { UserDefaults.standard.bool(forKey: autoUpdateSourcesKey) }
        set { UserDefaults.standard.set(newValue, forKey: autoUpdateSourcesKey) }
    }

    static var lastSourceAutoUpdate: Date? {
        get {
            let seconds = UserDefaults.standard.double(forKey: lastSourceAutoUpdateKey)
            return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        }
        set { UserDefaults.standard.set(newValue?.timeIntervalSince1970 ?? 0, forKey: lastSourceAutoUpdateKey) }
    }
}

/// When automatic source updates run.
enum AutoUpdate {
    /// A little under a day, so opening the app at the same time each day still updates.
    static let interval: TimeInterval = 20 * 60 * 60

    static func isDue(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= interval || last > now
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
