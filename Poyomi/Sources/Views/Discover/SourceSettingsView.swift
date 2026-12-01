import Observation
import SwiftUI

/// Edits one source's own settings (language, image quality, content filters…), as declared by the source.
/// Changes are kept locally and saved when the screen closes, which reloads the source with them.
struct SourceSettingsView: View {
    let source: InstalledSource

    @Environment(SourceManager.self) private var sources
    @State private var editor = SourceSettingsEditor()

    var body: some View {
        Group {
            switch editor.phase {
            case .loading:
                ProgressView().tint(Theme.amber).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let text):
                message(text, symbol: "exclamationmark.triangle")
            case .loaded:
                if editor.state.hasEditableSettings {
                    SourceSettingsPage(editor: editor, settings: editor.state.settings)
                } else {
                    message("\(source.name) has no settings.", symbol: "slider.horizontal.3")
                }
            }
        }
        .background(Theme.inkRaised.ignoresSafeArea())
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await editor.load(source, sources: sources) }
        .onDisappear { editor.save(source, sources: sources) }
    }

    private func message(_ text: String, symbol: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(Theme.amber)
            Text(text).font(Theme.ui(15)).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Holds the loaded settings and the edits not yet saved; shared by nested pages.
@MainActor
@Observable
final class SourceSettingsEditor {
    enum Phase: Equatable { case loading, loaded, failed(String) }

    private(set) var phase: Phase = .loading
    private(set) var state = SourceSettingsState(settings: [], values: [:])
    /// Values changed on this screen, saved together when it closes.
    private(set) var changes: [String: SettingValue] = [:]

    func load(_ source: InstalledSource, sources: SourceManager) async {
        guard phase != .loaded else { return }
        do {
            state = try await sources.settings(for: source)
            phase = .loaded
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func value(_ setting: SourceSetting) -> SettingValue? { state.value(for: setting) }

    func set(_ setting: SourceSetting, _ value: SettingValue) {
        guard let key = setting.key, state.value(for: setting) != value else { return }
        state.values[key] = value
        changes[key] = value
    }

    func save(_ source: InstalledSource, sources: SourceManager) {
        let pending = changes
        guard !pending.isEmpty else { return }
        changes = [:]
        Task { try? await sources.saveSettings(pending, for: source) }
    }
}

/// One level of settings: groups become sections, loose settings share one.
struct SourceSettingsPage: View {
    let editor: SourceSettingsEditor
    let settings: [SourceSetting]

    var body: some View {
        List {
            ForEach(SettingsSection.make(settings)) { section in
                Section {
                    ForEach(section.items.filter { editor.state.isVisible($0) }) { setting in
                        SourceSettingRow(editor: editor, setting: setting)
                            .listRowBackground(Color.white.opacity(0.04))
                    }
                } header: {
                    if let title = section.title { Text(title) }
                } footer: {
                    if let footer = section.footer { Text(footer) }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .tint(Theme.amber)
    }
}

/// Settings grouped for display: each `group` is a section; settings between groups share an untitled one.
struct SettingsSection: Identifiable {
    var id: String
    var title: String?
    var footer: String?
    var items: [SourceSetting]

    static func make(_ settings: [SourceSetting]) -> [SettingsSection] {
        var sections: [SettingsSection] = []
        var loose: [SourceSetting] = []
        func flushLoose() {
            guard !loose.isEmpty else { return }
            sections.append(SettingsSection(id: "loose-\(sections.count)", title: nil, footer: nil, items: loose))
            loose = []
        }
        for setting in settings {
            if setting.kind == .group {
                flushLoose()
                sections.append(SettingsSection(id: "group-\(sections.count)-\(setting.title ?? "")", title: setting.title,
                                                footer: setting.footer, items: setting.items ?? []))
            } else {
                loose.append(setting)
            }
        }
        flushLoose()
        return sections
    }
}

private struct SourceSettingRow: View {
    let editor: SourceSettingsEditor
    let setting: SourceSetting

    private var title: String { setting.title ?? setting.key ?? "Setting" }

    var body: some View {
        switch setting.kind {
        case .select, .picker:
            selectRow
        case .multiSelect:
            NavigationLink {
                MultiSelectList(editor: editor, setting: setting).navigationTitle(title)
            } label: {
                labelled(detail: multiSummary)
            }
        case .toggle:
            Toggle(isOn: Binding(get: { editor.value(setting)?.bool ?? false },
                                 set: { editor.set(setting, .bool($0)) })) {
                titleStack
            }
        case .stepper:
            stepperRow
        case .segment:
            Picker(title, selection: Binding(get: { Int(editor.value(setting)?.number ?? 0) },
                                             set: { editor.set(setting, .int($0)) })) {
                ForEach(Array((setting.options ?? []).enumerated()), id: \.offset) { index, option in
                    Text(option).tag(index)
                }
            }
            .pickerStyle(.segmented)
        case .text:
            textRow
        case .link:
            if let raw = setting.url, let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                Link(destination: url) { labelled(detail: nil, symbol: "arrow.up.right") }
            } else {
                labelled(detail: nil)
            }
        case .page, .group:
            NavigationLink {
                SourceSettingsPage(editor: editor, settings: setting.items ?? []).navigationTitle(title)
            } label: {
                labelled(detail: nil)
            }
        case .button, .login, .editableList, .unknown:
            // Actions and logins need source callbacks Poyomi doesn't run yet.
            labelled(detail: "Not supported yet")
                .opacity(0.5)
        }
    }

    private var titleStack: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.ui(15, .medium)).foregroundStyle(Theme.paper)
            if let subtitle = setting.subtitle {
                Text(subtitle).font(Theme.ui(12)).foregroundStyle(Theme.tertiaryText)
            }
        }
    }

    private func labelled(detail: String?, symbol: String? = nil) -> some View {
        HStack {
            titleStack
            Spacer(minLength: 8)
            if let detail {
                Text(detail).font(Theme.ui(14)).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            if let symbol {
                Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.tertiaryText)
            }
        }
    }

    private var selectRow: some View {
        let values = setting.values ?? []
        let current = editor.value(setting)?.string ?? values.first ?? ""
        let binding = Binding(get: { current }, set: { editor.set(setting, .string($0)) })
        return Picker(selection: binding) {
            ForEach(values, id: \.self) { value in
                Text(setting.optionTitle(value)).tag(value)
            }
        } label: {
            titleStack
        }
        .pickerStyle(.navigationLink)
    }

    private var multiSummary: String {
        let selected = editor.value(setting)?.strings ?? []
        switch selected.count {
        case 0: return "None"
        case 1: return setting.optionTitle(selected[0])
        default: return "\(selected.count) selected"
        }
    }

    private var stepperRow: some View {
        let minimum = setting.minimum ?? 0
        let maximum = max(minimum, setting.maximum ?? 100)
        let step = setting.step ?? 1
        // Whole-number steppers save integers, as their defaults do; fractional ones save doubles.
        let storedAsDouble: Bool = {
            if case .double? = editor.value(setting) { return true }
            return false
        }()
        let integral = step.rounded() == step && !storedAsDouble
        let current = editor.value(setting)?.number ?? minimum
        return Stepper(value: Binding(get: { current }, set: { newValue in
            editor.set(setting, integral ? .int(Int(newValue.rounded())) : .double(newValue))
        }), in: minimum...maximum, step: step) {
            HStack {
                titleStack
                Spacer()
                Text(integral ? String(Int(current.rounded())) : String(format: "%.1f", current))
                    .font(Theme.ui(15, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.amber)
            }
        }
    }

    private var textRow: some View {
        let binding = Binding(get: { editor.value(setting)?.string ?? "" }, set: { editor.set(setting, .string($0)) })
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.ui(13, .semibold)).foregroundStyle(Theme.secondaryText)
            Group {
                if setting.secure == true {
                    SecureField(setting.placeholder ?? "", text: binding)
                } else {
                    TextField(setting.placeholder ?? "", text: binding)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(Theme.ui(15))
            .foregroundStyle(Theme.paper)
        }
    }
}

private struct MultiSelectList: View {
    let editor: SourceSettingsEditor
    let setting: SourceSetting

    var body: some View {
        let selected = Set(editor.value(setting)?.strings ?? [])
        List {
            ForEach(setting.values ?? [], id: \.self) { value in
                Button {
                    Haptics.select()
                    var next = editor.value(setting)?.strings ?? []
                    if let index = next.firstIndex(of: value) { next.remove(at: index) } else { next.append(value) }
                    editor.set(setting, .strings(next))
                } label: {
                    HStack {
                        Text(setting.optionTitle(value)).font(Theme.ui(15)).foregroundStyle(Theme.paper)
                        Spacer()
                        if selected.contains(value) {
                            Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.amber)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .listRowBackground(Color.white.opacity(0.04))
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.inkRaised.ignoresSafeArea())
    }
}
