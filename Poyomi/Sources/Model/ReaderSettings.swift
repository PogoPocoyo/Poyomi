import Foundation

/// A colour treatment drawn over the reader.
enum ReaderFilter: String, Codable, CaseIterable, Identifiable {
    case none, sepia, night
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "None"
        case .sepia: "Sepia"
        case .night: "Night"
        }
    }
}

/// When paged reading shows two facing pages side by side.
enum ReaderSpreads: String, Codable, CaseIterable, Identifiable {
    case off, landscape, always
    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .landscape: "Landscape"
        case .always: "Always"
        }
    }

    var symbol: String {
        switch self {
        case .off: "rectangle.portrait"
        case .landscape: "rotate.right"
        case .always: "book"
        }
    }

    /// Whether spreads show in a viewport of this shape (paged modes only; the reader checks the mode).
    func isActive(wideViewport: Bool) -> Bool {
        switch self {
        case .off: false
        case .landscape: wideViewport
        case .always: true
        }
    }
}

/// How the paged reader animates from one page to the next.
enum PageTurnStyle: String, Codable, CaseIterable, Identifiable {
    case curl, slide, fade
    var id: String { rawValue }

    var title: String {
        switch self {
        case .curl: "Curl"
        case .slide: "Slide"
        case .fade: "Fade"
        }
    }

    var symbol: String {
        switch self {
        case .curl: "book.pages"
        case .slide: "rectangle.portrait.and.arrow.right"
        case .fade: "circle.lefthalf.filled"
        }
    }
}

/// Reader preferences. Global defaults live in `UserDefaults`; a series can override reading mode, fit, border cropping
/// and sharpening.
struct ReaderSettings: Equatable {
    var fit: ReaderFit = .width
    var cropBorders = false
    /// Sharpen low-resolution pages with the on-device upscaling model.
    var upscale = false
    /// Tap the left/right (paged) or top/bottom (vertical) thirds of the screen to move; the centre toggles controls.
    var tapZones = true
    var invertTaps = false
    /// 0.3...1. Values below 1 dim the page with a black overlay.
    var brightness: Double = 1
    var filter: ReaderFilter = .none
    var continuous = true
    var keepScreenOn = true
    /// Points per second for vertical auto-scroll.
    var autoScrollSpeed: Double = 60
    /// Delete a downloaded chapter once it has been read to the end.
    var deleteAfterReading = false
    /// Two-page spreads in the paged modes.
    var spreads: ReaderSpreads = .landscape
    /// The page-turn animation in the paged modes. Calm motion always slides.
    var pageTurn: PageTurnStyle = .curl

    static let brightnessRange: ClosedRange<Double> = 0.3...1
    static let autoScrollRange: ClosedRange<Double> = 15...300

    private enum Key {
        static let fit = "reader.fit"
        static let crop = "reader.cropBorders"
        static let upscale = "reader.upscale"
        static let tapZones = "reader.tapZones"
        static let invert = "reader.invertTaps"
        static let brightness = "reader.brightness"
        static let filter = "reader.filter"
        static let continuous = "reader.continuous"
        static let keepScreenOn = "reader.keepScreenOn"
        static let autoScroll = "reader.autoScrollSpeed"
        static let deleteAfterReading = "downloads.deleteAfterReading"
        static let spreads = "reader.spreads"
        static let pageTurn = "reader.pageTurn"
    }

    /// The global defaults stored in `defaults`; missing values fall back to the built-in ones.
    static func load(from defaults: UserDefaults = .standard) -> ReaderSettings {
        var settings = ReaderSettings()
        if let raw = defaults.string(forKey: Key.fit), let fit = ReaderFit(rawValue: raw) { settings.fit = fit }
        if defaults.object(forKey: Key.crop) != nil { settings.cropBorders = defaults.bool(forKey: Key.crop) }
        if defaults.object(forKey: Key.upscale) != nil { settings.upscale = defaults.bool(forKey: Key.upscale) }
        if defaults.object(forKey: Key.tapZones) != nil { settings.tapZones = defaults.bool(forKey: Key.tapZones) }
        if defaults.object(forKey: Key.invert) != nil { settings.invertTaps = defaults.bool(forKey: Key.invert) }
        if defaults.object(forKey: Key.brightness) != nil {
            settings.brightness = min(max(defaults.double(forKey: Key.brightness), brightnessRange.lowerBound), brightnessRange.upperBound)
        }
        if let raw = defaults.string(forKey: Key.filter), let filter = ReaderFilter(rawValue: raw) { settings.filter = filter }
        if defaults.object(forKey: Key.continuous) != nil { settings.continuous = defaults.bool(forKey: Key.continuous) }
        if defaults.object(forKey: Key.keepScreenOn) != nil { settings.keepScreenOn = defaults.bool(forKey: Key.keepScreenOn) }
        if defaults.object(forKey: Key.autoScroll) != nil {
            let savedSpeed = defaults.double(forKey: Key.autoScroll)
            if savedSpeed.isFinite { settings.autoScrollSpeed = min(max(savedSpeed, autoScrollRange.lowerBound), autoScrollRange.upperBound) }
        }
        if defaults.object(forKey: Key.deleteAfterReading) != nil { settings.deleteAfterReading = defaults.bool(forKey: Key.deleteAfterReading) }
        if let raw = defaults.string(forKey: Key.spreads), let spreads = ReaderSpreads(rawValue: raw) { settings.spreads = spreads }
        if let raw = defaults.string(forKey: Key.pageTurn), let turn = PageTurnStyle(rawValue: raw) { settings.pageTurn = turn }
        return settings
    }

    /// Stores these values as the global defaults.
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(fit.rawValue, forKey: Key.fit)
        defaults.set(cropBorders, forKey: Key.crop)
        defaults.set(upscale, forKey: Key.upscale)
        defaults.set(tapZones, forKey: Key.tapZones)
        defaults.set(invertTaps, forKey: Key.invert)
        defaults.set(brightness, forKey: Key.brightness)
        defaults.set(filter.rawValue, forKey: Key.filter)
        defaults.set(continuous, forKey: Key.continuous)
        defaults.set(keepScreenOn, forKey: Key.keepScreenOn)
        defaults.set(autoScrollSpeed, forKey: Key.autoScroll)
        defaults.set(deleteAfterReading, forKey: Key.deleteAfterReading)
        defaults.set(spreads.rawValue, forKey: Key.spreads)
        defaults.set(pageTurn.rawValue, forKey: Key.pageTurn)
    }

    /// These settings with a series' overrides applied on top.
    func applying(_ series: SeriesLink?) -> ReaderSettings {
        var settings = self
        if let fit = series?.fitMode { settings.fit = fit }
        if let crop = series?.cropBorders { settings.cropBorders = crop }
        if let upscale = series?.upscale { settings.upscale = upscale }
        return settings
    }

    /// What a tap at `fraction` (0 = leading edge, 1 = trailing edge, along the reading axis) should do.
    enum TapAction: Equatable { case previous, next, toggleControls }

    func tapAction(at fraction: Double, rightToLeft: Bool = false) -> TapAction {
        guard tapZones else { return .toggleControls }
        let zone: TapAction
        switch fraction {
        case ..<(1.0 / 3): zone = .previous
        case (2.0 / 3)...: zone = .next
        default: return .toggleControls
        }
        // In right-to-left reading the left side moves forward.
        let flipped = rightToLeft != invertTaps
        guard flipped else { return zone }
        return zone == .previous ? .next : .previous
    }
}
