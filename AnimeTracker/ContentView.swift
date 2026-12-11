import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var scenePhase
    /// 0 الرئيسية، 1 قائمتي، 2 الجدول، 3 الأخبار، 4 الملف الشخصي.
    /// خمسة تبويبات فقط حتى لا يطوي iOS الزائد في قائمة More
    /// سادة (3.2): الإحصائيات والقوائم والأصدقاء والإعدادات
    /// روابط مصممة داخل الملف الشخصي، و«اكتشف» من «قائمتي».
    @State private var selectedTab = 0
    /// Pushes Settings inside the profile tab (from Home / Discover).
    @State private var settingsRequested = false

    private var colorScheme: ColorScheme? {
        switch store.appearanceMode {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    /// Tapping «الرئيسية» while already on it opens the
    /// «تخصيص الرئيسية» sheet (handled in HomeView).
    private var tabSelection: Binding<Int> {
        Binding(
            get: { selectedTab },
            set: { newValue in
                if newValue == 0, selectedTab == 0 {
                    NotificationCenter.default.post(name: .customizeHome, object: nil)
                }
                selectedTab = newValue
            }
        )
    }

    var body: some View {
        TabView(selection: tabSelection) {
            HomeView(onOpenSettings: { selectedTab = 4; settingsRequested = true },
                     onOpenSchedule: { selectedTab = 2 })
                .tabItem {
                    Label("الرئيسية", systemImage: "house.fill")
                }
                .tag(0)

            DiscoverView(onOpenSettings: { selectedTab = 4; settingsRequested = true }, embedded: true)
                .tabItem {
                    Label("بحث", systemImage: "magnifyingglass")
                }
                .tag(1)

            ScheduleView()
                .tabItem {
                    Label("الجدول", systemImage: "calendar")
                }
                .tag(2)

            NewsView()
                .tabItem {
                    Label("الأخبار", systemImage: "newspaper.fill")
                }
                .tag(3)

            NavigationStack {
                ProfileView(settingsRequested: $settingsRequested)
            }
            .tabItem {
                Label("الملف الشخصي", systemImage: "person.crop.circle.fill")
            }
            .tag(4)
        }
        .tint(Color(hex: store.accentColorHex) ?? Color.accentColor)
        .preferredColorScheme(colorScheme)
        .environment(\.layoutDirection, store.interfaceDirection == "ltr" ? .leftToRight : .rightToLeft)
        .onAppear {
            store.refreshAppleCredentialState()
            store.syncStremioIfConnected()
            Task {
                await store.refreshGoogleProfile()
                await store.refreshNotificationStatus()
                // Rebuilds notifications, which also resets the
                // day-6 signing-renewal reminder.
                await store.refreshNotifications()
                if !store.stremioConnected {
                    await store.refreshNextEpisodeInfo()
                }
                await store.checkSequels()
            }
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
                store.refreshAppleCredentialState()
                store.syncStremioIfConnected()
                Task {
                    await store.refreshNotifications()
                    if !store.stremioConnected {
                        await store.refreshNextEpisodeInfo()
                    }
                }
            case .background:
                BackgroundRefreshService.schedule()
            default:
                break
            }
        }
    }
}
