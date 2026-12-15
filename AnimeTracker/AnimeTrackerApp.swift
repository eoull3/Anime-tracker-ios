import SwiftUI
import UIKit

@main
struct AnimeTrackerApp: App {
    @UIApplicationDelegateAdaptor(QuickActionDelegate.self)
    private var quickActionDelegate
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

/// Home Screen quick actions (Nexep 4.6): long-press the icon
/// to jump to continue-watching / search / schedule. Static
/// shortcut items live in Info.plist; no entitlement needed.
final class QuickActionDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let action = shortcutItem.type
            .replacingOccurrences(of: "com.ghazoul.animetracker.", with: "")
        NotificationCenter.default.post(
            name: .nexepQuickAction, object: action)
        completionHandler(true)
    }
}
