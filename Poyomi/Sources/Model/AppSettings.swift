import Foundation

/// App-level preferences that aren't reader defaults. Values live in `UserDefaults`; views bind to the same keys
/// with `@AppStorage`, models read them through these accessors.
enum AppSettings {
    static let downloadsWifiOnlyKey = "downloads.wifiOnly"
    static let imageCacheLimitKey = "imageCache.limit"
    static let reduceMotionKey = "appearance.reduceMotion"

    /// Chapter downloads wait for Wi-Fi (or a wired connection) instead of using mobile data.
    static var downloadsWifiOnly: Bool {
        get { UserDefaults.standard.bool(forKey: downloadsWifiOnlyKey) }
        set { UserDefaults.standard.set(newValue, forKey: downloadsWifiOnlyKey) }
    }

    static var imageCacheLimit: ImageCacheLimit {
        get {
            guard UserDefaults.standard.object(forKey: imageCacheLimitKey) != nil else { return .default }
            return ImageCacheLimit(rawValue: UserDefaults.standard.integer(forKey: imageCacheLimitKey)) ?? .default
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: imageCacheLimitKey) }
    }

    static var reduceMotion: ReduceMotionSetting {
        get { UserDefaults.standard.string(forKey: reduceMotionKey).flatMap(ReduceMotionSetting.init(rawValue:)) ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: reduceMotionKey) }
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
