import BackgroundTasks
import Foundation
import Observation
import os
import UserNotifications

/// A navigation request from outside the view tree (a notification tap) or from a screen without the path.
struct RouteRequest: Equatable {
    let id = UUID()
    var route: Route
    /// Replace the whole stack (and switch to the Library tab) instead of pushing.
    var reset: Bool
    /// Replace the screen on top instead of pushing, e.g. a series page whose series moved to another source.
    var replacesTop = false
}

/// Lets code outside `RootView` ask it to navigate. `RootView` owns the `NavigationStack` path and consumes requests.
@MainActor
@Observable
final class AppRouter {
    var pending: RouteRequest?
    /// A search sheet asked for by a screen below the root (a series' "Find on another source"); RootView opens it.
    var pendingSearch: SearchRequest?

    func openSearch(_ request: SearchRequest) { pendingSearch = request }

    func push(_ route: Route) { pending = RouteRequest(route: route, reset: false) }

    func replaceTop(with route: Route) { pending = RouteRequest(route: route, reset: false, replacesTop: true) }

    /// Opens a series from a notification, or the updates feed when the notification covered several series.
    func open(bookID: UUID?) {
        pending = RouteRequest(route: bookID.map(Route.book) ?? .updates, reset: true)
    }
}

/// Shows update banners while the app is open and routes notification taps.
final class NotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate {
    private let router: AppRouter
    /// The notification center holds its delegate weakly.
    private static var installed: NotificationCenterDelegate?

    private init(router: AppRouter) {
        self.router = router
    }

    @MainActor
    static func install(router: AppRouter) {
        let delegate = NotificationCenterDelegate(router: router)
        installed = delegate
        UNUserNotificationCenter.current().delegate = delegate
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let raw = response.notification.request.content.userInfo[UpdateNotifications.bookIDKey] as? String
        let bookID = raw.flatMap { UUID(uuidString: $0) }
        let router = self.router
        Task { @MainActor in router.open(bookID: bookID) }
        completionHandler()
    }
}

/// Best-effort background update checks, plus a due automatic backup. iOS decides when (and whether) they run;
/// the foreground check and the backup when the app is left are the reliable paths.
enum BackgroundRefresh {
    static let identifier = "com.pogopocoyo.poyomi.refresh"

    /// Must run before the app finishes launching (`PoyomiApp.init`). The handler runs on a background queue and hops
    /// to the main actor for the check.
    static func register(checker: UpdateChecker, sources: SourceManager) {
        _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refresh, checker: checker, sources: sources)
        }
    }

    /// Asks for the next refresh no sooner than an hour from now. Fails quietly where unsupported (simulator).
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            SourceLog.logger.debug("Background refresh not scheduled: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func handle(_ task: BGAppRefreshTask, checker: UpdateChecker, sources: SourceManager) {
        // Queue the next one first so a run that gets cut short still leaves one scheduled.
        schedule()
        // A source request in flight can outlast the expiration, so expiry completes the task itself;
        // the lock makes sure it is completed exactly once.
        let completed = OSAllocatedUnfairLock(initialState: false)
        let complete: @Sendable (Bool) -> Void = { success in
            let first = completed.withLock { done -> Bool in
                defer { done = true }
                return !done
            }
            if first { task.setTaskCompleted(success: success) }
        }
        let work = Task { @MainActor in
            let found = await checker.checkAll(budget: 20)
            await UpdateNotifications.post(found, library: checker.library)
            if !Task.isCancelled {
                do {
                    try await AutoBackup.backUpIfDue(library: checker.library, sources: sources)
                } catch {
                    SourceLog.logger.error("Automatic backup failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            complete(!Task.isCancelled)
        }
        task.expirationHandler = {
            work.cancel()
            complete(false)
        }
    }
}
