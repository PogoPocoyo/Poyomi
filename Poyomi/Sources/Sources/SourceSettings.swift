import Foundation

/// A value a source setting holds: what the engine's `preferenceValues` reports and what `settings` saves.
enum SettingValue: Codable, Hashable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case strings([String])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String].self) { self = .strings(v) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported setting value") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .strings(let v): try c.encode(v)
        }
    }

    /// The plain value handed to the engine, which stores it in the source's defaults.
    var engineValue: Any {
        switch self {
        case .bool(let v): v
        case .int(let v): v
        case .double(let v): v
        case .string(let v): v
        case .strings(let v): v
        }
    }

    var bool: Bool? { if case .bool(let v) = self { return v }; return nil }
    var string: String? { if case .string(let v) = self { return v }; return nil }
    var strings: [String]? { if case .strings(let v) = self { return v }; return nil }
    var number: Double? {
        switch self {
        case .int(let v): Double(v)
        case .double(let v): v
        default: nil
        }
    }
}

/// One entry of a source's settings, from its `settings.json` (legacy, camelCase keys) or its `get_settings`
/// export (snake_case keys). Unknown kinds decode too and are shown as unsupported rather than failing the screen.
struct SourceSetting: Decodable, Hashable, Identifiable {
    enum Kind: String {
        case group, select, multiSelect = "multi-select", toggle = "switch", stepper, segment, text
        case button, link, login, page, editableList = "editable-list", picker
        case unknown
    }

    var kind: Kind
    var rawKind: String
    var key: String?
    var title: String?
    var subtitle: String?
    var footer: String?
    var items: [SourceSetting]?
    var values: [String]?
    var titles: [String]?
    var options: [String]?
    var defaultValue: SettingValue?
    var minimum: Double?
    var maximum: Double?
    var step: Double?
    var placeholder: String?
    var secure: Bool?
    var url: String?
    /// Shown only when the setting with this key is on.
    var requires: String?
    /// Shown only when the setting with this key is off.
    var requiresFalse: String?

    /// Stable within one settings tree: the key when there is one, otherwise kind + title + position.
    var id: String { key ?? "\(rawKind)|\(title ?? "")|\(footer ?? "")" }

    private struct Keys: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func value<T: Decodable>(_ names: String...) -> T? {
            for name in names {
                if let v = try? c.decodeIfPresent(T.self, forKey: Keys(name)) { return v }
            }
            return nil
        }
        rawKind = value("type") ?? "unknown"
        kind = Kind(rawValue: rawKind) ?? (rawKind == "toggle" ? .toggle : .unknown)
        key = value("key")
        title = value("title")
        subtitle = value("subtitle")
        footer = value("footer")
        items = value("items")
        values = value("values")
        titles = value("titles")
        options = value("options")
        defaultValue = value("default")
        minimum = value("minimum_value", "minimumValue", "minimum")
        maximum = value("maximum_value", "maximumValue", "maximum")
        step = value("step_value", "stepValue", "step")
        placeholder = value("placeholder")
        secure = value("secure")
        url = value("url")
        requires = value("requires")
        requiresFalse = value("requires_false", "requiresFalse")
    }

    /// Title for a select option: its matching title, else the raw value.
    func optionTitle(_ value: String) -> String {
        guard let values, let titles, let index = values.firstIndex(of: value), titles.indices.contains(index) else { return value }
        return titles[index]
    }
}

/// A source's settings and their current values, with the rules the settings screen needs. Pure, for tests.
struct SourceSettingsState: Equatable {
    var settings: [SourceSetting]
    var values: [String: SettingValue]

    /// The value in effect for a setting: the saved one, else its default.
    func value(for setting: SourceSetting) -> SettingValue? {
        guard let key = setting.key else { return nil }
        return values[key] ?? setting.defaultValue
    }

    /// Whether a setting is shown, following `requires` / `requires_false` against the current toggles.
    func isVisible(_ setting: SourceSetting) -> Bool {
        if let key = setting.requires, flag(key) != true { return false }
        if let key = setting.requiresFalse, flag(key) == true { return false }
        return true
    }

    private func flag(_ key: String) -> Bool? {
        if let value = values[key]?.bool { return value }
        return Self.find(key, in: settings)?.defaultValue?.bool
    }

    static func find(_ key: String, in settings: [SourceSetting]) -> SourceSetting? {
        for setting in settings {
            if setting.key == key { return setting }
            if let items = setting.items, let found = find(key, in: items) { return found }
        }
        return nil
    }

    /// Whether the source has anything a person can change here.
    var hasEditableSettings: Bool { Self.containsEditable(settings) }

    private static func containsEditable(_ settings: [SourceSetting]) -> Bool {
        settings.contains { setting in
            switch setting.kind {
            case .select, .multiSelect, .toggle, .stepper, .segment, .text, .picker: return setting.key != nil
            case .group, .page: return containsEditable(setting.items ?? [])
            default: return false
            }
        }
    }
}

/// The settings part of the engine's `metadata` reply, decoded on its own and leniently: a setting or value
/// this app doesn't understand is skipped instead of failing the whole source.
struct SourceSettingsPayload: Decodable {
    var settings: [SourceSetting] = []
    var values: [String: SettingValue] = [:]

    private enum CodingKeys: String, CodingKey { case settings, preferenceValues }

    private struct Lenient<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawSettings = (try? c.decodeIfPresent([Lenient<SourceSetting>].self, forKey: .settings)) ?? nil
        settings = (rawSettings ?? []).compactMap(\.value)
        let rawValues = (try? c.decodeIfPresent([String: Lenient<SettingValue>].self, forKey: .preferenceValues)) ?? nil
        values = (rawValues ?? [:]).compactMapValues(\.value)
    }
}
