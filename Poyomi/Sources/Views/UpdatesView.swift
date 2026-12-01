import SwiftUI
import UserNotifications

/// New chapters found by update checks, grouped by day.
struct UpdatesView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(UpdateChecker.self) private var checker
    @Environment(AppRouter.self) private var router
    @State private var confirmClear = false

    private struct DaySection: Identifiable {
        let day: Date
        var entries: [UpdateEntry]
        var id: Date { day }
    }

    /// The feed is newest first, so consecutive entries share a day.
    private var sections: [DaySection] {
        let calendar = Calendar.current
        var result: [DaySection] = []
        for entry in library.updates {
            let day = calendar.startOfDay(for: entry.found)
            if let last = result.last, last.day == day {
                result[result.count - 1].entries.append(entry)
            } else {
                result.append(DaySection(day: day, entries: [entry]))
            }
        }
        return result
    }

    private var followedCount: Int { UpdateChecker.dueSeries(library.books).count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                statusCard
                NotifyNewChaptersToggle()
                    .card(padding: 14, radius: 20)
                if library.updates.isEmpty {
                    emptyState
                } else {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(Format.relativeDay(section.day)).sectionTitle()
                            ForEach(section.entries) { entry in row(entry) }
                        }
                        .staggered(index)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 60)
            .animation(Theme.spring, value: library.updates.map(\.id))
        }
        .scrollIndicators(.hidden)
        .background(AmbientBackground(tint: Theme.amber))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { Task { await checker.checkAll(budget: nil) } } label: {
                        Label("Check Now", systemImage: "arrow.clockwise")
                    }
                    .disabled(checker.isChecking)
                    Button {
                        Haptics.soft()
                        withAnimation(Theme.spring) { library.markUpdatesSeen() }
                    } label: { Label("Mark All Seen", systemImage: "checkmark.circle") }
                    .disabled(library.unseenUpdateCount == 0)
                    Divider()
                    Button(role: .destructive) { confirmClear = true } label: { Label("Clear", systemImage: "trash") }
                        .disabled(library.updates.isEmpty)
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Theme.paper)
                }
            }
        }
        .refreshable { await checker.checkAll(budget: nil) }
        .confirmationDialog("Clear all updates?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { withAnimation(Theme.spring) { library.clearUpdates() } }
        } message: {
            Text("Chapters stay in each series; only this list is emptied.")
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Library")
                .font(Theme.ui(13, .bold))
                .textCase(.uppercase)
                .tracking(1.6)
                .foregroundStyle(Theme.amber)
            Text("Updates")
                .font(Theme.display(32, .bold))
                .foregroundStyle(Theme.paper)
        }
    }

    private var statusCard: some View {
        HStack(spacing: 12) {
            if checker.isChecking {
                ProgressRing(progress: checker.progress, lineWidth: 3, tint: Theme.amber)
                    .frame(width: 22, height: 22)
                Text("Checking \(min(checker.checked + 1, max(1, checker.total))) of \(max(1, checker.total))…")
                    .font(Theme.ui(14, .semibold))
                    .foregroundStyle(Theme.paper)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            } else {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.amber)
                VStack(alignment: .leading, spacing: 2) {
                    Text(checker.lastRun.map { "Checked \(Format.relative.localizedString(for: $0, relativeTo: Date()))" } ?? "Not checked yet")
                        .font(Theme.ui(14, .semibold))
                        .foregroundStyle(Theme.paper)
                    Text(followedCount == 1 ? "1 series followed" : "\(followedCount) series followed")
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            Spacer(minLength: 0)
            if !checker.isChecking && followedCount > 0 {
                Button {
                    Haptics.tap()
                    Task { await checker.checkAll(budget: nil) }
                } label: {
                    Text("Check Now")
                        .font(Theme.ui(13, .bold))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(Capsule().fill(Theme.amber.gradient))
                }
                .buttonStyle(PressableStyle(scale: 0.92))
            }
        }
        .card(padding: 14, radius: 20)
        .animation(Theme.spring, value: checker.isChecking)
    }

    // MARK: Rows

    private func row(_ entry: UpdateEntry) -> some View {
        let book = library.book(entry.bookID)
        return Button {
            Haptics.tap()
            library.markUpdatesSeen(for: entry.bookID)
            router.push(.book(entry.bookID))
        } label: {
            HStack(spacing: 14) {
                Group {
                    if let book {
                        CoverView(book: book, cornerRadius: 5, shadow: false)
                    } else {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                            .aspectRatio(2 / 3, contentMode: .fit)
                    }
                }
                .frame(width: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(book?.title ?? "Removed series")
                        .font(Theme.display(15, .semibold))
                        .foregroundStyle(Theme.paper)
                        .lineLimit(1)
                    Text(entry.chapterTitle)
                        .font(Theme.ui(13, .semibold))
                        .foregroundStyle(entry.seen ? Theme.secondaryText : Theme.amber)
                        .lineLimit(1)
                    Text(Format.relative.localizedString(for: entry.found, relativeTo: Date()))
                        .font(Theme.ui(11))
                        .foregroundStyle(Theme.tertiaryText)
                }
                Spacer(minLength: 0)
                if !entry.seen {
                    Circle()
                        .fill(Theme.amber)
                        .frame(width: 8, height: 8)
                        .shadow(color: Theme.amber, radius: 4)
                        .accessibilityLabel("New")
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.tertiaryText)
            }
            .card(padding: 12, radius: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.97))
        .disabled(book == nil)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "bell.badge")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.tertiaryText)
                .symbolEffect(.pulse)
            Text("No new chapters yet")
                .font(Theme.display(20))
                .foregroundStyle(Theme.paper)
            Text(followedCount > 0
                 ? "Series in your library are checked when you open Poyomi. Pull down to check now."
                 : "Add a manga or manhwa from Discover to your library to hear about its new chapters.")
                .font(Theme.ui(14))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 50)
    }
}

/// The "Notify about new chapters" switch with its permission flow, shared by the Updates feed and Settings.
struct NotifyNewChaptersToggle: View {
    /// Leading icon; the Updates feed shows the switch without one.
    var symbol: String?
    @AppStorage(UpdateNotifications.enabledKey) private var notify = false
    @State private var permissionDenied = false

    init(symbol: String? = nil) {
        self.symbol = symbol
    }

    var body: some View {
        Toggle(isOn: Binding(get: { notify }, set: { setNotify($0) })) {
            SettingsRowLabel(symbol: symbol, title: "Notify about new chapters",
                             subtitle: permissionDenied
                                 ? "Notifications are turned off for Poyomi. Allow them in the Settings app."
                                 : "Checked when you open Poyomi and, when iOS allows, in the background",
                             subtitleTint: permissionDenied ? Theme.ember : Theme.tertiaryText)
        }
        .tint(Theme.amber)
        .task {
            // Surface a denied permission next to the toggle instead of failing silently.
            guard notify else { return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            permissionDenied = settings.authorizationStatus == .denied
        }
    }

    /// Permission is asked the first time the toggle goes on, not at launch.
    private func setNotify(_ on: Bool) {
        notify = on
        guard on else {
            permissionDenied = false
            return
        }
        Task { @MainActor in
            let granted = await UpdateNotifications.requestPermission()
            permissionDenied = !granted
            if !granted { notify = false }
        }
    }
}
