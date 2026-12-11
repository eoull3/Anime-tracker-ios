import SwiftUI

@main
struct AnimeTrackerApp: App {
    @StateObject private var store: Store

    init() {
        let store = Store()
        _store = StateObject(wrappedValue: store)
        // BGTaskScheduler handlers must be registered before the app
        // finishes launching.
        BackgroundRefreshService.register(store: store)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}
