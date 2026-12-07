import SwiftUI

/// Settings › Privacy: the optional Face ID lock (off by default), incognito mode and reading history.
/// Its own view, styled like the other Settings cards, so it can move as Settings is reorganised.
struct PrivacySettingsSection: View {
    @Environment(AppLock.self) private var lock
    @Environment(HistoryStore.self) private var history
    @Environment(AppRouter.self) private var router
    @AppStorage(AppSettings.appLockKey) private var lockEnabled = false
    @AppStorage(AppSettings.incognitoKey) private var incognito = false
    @State private var changingLock = false
    @State private var confirmClear = false
    private let biometry = AppLock.biometry()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Privacy").sectionTitle()
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 4) {
                lockRow
                divider
                Toggle(isOn: $incognito.animation(Theme.spring)) {
                    SettingsRowLabel(symbol: "eyeglasses", title: "Incognito mode",
                                     subtitle: "Chapters you read aren't added to History, and progress isn't saved")
                }
                .tint(Theme.amber)
                .padding(.vertical, 8)
                divider
                Button { router.push(.history) } label: {
                    HStack(spacing: 12) {
                        SettingsRowLabel(symbol: "clock.arrow.circlepath", title: "Reading history",
                                         subtitle: history.entries.count == 1 ? "1 series" : "\(history.entries.count) series")
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.tertiaryText)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.98))
                divider
                Button { confirmClear = true } label: {
                    SettingsRowLabel(symbol: "trash", title: "Clear history", destructive: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.98))
                .disabled(history.entries.isEmpty)
                .opacity(history.entries.isEmpty ? Theme.disabledOpacity : 1)
            }
            .card(padding: 16, radius: 24)
            Text(footer)
                .font(Theme.ui(12))
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
        .confirmationDialog("Clear your reading history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { withAnimation(Theme.spring) { history.clear() } }
        } message: {
            Text("Only the History list is emptied. Chapters you've read stay marked as read in your library.")
        }
    }

    private var lockAvailable: Bool { biometry != .none }

    private var lockRow: some View {
        let name = AppLock.biometryName(biometry)
        return Toggle(isOn: Binding(get: { lockEnabled }, set: { wanted in
            guard !changingLock else { return }
            changingLock = true
            // The switch only moves once the check succeeds; @AppStorage picks up the stored value.
            Task {
                await lock.setEnabled(wanted)
                lockEnabled = AppSettings.appLock
                changingLock = false
            }
        })) {
            SettingsRowLabel(symbol: AppLock.biometrySymbol(biometry), title: "Require \(name)",
                             subtitle: lockAvailable ? "Ask for \(name) when Poyomi opens or comes back"
                                                     : "Set a passcode in iOS Settings to use this")
        }
        .tint(Theme.amber)
        .disabled(!lockAvailable || changingLock)
        .padding(.vertical, 8)
    }

    private var footer: String {
        "With the lock on, Poyomi locks as soon as you leave it and is hidden in the app switcher. "
            + "If \(AppLock.biometryName(biometry)) fails, your device passcode works too."
    }

    private var divider: some View {
        Divider().overlay(Theme.hairline)
    }
}
