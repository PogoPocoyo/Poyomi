import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// App-wide preferences, storage, sources and backup.
/// Every section is a `section` card filled with `row`, `buttonRow` and `toggleRow`, so a new setting is one call.
struct SettingsView: View {
    /// Shown as a main tab (over the shared background, with room for the tab bar) rather than pushed.
    var isTab = false

    @Environment(LibraryStore.self) private var library
    @Environment(SourceManager.self) private var sources
    @Environment(DownloadStore.self) private var downloads
    @Environment(UpdateChecker.self) private var checker
    // Same keys as LibraryView, so a change here shows up there and back.
    @AppStorage(AppSettings.libraryGridKey) private var gridLayout = true
    @AppStorage(AppSettings.librarySortKey) private var librarySort: LibrarySort = .recent
    @AppStorage(AppSettings.imageCacheLimitKey) private var cacheLimit: ImageCacheLimit = ImageCacheLimit.default
    @AppStorage(AppSettings.reduceMotionKey) private var reduceMotion: ReduceMotionSetting = .system
    @AppStorage(AppSettings.insightsTabKey) private var insightsTab = false
    @AppStorage(AppSettings.coverTintKey) private var coverTint = true
    @AppStorage(AppSettings.tabLabelsKey) private var tabLabels = true
    @AppStorage(AppSettings.accentKey) private var accent: AccentChoice = .amber
    @AppStorage(AppSettings.autoBackupFrequencyKey) private var backupFrequency: AutoBackupFrequency = .off
    @AppStorage(AppSettings.autoBackupKeepKey) private var backupKeep = AutoBackup.defaultKeep
    @AppStorage(AppSettings.lastAutoBackupKey) private var lastBackup: Double = 0
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(HistoryStore.self) private var history
    /// Global reader defaults; each change is written back straight away.
    @State private var reader = ReaderSettings.load()
    @State private var confirmResetOverrides = false
    @State private var cacheBytes: Int64?
    @State private var clearingCache = false
    @State private var showStorage = false
    @State private var showSourceManager = false
    @State private var showImporter = false
    @State private var confirmErase = false
    @State private var importMessage: String?
    /// Progress of reinstalling a backup's sources, shown under "Import backup" while it runs.
    @State private var restoreStatus: String?
    /// Sources and repositories a just-imported backup would add, waiting for the person to confirm.
    @State private var pendingRestore: PendingRestore?
    @State private var backingUp = false
    @State private var backedUpJustNow = false
    @State private var backupError: String?

