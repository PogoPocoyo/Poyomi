import SwiftUI

@main
struct PoyomiApp: App {
    @State private var library: LibraryStore
    @State private var sources: SourceManager
    @State private var downloads: DownloadStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let demo = arguments.contains("-PoyomiDemo")
        let store = LibraryStore(fileName: demo ? "library-demo.json" : "library.json")
        if demo && store.books.isEmpty { store.loadSamples() }
        _library = State(initialValue: store)
        let sourceManager = SourceManager()
        _sources = State(initialValue: sourceManager)
        _downloads = State(initialValue: DownloadStore(sources: sourceManager))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(sources)
                .environment(downloads)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { library.saveNow() }
        }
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
