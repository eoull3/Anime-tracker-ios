import SwiftUI

@main
struct AnimeTrackerApp: App {
    @StateObject private var store: Store

    init() {
        // Tracked-episode category («تراجع» action) + delegate must
        // be registered at launch so a notification tap that cold-
        // starts the app is delivered. Store init installs the
        // actual undo closure; registering again there is harmless.
        NotificationService.registerCategoriesAndDelegate()
        let store = Store()
        _store = StateObject(wrappedValue: store)
        // BGTaskScheduler handlers must be registered before the app
        // finishes launching.
        BackgroundRefreshService.register(store: store)
        BackgroundRefreshService.schedule()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
        }
    }
}
