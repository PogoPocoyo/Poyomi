import XCTest
@testable import Poyomi

final class SourceSettingsTests: XCTestCase {
    /// A legacy `settings.json` (camelCase) mixed with SDK output (snake_case), as the engine combines them.
    private let metadataJSON = #"""
    {"info":{"id":"x"},
     "settings":[
       {"type":"group","title":"Content","footer":"Applies to new searches.","items":[
         {"type":"select","key":"language","title":"Language","values":["en","ja"],"titles":["English","Japanese"],"default":"en"},
         {"type":"multi-select","key":"genres","title":"Hidden genres","values":["gore","ecchi"],"default":[]},
         {"type":"switch","key":"hd","title":"High quality images","default":false},
         {"type":"stepper","key":"perPage","title":"Results per page","minimumValue":10,"maximumValue":50,"stepValue":5,"default":20},
         {"type":"text","key":"token","title":"Token","placeholder":"Paste","secure":true,"requires":"hd"}
       ]},
       {"type":"segment","key":"layout","title":"Layout","options":["Grid","List"],"default":0},
       {"type":"stepper","key":"rate","title":"Rate","minimum_value":0.5,"maximum_value":2,"step_value":0.5,"default":1.0},
       {"type":"switch","key":"nsfwOff","title":"Hide adult","requires_false":"hd","default":true},
       {"type":"login","key":"login","title":"Log in"},
       {"type":"something-new","title":"Future"},
       42
     ],
     "preferenceValues":{"language":"ja","hd":true,"weird":{"a":1},"perPage":25}}
    """#

    private func decode() throws -> SourceSettingsState {
        let payload = try JSONDecoder().decode(SourceSettingsPayload.self, from: Data(metadataJSON.utf8))
        return SourceSettingsState(settings: payload.settings, values: payload.values)
    }

    func testDecodesBothKeyStylesAndSkipsJunk() throws {
        let state = try decode()
        // The bare 42 is skipped; unknown kinds still decode as unsupported.
        XCTAssertEqual(state.settings.count, 6)
        XCTAssertEqual(state.settings.last?.kind, .unknown)
        XCTAssertEqual(state.settings.last?.rawKind, "something-new")

        let group = try XCTUnwrap(state.settings.first)
        XCTAssertEqual(group.kind, .group)
        XCTAssertEqual(group.footer, "Applies to new searches.")
        let perPage = try XCTUnwrap(SourceSettingsState.find("perPage", in: state.settings))
        XCTAssertEqual(perPage.minimum, 10)
        XCTAssertEqual(perPage.maximum, 50)
        XCTAssertEqual(perPage.step, 5)
        let rate = try XCTUnwrap(SourceSettingsState.find("rate", in: state.settings))
        XCTAssertEqual(rate.minimum, 0.5)
        XCTAssertEqual(rate.step, 0.5)
        XCTAssertEqual(SourceSettingsState.find("token", in: state.settings)?.secure, true)
        XCTAssertEqual(SourceSettingsState.find("hd", in: state.settings)?.kind, .toggle)
        XCTAssertEqual(SourceSettingsState.find("genres", in: state.settings)?.kind, .multiSelect)

        // The unreadable "weird" value is dropped, the rest kept.
        XCTAssertEqual(state.values.count, 3)
        XCTAssertEqual(state.values["perPage"], .int(25))
    }

    func testValuesFallBackToDefaults() throws {
        let state = try decode()
        let language = try XCTUnwrap(SourceSettingsState.find("language", in: state.settings))
        XCTAssertEqual(state.value(for: language), .string("ja"))
        XCTAssertEqual(language.optionTitle("ja"), "Japanese")
        XCTAssertEqual(language.optionTitle("fr"), "fr")
        let layout = try XCTUnwrap(SourceSettingsState.find("layout", in: state.settings))
        XCTAssertEqual(state.value(for: layout), .int(0))
        XCTAssertEqual(state.value(for: layout)?.number, 0)
    }

    func testRequiresRules() throws {
        var state = try decode()
        let token = try XCTUnwrap(SourceSettingsState.find("token", in: state.settings))
        let hideAdult = try XCTUnwrap(SourceSettingsState.find("nsfwOff", in: state.settings))
        // hd is on: the token shows, "Hide adult" (requires hd off) hides.
        XCTAssertTrue(state.isVisible(token))
        XCTAssertFalse(state.isVisible(hideAdult))
        state.values["hd"] = .bool(false)
        XCTAssertFalse(state.isVisible(token))
        XCTAssertTrue(state.isVisible(hideAdult))
        // With no saved value, the default (off) decides.
        state.values["hd"] = nil
        XCTAssertFalse(state.isVisible(token))
    }

    func testEditableDetection() throws {
        XCTAssertTrue(try decode().hasEditableSettings)
        let onlyActions = SourceSettingsState(settings: try JSONDecoder().decode(SourceSettingsPayload.self, from: Data(
            #"{"settings":[{"type":"login","key":"l","title":"Log in"},{"type":"button","title":"Clear"}]}"#.utf8)).settings, values: [:])
        XCTAssertFalse(onlyActions.hasEditableSettings)
        XCTAssertFalse(SourceSettingsState(settings: [], values: [:]).hasEditableSettings)
    }

    func testSectionsGroupLooseSettingsBetweenGroups() throws {
        let sections = SettingsSection.make(try decode().settings)
        XCTAssertEqual(sections.count, 2)
        XCTAssertEqual(sections[0].title, "Content")
        XCTAssertEqual(sections[0].items.count, 5)
        XCTAssertNil(sections[1].title)
        XCTAssertEqual(sections[1].items.map(\.rawKind), ["segment", "stepper", "switch", "login", "something-new"])
        XCTAssertEqual(Set(sections.map(\.id)).count, sections.count)
    }

    func testEngineValuesAndEncoding() throws {
        XCTAssertEqual(SettingValue.bool(true).engineValue as? Bool, true)
        XCTAssertEqual(SettingValue.strings(["a"]).engineValue as? [String], ["a"])
        let encoded = try JSONEncoder().encode(["a": SettingValue.int(3), "b": .string("x")])
        let decoded = try JSONDecoder().decode([String: SettingValue].self, from: encoded)
        XCTAssertEqual(decoded["a"], .int(3))
        XCTAssertEqual(decoded["b"], .string("x"))
        // JSON can't tell 1.0 from 1: whole numbers come back as ints, which the engine stores the same way.
        XCTAssertEqual(try JSONDecoder().decode(SettingValue.self, from: Data("1.5".utf8)), .double(1.5))
    }

    func testAutoUpdateIsDueOncePerDay() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        XCTAssertTrue(AutoUpdate.isDue(last: nil, now: now))
        XCTAssertFalse(AutoUpdate.isDue(last: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(AutoUpdate.isDue(last: now.addingTimeInterval(-AutoUpdate.interval), now: now))
        // A clock that went backwards doesn't block updates forever.
        XCTAssertTrue(AutoUpdate.isDue(last: now.addingTimeInterval(3600), now: now))
    }
}