    private var currentYear: Int { Calendar.current.component(.year, from: Date()) }
    private var followedCount: Int { UpdateChecker.dueSeries(library.books).count }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24, pinnedViews: [.sectionHeaders]) {
                    header
                    Section {
                        settingsSections
                    } header: {
                        jumpBar(proxy)
                    }
                }
                .reportsScrollFade()
                .padding(.horizontal, 20)
                .padding(.top, isTab ? 8 : 0)
                .padding(.bottom, isTab ? 130 : 60)
            }
            .scrollIndicators(.hidden)
        }
        .background { if !isTab { AmbientBackground(tint: Theme.mist) } }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        // The reader may have changed the defaults since this screen was last shown.
        .onAppear {
            reader = ReaderSettings.load()
            backedUpJustNow = false
        }
        .task { await measureCache() }
        .onChange(of: cacheLimit) { old, new in
            // Only a lower limit can leave the cache over it; trim now rather than at the next launch.
            guard let newBytes = new.bytes, newBytes < (old.bytes ?? .max) else { return }
            Task {
                await SourceImageCache.trimToLimit()
                await measureCache()
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            handleImport(result)
        }
        .alert("Import", isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importMessage ?? "")
        }
        .confirmationDialog(pendingRestore?.plan.title ?? "", isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
                            titleVisibility: .visible, presenting: pendingRestore) { pending in
            Button(pending.plan.sources.isEmpty ? "Add Repositories" : "Reinstall Sources") { restoreSources(pending.result) }
            Button("Not Now", role: .cancel) {}
        } message: { pending in
            Text(pending.plan.message(summary: pending.summary))
        }
        .confirmationDialog("Erase your entire library?", isPresented: $confirmErase, titleVisibility: .visible) {
            Button("Erase Everything", role: .destructive) {
                withAnimation(Theme.spring) { library.eraseEverything() }
                history.clear()
                downloads.deleteAll()
            }
        } message: {
            Text("All books, notes, sessions, shelves and downloaded chapters will be permanently deleted. Export a backup first if you might want them back.")
        }
        .sheet(isPresented: $showStorage, onDismiss: {
            // Storage can change the delete-after-reading switch and clear the cache.
            reader = ReaderSettings.load()
            Task { await measureCache() }
        }) {
            StorageView()
        }
        .sheet(isPresented: $showSourceManager) { SourceManagerView() }
    }

    /// Every settings card, in order; each has an id (its title) for the jump bar.
    @ViewBuilder
    private var settingsSections: some View {
        appearanceSection
            .staggered(0)
        PrivacySettingsSection()
            .id("Privacy")
            .staggered(0)
        readingSection
            .staggered(1)
        librarySection
            .staggered(2)
        updatesSection
            .staggered(3)
        storageSection
            .staggered(4)
        sourcesSection
            .staggered(5)
        dataSection
            .staggered(6)
        aboutSection
            .staggered(7)
    }

    /// Pinned chips that jump to each section, so long settings are quick to get around.
    private func jumpBar(_ proxy: ScrollViewProxy) -> some View {
        let targets: [(label: String, symbol: String, section: String)] = [
            ("Appearance", "paintpalette", "Appearance"), ("Privacy", "lock", "Privacy"), ("Reading", "book", "Reading"), ("Library", "books.vertical", "Library"),
            ("Updates", "bell", "Updates"), ("Storage", "internaldrive", "Downloads & storage"),
            ("Sources", "puzzlepiece.extension", "Sources"), ("Backup", "externaldrive", "Data & backup"), ("About", "info.circle", "About"),
        ]
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(targets, id: \.section) { target in
                    Button {
                        Haptics.select()
                        withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { proxy.scrollTo(target.section, anchor: .top) }
                    } label: {
                        Label(target.label, systemImage: target.symbol)
                            .font(Theme.ui(13, .bold))
                            .foregroundStyle(Theme.paper)
                            .padding(.horizontal, 14)
                            .frame(height: 38)
                            .glassBackground(Capsule(), interactive: true)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressableStyle(scale: 0.92))
                }
            }
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    // MARK: Header

    private var header: some View {
        ScreenHeader(eyebrow: appVersion.map { "Poyomi \($0)" } ?? "Poyomi", title: "Settings", size: isTab ? .root : .pushed)
    }

    private var appVersion: String? {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    // MARK: Reading

    private var readingSection: some View {
        section("Reading", footer: "Series where you picked a fit, cropping or sharpening in the reader keep their own choice.") {
            Group {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsRowLabel(symbol: "aspectratio", title: "Page fit")
                    ReaderOptionPicker(options: ReaderFit.allCases, selection: reader.fit,
                                       title: { $0.title }, symbol: { $0.symbol }, onSelect: { setReader(\.fit, $0) })
                }
                .padding(.vertical, 8)
                divider
                Group {
                    toggleRow("crop", "Crop borders", subtitle: "Trim plain white or black margins", isOn: readerBinding(\.cropBorders))
                    divider
                    toggleRow("sparkles", "Sharpen pages", subtitle: "Upscale low-resolution pages with AI, on this device",
                              isOn: readerBinding(\.upscale))
                }
                divider
                row("book", "Two-page spreads", subtitle: "Facing pages side by side when reading page by page") {
                    Menu {
                        Picker("Two-page spreads", selection: readerBinding(\.spreads)) {
                            ForEach(ReaderSpreads.allCases) { option in
                                Label(option.title, systemImage: option.symbol).tag(option)
                            }
                        }
                    } label: {
                        menuLabel(reader.spreads.title)
                    }
                }
                divider
                VStack(alignment: .leading, spacing: 12) {
                    SettingsRowLabel(symbol: "book.pages", title: "Page turn", subtitle: "How pages move when reading page by page")
                    GlassSegmented(options: PageTurnStyle.allCases, selection: readerBinding(\.pageTurn), title: { $0.title })
                }
                .padding(.vertical, 8)
                divider
                toggleRow("hand.tap", "Tap zones", subtitle: "Tap the edges of the page to move", isOn: readerBinding(\.tapZones))
                divider
                toggleRow("arrow.left.arrow.right", "Invert taps", isOn: readerBinding(\.invertTaps))
                    .disabled(!reader.tapZones)
                    .opacity(reader.tapZones ? 1 : Theme.disabledOpacity)
            }
            divider
            Group {
                toggleRow("infinity", "Continuous reading", subtitle: "Load the next chapter as you approach the end", isOn: readerBinding(\.continuous))
                toggleRow("lightbulb", "Keep screen on", subtitle: "While a chapter is open", isOn: readerBinding(\.keepScreenOn))
                divider
                autoScrollRow
                divider
                resetOverridesRow
            }
        }
    }

    private var autoScrollRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                SettingsRowLabel(symbol: "speedometer", title: "Auto-scroll speed", subtitle: "Used in vertical reading")
                Spacer(minLength: 8)
                Text("\(Int(reader.autoScrollSpeed)) pt/s")
                    .font(Theme.ui(13, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondaryText)
            }
            Slider(value: readerBinding(\.autoScrollSpeed), in: ReaderSettings.autoScrollRange, step: 5)
                .tint(Theme.amber)
        }
        .padding(.vertical, 8)
    }

    private var resetOverridesRow: some View {
        let count = library.readerOverrideCount
        return buttonRow("arrow.uturn.backward", "Reset series overrides",
                         subtitle: count == 0 ? "Every series uses these defaults"
                                              : "\(count) \(count == 1 ? "series has its" : "series have their") own reader choices",
                         enabled: count > 0) {
            confirmResetOverrides = true
        }
        .confirmationDialog("Reset series overrides?", isPresented: $confirmResetOverrides, titleVisibility: .visible) {
            Button("Reset") {
                Haptics.success()
                withAnimation(Theme.spring) { library.resetReaderOverrides() }
            }
        } message: {
            Text("Every series will use the fit, cropping and sharpening set here.")
        }
    }

    /// Updates one reader default. Reloads first so values only the reader changes (brightness, filter) aren't overwritten.
    private func setReader<Value>(_ keyPath: WritableKeyPath<ReaderSettings, Value>, _ value: Value) {
        reader[keyPath: keyPath] = value
        var stored = ReaderSettings.load()
        stored[keyPath: keyPath] = value
        stored.save()
    }

    private func readerBinding<Value>(_ keyPath: WritableKeyPath<ReaderSettings, Value>) -> Binding<Value> {
        Binding(get: { reader[keyPath: keyPath] }, set: { setReader(keyPath, $0) })
    }

    // MARK: Library

    private var librarySection: some View {
        section("Library") {
            row("square.grid.2x2", "Layout") {
                Menu {
                    Picker("Layout", selection: $gridLayout) {
                        Label("Covers", systemImage: "square.grid.3x3").tag(true)
                        Label("List", systemImage: "list.bullet").tag(false)
                    }
                } label: {
                    menuLabel(gridLayout ? "Covers" : "List")
                }
            }
            divider
            row("arrow.up.arrow.down", "Sort by") {
                Menu {
                    Picker("Sort", selection: $librarySort) {
                        ForEach(LibrarySort.allCases) { option in
                            Label(option.title, systemImage: option.symbol).tag(option)
                        }
                    }
                } label: {
                    menuLabel(librarySort.title)
                }
            }
            divider
            row("target", "Yearly goal", subtitle: "Books to finish in \(String(currentYear))") {
                goalStepper
            }
        }
    }

    private var goalStepper: some View {
        HStack(spacing: 6) {
            goalButton("minus", delta: -1)
                .disabled(library.yearlyGoal <= 1)
            Text("\(library.yearlyGoal)")
                .font(Theme.ui(15, .bold))
                .monospacedDigit()
                .foregroundStyle(Theme.paper)
                .contentTransition(.numericText(value: Double(library.yearlyGoal)))
                .frame(minWidth: 30)
            goalButton("plus", delta: 1)
                .disabled(library.yearlyGoal >= 365)
        }
        .animation(Theme.spring, value: library.yearlyGoal)
    }

    private func goalButton(_ symbol: String, delta: Int) -> some View {
        Button {
            Haptics.select()
            // setGoal clamps to 1...365.
            library.setGoal(library.yearlyGoal + delta)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Theme.paper)
                .frame(width: 34, height: 30)
                .background(Capsule().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(PressableStyle(scale: 0.88))
        .buttonRepeatBehavior(.enabled)
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        section("Appearance", footer: "Calm turns off parallax, cover morphs, page curls, 3D tilts and confetti.") {
            VStack(alignment: .leading, spacing: 12) {
                SettingsRowLabel(symbol: "paintbrush.pointed", title: "Accent colour", subtitle: accent.title)
                accentPicker
            }
            .padding(.vertical, 8)
            divider
            toggleRow("character.textbox", "Tab bar labels", subtitle: "Names under the tab icons", isOn: $tabLabels)
            divider
            VStack(alignment: .leading, spacing: 12) {
                SettingsRowLabel(symbol: "wand.and.stars", title: "Motion", subtitle: motionSubtitle)
                GlassSegmented(options: MotionLevel.allCases, selection: motionBinding, title: { $0.title })
            }
            .padding(.vertical, 8)
            divider
            toggleRow("chart.bar.xaxis", "Insights in tab bar", subtitle: "Your profile button in Library always opens it",
                      isOn: $insightsTab)
            divider
            toggleRow("paintpalette", "Tint with cover art", subtitle: "The background takes its colour from the book you’re on",
                      isOn: $coverTint)
        }
    }

    private var accentPicker: some View {
        HStack(spacing: 0) {
            ForEach(AccentChoice.allCases) { choice in
                let selected = choice == accent
                Button {
                    guard !selected else { return }
                    Haptics.select()
                    accent = choice
                } label: {
                    Circle()
                        .fill(choice.color.gradient)
                        .frame(width: 30, height: 30)
                        .overlay {
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 13, weight: .heavy))
                                    .foregroundStyle(Theme.ink)
                            }
                        }
                        .padding(4)
                        .overlay { Circle().strokeBorder(selected ? choice.color : .clear, lineWidth: 2) }
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.85))
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    /// Full or Calm. Until one is picked, this follows the iOS Reduce Motion switch.
    private var motionBinding: Binding<MotionLevel> {
        Binding(get: { reduceMotion.isReduced(system: systemReduceMotion) ? .calm : .full },
                set: { reduceMotion = $0 == .calm ? .on : .off })
    }

    private var motionSubtitle: String {
        if reduceMotion == .system {
            return systemReduceMotion ? "Calm, following Reduce Motion in iOS" : "Parallax, cover morphs and page curls"
        }
        return reduceMotion == .on ? "Simple fades, nothing that moves on its own" : "Parallax, cover morphs and page curls"
    }

    // MARK: Updates

    private var updatesSection: some View {
        section("Updates") {
            NotifyNewChaptersToggle(symbol: "bell.badge")
                .padding(.vertical, 8)
            divider
            row("clock.arrow.circlepath", checkTitle, subtitle: followedCount == 1 ? "1 series followed" : "\(followedCount) series followed") {
                if checker.isChecking {
                    ProgressView().tint(Theme.amber)
                } else {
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
                    .disabled(followedCount == 0)
                    .opacity(followedCount == 0 ? Theme.disabledOpacity : 1)
                }
            }
            .animation(Theme.spring, value: checker.isChecking)
        }
    }

    private var checkTitle: String {
        if checker.isChecking {
            return "Checking \(min(checker.checked + 1, max(1, checker.total))) of \(max(1, checker.total))…"
        }
        return checker.lastRun.map { "Checked \(Format.relative.localizedString(for: $0, relativeTo: Date()))" } ?? "Not checked yet"
    }

    // MARK: Downloads & storage

    private var storageSection: some View {
        section("Downloads & storage") {
            buttonRow("internaldrive", "Storage", subtitle: storageSummary) { showStorage = true }
            divider
            toggleRow("wifi", "Download only on Wi-Fi", subtitle: wifiSubtitle,
                      subtitleTint: waitingForWifi ? Theme.amber : Theme.tertiaryText,
                      isOn: Binding(get: { downloads.wifiOnly }, set: { downloads.setWifiOnly($0) }))
            divider
            toggleRow("trash.circle", "Delete chapters after reading",
                      subtitle: "Removes a downloaded chapter once you reach its last page",
                      isOn: readerBinding(\.deleteAfterReading))
            divider
            row("photo.on.rectangle", "Image cache limit", subtitle: "Images viewed longest ago are removed first") {
                Menu {
                    Picker("Image cache limit", selection: $cacheLimit) {
                        ForEach(ImageCacheLimit.allCases) { limit in
                            Text(limit.title).tag(limit)
                        }
                    }
                } label: {
                    menuLabel(cacheLimit.title)
                }
            }
            divider
            // Storage has the same action, but it's a sheet away; this sits next to the limit it relates to.
            Button {
                Task { await clearCache() }
            } label: {
                row("xmark.bin", "Clear image cache", subtitle: "Pages and covers kept from online reading") {
                    if clearingCache || cacheBytes == nil {
                        ProgressView().tint(Theme.secondaryText)
                    } else if let cacheBytes {
                        Text(Format.bytes(cacheBytes))
                            .font(Theme.ui(13, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .disabled(clearingCache || cacheBytes == 0)
            .opacity(cacheBytes == 0 ? Theme.disabledOpacity : 1)
        }
    }

    /// Paused only because of the Wi-Fi rule, with chapters waiting.
    private var waitingForWifi: Bool { downloads.isWaitingForWifi && downloads.pendingCount > 0 }

    private var wifiSubtitle: String {
        guard waitingForWifi else { return "Downloads pause on mobile data" }
        let count = downloads.pendingCount
        return "Waiting for Wi-Fi · \(count) \(count == 1 ? "chapter" : "chapters")"
    }

    private func clearCache() async {
        clearingCache = true
        await Task.detached(priority: .userInitiated) { SourceImageCache.clear() }.value
        clearingCache = false
        Haptics.success()
        await measureCache()
    }

    private var storageSummary: String {
        let downloaded = downloads.totalBytes > 0 ? "\(Format.bytes(downloads.totalBytes)) downloaded" : "No downloads"
        guard let cacheBytes else { return downloaded }
        return "\(downloaded) · \(Format.bytes(cacheBytes)) image cache"
    }

    /// Sizing walks every cached file, so it runs off the main thread.
    private func measureCache() async {
        let bytes = await Task.detached(priority: .utility) { SourceImageCache.diskUsage }.value
        withAnimation(Theme.spring) { cacheBytes = bytes }
    }

    // MARK: Sources

    private var sourcesSection: some View {
        section("Sources") {
            buttonRow("puzzlepiece.extension", "Manage sources",
                      subtitle: sources.installed.isEmpty ? "Add sources and repositories"
                                                          : "\(sources.installed.count) \(sources.installed.count == 1 ? "source" : "sources") installed") {
                showSourceManager = true
            }
            divider
            toggleRow("exclamationmark.shield", "Show 18+ sources", subtitle: "Include adult sources when browsing and searching",
                      isOn: Binding(get: { sources.showAdultSources }, set: { sources.setShowAdultSources($0) }))
        }
    }

    // MARK: Data & backup

    private var dataSection: some View {
        section("Data & backup") {
            // Captured here on the main actor; the export itself is written off it.
            ShareLink(item: LibraryExport(contents: BackupContents(library: library, sources: sources)),
                      preview: SharePreview("Poyomi Library Backup", image: Image(systemName: "books.vertical"))) {
                row("square.and.arrow.up", "Export backup", subtitle: "Books, progress, covers, sources and settings as JSON") { chevron }
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            divider
            buttonRow("square.and.arrow.down", "Import backup", subtitle: restoreStatus ?? "Merge a Poyomi backup into this library") {
                showImporter = true
            }
            .disabled(restoreStatus != nil)
            divider
            autoBackupRows
            divider
            buttonRow("sparkles", "Add sample books", subtitle: "A dozen titles to explore Poyomi") {
                Haptics.soft()
                withAnimation(Theme.spring) { library.loadSamples() }
            }
            divider
            buttonRow("trash", "Erase library", subtitle: "Start over from scratch", destructive: true) { confirmErase = true }
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            importMessage = error.localizedDescription
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let result = try library.importBackup(data)
                if let preferences = result.preferences { applyRestored(preferences) }
                let plan = SourceRestorePlan(result, installedKeys: Set(sources.installed.map(\.key)),
                                             knownRepositories: sources.repositories)
                Haptics.success()
                if plan.isEmpty {
                    importMessage = result.summary(reinstalling: 0)
                } else {
                    // The library is already imported; only installing sources waits for a yes.
                    pendingRestore = PendingRestore(result: result, plan: plan, summary: result.summary(reinstalling: 0))
                }
            } catch {
                Haptics.warning()
                importMessage = "That file isn't a Poyomi backup."
            }
        }
    }

    /// Applies settings from a backup, then refreshes the copies this screen and the download queue keep in memory.
    /// `@AppStorage` values follow `UserDefaults` on their own.
    private func applyRestored(_ preferences: BackupPreferences) {
        preferences.apply()
        reader = ReaderSettings.load()
        downloads.setWifiOnly(AppSettings.downloadsWifiOnly)
    }

    // MARK: Automatic backups

    @ViewBuilder
    private var autoBackupRows: some View {
        row("calendar.badge.clock", "Automatic backups", subtitle: "Saved to Poyomi's folder in the Files app") {
            Menu {
                Picker("Automatic backups", selection: $backupFrequency) {
                    ForEach(AutoBackupFrequency.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
            } label: {
                menuLabel(backupFrequency.title)
            }
        }
        if backupFrequency != .off {
            divider
            row("tray.full", "Keep", subtitle: "Older automatic backups are deleted") {
                Menu {
                    Picker("Keep", selection: $backupKeep) {
                        ForEach(AutoBackup.keepOptions, id: \.self) { count in
                            Text("\(count) backups").tag(count)
                        }
                    }
                } label: {
                    menuLabel("\(backupKeep) backups")
                }
            }
        }
        divider
        Button { backUpNow() } label: {
            row("archivebox", "Back up now", subtitle: backupSubtitle) {
                if backingUp {
                    ProgressView().tint(Theme.secondaryText)
                } else {
                    chevron
                }
            }
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .disabled(backingUp)
        .alert("Couldn't back up", isPresented: Binding(get: { backupError != nil }, set: { if !$0 { backupError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(backupError ?? "")
        }
        if let filesURL {
            divider
            Button {
                // The app's folder only shows in Files once it has something in it.
                try? FileManager.default.createDirectory(at: AutoBackup.directory, withIntermediateDirectories: true)
                openURL(filesURL)
            } label: {
                row("folder", "Show in Files", subtitle: "Backups are in the Backups folder") {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            .buttonStyle(PressableStyle(scale: 0.98))
        }
    }

    private var backupSubtitle: String {
        if backingUp { return "Backing up…" }
        if backedUpJustNow { return "Backed up just now" }
        guard lastBackup > 0 else { return "No backups yet" }
        let date = Date(timeIntervalSince1970: lastBackup)
        return "Last backup \(Format.relative.localizedString(for: date, relativeTo: Date()))"
    }

    /// Opens the Files app at Poyomi's folder. Nil, hiding the row, where Files can't be opened this way.
    private var filesURL: URL? {
        guard let url = URL(string: "shareddocuments://" + URL.documentsDirectory.path(percentEncoded: true)),
              UIApplication.shared.canOpenURL(url) else { return nil }
        return url
    }

    private func backUpNow() {
        Haptics.tap()
        backingUp = true
        backedUpJustNow = false
        Task { @MainActor in
            do {
                // Nil when an automatic backup was already being written; that one stands in for this.
                if try await AutoBackup.backUp(library: library, sources: sources) != nil {
                    Haptics.success()
                    backedUpJustNow = true
                }
            } catch {
                Haptics.warning()
                backupError = error.localizedDescription
            }
            backingUp = false
        }
    }

    /// Adds the backup's repositories and reinstalls its sources after the library import, which is already applied,
    /// so a failure here only affects sources.
    private func restoreSources(_ result: BackupImportResult) {
        Task { @MainActor in
            let restored = await sources.restore(repositories: result.repositories, sources: result.sources) { done, total in
                restoreStatus = done < total ? "Reinstalling sources… \(done + 1) of \(total)" : "Finishing up…"
            }
            restoreStatus = nil
            if !restored.failed.isEmpty {
                Haptics.warning()
                importMessage = "Couldn't reinstall \(restored.failed.joined(separator: ", ")). You can add them again from the source list."
            } else if !restored.installed.isEmpty {
                importMessage = "Reinstalled \(restored.installed.count) \(restored.installed.count == 1 ? "source" : "sources")."
            }
        }
    }

    // MARK: About

    private var aboutSection: some View {
        section("About") {
            row("info.circle", "Poyomi", subtitle: versionText) { EmptyView() }
            divider
            Text("Poyomi doesn't host or provide any content. Sources come from repositories you add.")
                .font(Theme.ui(13))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 8)
            if let url = URL(string: "https://github.com/PogoPocoyo/Poyomi") {
                divider
                Link(destination: url) {
                    row("chevron.left.forwardslash.chevron.right", "Source code", subtitle: "github.com/PogoPocoyo/Poyomi") {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.tertiaryText)
                    }
                }
                .buttonStyle(PressableStyle(scale: 0.98))
            }
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String else { return "Version unknown" }
        if let build = info?["CFBundleVersion"] as? String { return "Version \(version) (\(build))" }
        return "Version \(version)"
    }

    // MARK: Building blocks

    /// A titled card. Rows inside are separated with `divider`.
    private func section<Content: View>(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Scroll target for the jump bar, reaching above the card so it lands below the pinned chips.
            Color.clear
                .frame(height: 70)
                .id(title)
                .padding(.top, -70)
                .frame(height: 0)
            Text(title).sectionTitle()
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 4) {
                content()
            }
            .card(padding: 16, radius: 24)
            if let footer {
                Text(footer)
                    .font(Theme.ui(12))
                    .foregroundStyle(Theme.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }

    /// Icon, title and subtitle with any trailing control (a value, a menu, a button).
    private func row<Trailing: View>(_ symbol: String, _ title: String, subtitle: String? = nil, destructive: Bool = false,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            SettingsRowLabel(symbol: symbol, title: title, subtitle: subtitle, destructive: destructive)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    /// A whole-row button ending in a chevron. `enabled: false` also dims it.
    private func buttonRow(_ symbol: String, _ title: String, subtitle: String? = nil, destructive: Bool = false,
                           enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            row(symbol, title, subtitle: subtitle, destructive: destructive) { chevron }
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .disabled(!enabled)
        .opacity(enabled ? 1 : Theme.disabledOpacity)
    }

    private func toggleRow(_ symbol: String, _ title: String, subtitle: String? = nil, subtitleTint: Color = Theme.tertiaryText,
                           isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            SettingsRowLabel(symbol: symbol, title: title, subtitle: subtitle, subtitleTint: subtitleTint)
        }
        .tint(Theme.amber)
        .padding(.vertical, 8)
    }

    private func menuLabel(_ text: String) -> some View {
        HStack(spacing: 4) {
            Text(text)
                .font(Theme.ui(14, .semibold))
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(Theme.amber)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Theme.tertiaryText)
    }

    private var divider: some View {
        Divider().overlay(Theme.hairline)
    }
}

/// The leading part of a settings row: a tinted icon disc, a title and an optional subtitle.
/// Shared with the Updates feed's notification switch and the Insights link to Settings.
struct SettingsRowLabel: View {
    var symbol: String?
    var title: String
    var subtitle: String?
    var tint: Color
    var subtitleTint: Color
    var destructive: Bool

    init(symbol: String? = nil, title: String, subtitle: String? = nil, tint: Color = Theme.amber,
         subtitleTint: Color = Theme.tertiaryText, destructive: Bool = false) {
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
        self.subtitleTint = subtitleTint
        self.destructive = destructive
    }

    private var accent: Color { destructive ? Theme.ember : tint }

    var body: some View {
        HStack(spacing: 14) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(accent.opacity(0.12)))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.ui(15, .semibold))
                    .foregroundStyle(destructive ? Theme.ember : Theme.paper)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(Theme.ui(12))
                        .foregroundStyle(subtitleTint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct PendingRestore {
    let result: BackupImportResult
    let plan: SourceRestorePlan
    let summary: String
}

/// Transferable wrapper so ShareLink can export a backup file. Built the same way as automatic backups.
struct LibraryExport: Transferable {
    let contents: BackupContents

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { export in
            let stamp = Date().formatted(.iso8601.year().month().day())
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Poyomi Backup \(stamp).json")
            let data = try export.contents.encoded()
            try data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
