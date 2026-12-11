import BackgroundTasks
import Foundation

/// Background refresh for Nexep via `BGAppRefreshTask`.
///
/// The task syncs Stremio (when linked), refreshes next-episode air
/// dates from TMDB and rebuilds local notifications, so tracking and
/// alerts stay fresh even when the app is not opened for a while.
///
/// Honest limitation: iOS decides if and when the task actually
/// runs (based on usage patterns, battery, Low Power Mode and the
/// Background App Refresh setting). `earliestBeginDate` is only the
/// soonest we ask for, never a guarantee.
enum BackgroundRefreshService {

    /// Must match `BGTaskSchedulerPermittedIdentifiers` in Info.plist.
    static let taskIdentifier = "com.ghazoul.animetracker.refresh"

    /// Registers the launch handler. Must be called before the app
    /// finishes launching, so it is invoked from `AnimeTrackerApp.init`.
    static func register(store: Store) {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refreshTask, store: store)
        }
    }

    /// Asks iOS to wake the app in the background, no sooner than
    /// ~30 minutes from now. Called when the app enters the
    /// background and again from inside the task itself so the
    /// chain never breaks. Submitting replaces any pending request
    /// with the same identifier.
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Background refresh may be disabled by the user or the
            // system; foreground sync still covers everything.
        }
    }

    private static func handle(_ task: BGAppRefreshTask, store: Store) {
        // Keep the chain going even if this run fails or expires.
        schedule()

        let work = Task { @MainActor in
            await store.performBackgroundRefresh()
        }
        task.expirationHandler = {
            work.cancel()
        }
        Task {
            let success = await work.value
            task.setTaskCompleted(success: success)
        }
    }
}
