import SwiftUI

@main
struct PoyomiApp: App {
    @State private var library: LibraryStore
    @State private var sources: SourceManager
    @State private var downloads: DownloadStore
    @State private var checker: UpdateChecker
    @State private var router: AppRouter
    @State private var history: HistoryStore
    @State private var lock = AppLock()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let demo = arguments.contains("-PoyomiDemo")
        let store = LibraryStore(fileName: demo ? "library-demo.json" : "library.json")
        if demo && store.books.isEmpty { store.loadSamples() }
        _library = State(initialValue: store)
        _history = State(initialValue: HistoryStore(fileName: demo ? "history-demo.json" : "history.json"))
        let sourceManager = SourceManager()
        _sources = State(initialValue: sourceManager)
        let downloadStore = DownloadStore(sources: sourceManager)
        _downloads = State(initialValue: downloadStore)
        // Plain instances first: the background task handler and the notification delegate need these same objects.
        let updateChecker = UpdateChecker(library: store, sources: sourceManager, downloads: downloadStore)
        _checker = State(initialValue: updateChecker)
        let appRouter = AppRouter()
        _router = State(initialValue: appRouter)
        NotificationCenterDelegate.install(router: appRouter)
        BackgroundRefresh.register(checker: updateChecker, sources: sourceManager)
        // Deferred so launch isn't competing with a walk over the image cache.
        SourceImageCache.scheduleTrim(after: 8)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(sources)
                .environment(downloads)
                .environment(checker)
                .environment(router)
                .environment(history)
                .environment(lock)
                // The lock's own window covers sheets and the reader too; this covers the first frame before it's up.
                .overlay { if lock.isLocked { AppLockScreen(lock: lock) } }
                .preferredColorScheme(.dark)
                .task { await foregroundCheck() }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in lock.sceneChanged(to: phase) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                library.saveNow()
                history.saveNow()
            }
            switch phase {
            case .active:
                Task { await foregroundCheck() }
            case .background:
                if library.books.contains(where: \.isSeries) || AppSettings.autoBackupFrequency != .off {
                    BackgroundRefresh.schedule()
                }
                AutoBackup.backUpInBackgroundIfDue(library: library, sources: sources)
            default:
                break
            }
        }
    }

    /// Throttled check when the app comes forward; `checkIfDue` skips it while another run is going.
    private func foregroundCheck() async {
        let found = await checker.checkIfDue()
        await UpdateNotifications.post(found, library: library)
    }
}

/// Launch arguments used for automated screenshots, e.g. `-PoyomiTab desk -PoyomiOpenBook 2`.
enum LaunchOptions {
    static var arguments: [String] { ProcessInfo.processInfo.arguments }

    static func value(after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}
