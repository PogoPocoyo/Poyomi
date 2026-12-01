import Foundation
import os
import UIKit

/// How often a backup is written to the Backups folder without asking.
enum AutoBackupFrequency: String, CaseIterable, Identifiable {
    case off, daily, weekly
    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .daily: "Daily"
        case .weekly: "Weekly"
        }
    }

    /// Shortest gap between automatic backups. A little under a day or a week, so a backup made at about the same
    /// time each day isn't skipped for being a few minutes early.
    var interval: TimeInterval? {
        switch self {
        case .off: nil
        case .daily: 20 * 60 * 60
        case .weekly: (7 * 24 - 4) * 60 * 60
        }
    }
}

/// Everything a backup file holds apart from covers. Captured on the main actor, so the file can be built off it.
struct BackupContents {
    var snapshot: LibrarySnapshot
    var repositories: [String]
    var sources: [BackupSource]
    var preferences: BackupPreferences?

    /// The backup with the covers its books use. Reads every cover file, so call it off the main actor.
    func backup(exported: Date = Date()) -> LibraryBackup {
        var covers: [String: Data] = [:]
        for book in snapshot.books {
            if let file = book.coverFile, let data = CoverStore.data(named: file) { covers[file] = data }
        }
        return LibraryBackup(exported: exported, library: snapshot, covers: covers,
                             repositories: repositories, sources: sources, preferences: preferences)
    }

    /// The backup file's bytes; the same format whether exported by hand or written automatically.
    func encoded(exported: Date = Date()) throws -> Data {
        try JSONEncoder.poyomi.encode(backup(exported: exported))
    }
}

extension BackupContents {
    /// The library, sources and settings as they are now.
    @MainActor
    init(library: LibraryStore, sources: SourceManager, defaults: UserDefaults = .standard) {
        self.init(snapshot: library.snapshot, repositories: sources.repositories,
                  sources: sources.installed.map { BackupSource($0) }, preferences: BackupPreferences.collect(from: defaults))
    }
}

/// Backups written to Documents/Backups, which the Files app shows in Poyomi's folder. Old ones are pruned so only
/// the newest few are kept; files that don't follow the backup naming are never touched.
enum AutoBackup {
    static let keepOptions = [3, 7, 14]
    static let defaultKeep = 7

    static var directory: URL {
        URL.documentsDirectory.appendingPathComponent("Backups", isDirectory: true)
    }

    /// Whether an automatic backup should run now. Never when off; straight away when there's been none yet.
    static func isDue(last: Date?, now: Date, frequency: AutoBackupFrequency) -> Bool {
        guard let interval = frequency.interval else { return false }
        guard let last else { return true }
        // A clock set back leaves the last backup in the future; back up rather than wait for it.
        return last > now || now.timeIntervalSince(last) >= interval
    }

    /// "Poyomi-2026-12-01-0930.json". Fixed-width, so names sort in date order.
    static func fileName(for date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return "Poyomi-\(formatter.string(from: date)).json"
    }

    /// Whether `name` is a backup this app wrote. Anything else in the folder, renamed copies included, is left alone.
    static func isBackupFile(_ name: String) -> Bool {
        // ASCII digits only: `\d` would also match other scripts' digits.
        name.range(of: #"^Poyomi-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{4}\.json$"#, options: .regularExpression) != nil
    }

    /// The backups to delete so only the newest `keep` remain.
    static func filesToPrune(_ names: [String], keep: Int) -> [String] {
        let backups = names.filter { AutoBackup.isBackupFile($0) }.sorted(by: >)
        return Array(backups.dropFirst(max(0, keep)))
    }

    /// Writes a backup file into `folder`, then prunes. Encoding a large library takes a while, so this runs off the main actor.
    static func write(_ contents: BackupContents, date: Date, keep: Int, to folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName(for: date))
        try contents.encoded(exported: date).write(to: url, options: .atomic)
        prune(in: folder, keep: keep, sparing: url.lastPathComponent)
        return url
    }

    /// `sparing` is the file just written: it always stays, even if a clock set back gave it an older name.
    static func prune(in folder: URL, keep: Int, sparing: String? = nil) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { return }
        let others = names.filter { $0 != sparing }
        let keepOthers = sparing.map { names.contains($0) } == true ? keep - 1 : keep
        for name in filesToPrune(others, keep: keepOthers) {
            try? manager.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    // MARK: Running

    /// Set while a backup is being written, so a background run and "Back up now" never overlap.
    @MainActor private static var isRunning = false

    /// Writes a backup to the Backups folder now. Returns nil, writing nothing, when one is already being written.
    @MainActor
    @discardableResult
    static func backUp(library: LibraryStore, sources: SourceManager) async throws -> URL? {
        guard !isRunning else { return nil }
        isRunning = true
        defer { isRunning = false }
        let contents = BackupContents(library: library, sources: sources)
        let keep = AppSettings.autoBackupKeep
        let now = Date()
        let folder = directory
        let url = try await Task.detached(priority: .utility) {
            try AutoBackup.write(contents, date: now, keep: keep, to: folder)
        }.value
        AppSettings.lastAutoBackup = now
        return url
    }

    /// Backs up if automatic backups are on and one is due. An empty library is skipped, so a library that failed to
    /// load (or was erased) never rotates the good backups out.
    @MainActor
    @discardableResult
    static func backUpIfDue(library: LibraryStore, sources: SourceManager, now: Date = Date()) async throws -> URL? {
        guard !library.books.isEmpty, isDue(last: AppSettings.lastAutoBackup, now: now, frequency: AppSettings.autoBackupFrequency) else { return nil }
        return try await backUp(library: library, sources: sources)
    }

    /// Called as the app moves to the background: a due backup runs inside a short background task, so iOS doesn't
    /// suspend the app halfway through. If time runs out the atomic write leaves no partial file.
    @MainActor
    static func backUpInBackgroundIfDue(library: LibraryStore, sources: SourceManager) {
        guard !isRunning, isDue(last: AppSettings.lastAutoBackup, now: Date(), frequency: AppSettings.autoBackupFrequency) else { return }
        let token = BackgroundTaskToken()
        token.id = UIApplication.shared.beginBackgroundTask(withName: "Automatic backup") {
            // iOS calls this on the main thread.
            MainActor.assumeIsolated {
                token.work?.cancel()
                token.end()
            }
        }
        token.work = Task { @MainActor in
            do {
                try await AutoBackup.backUpIfDue(library: library, sources: sources)
            } catch {
                SourceLog.logger.error("Automatic backup failed: \(error.localizedDescription, privacy: .public)")
            }
            token.end()
        }
    }
}

/// A background task held open while a backup finishes, ended exactly once.
@MainActor
private final class BackgroundTaskToken {
    var id: UIBackgroundTaskIdentifier = .invalid
    var work: Task<Void, Never>?

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
