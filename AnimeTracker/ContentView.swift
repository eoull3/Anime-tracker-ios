import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var scenePhase
    /// 0 الرئيسية، 1 قائمتي، 2 الجدول، 3 إحصائيات، 4 الإعدادات.
    /// «اكتشف» لم يعد تبويبًا: يُفتح من «قائمتي»، و«الأصدقاء»
    /// يُفتح من داخل «الإعدادات».
    @State private var selectedTab = 0

    private var colorScheme: ColorScheme? {
        switch store.appearanceMode {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeView(onOpenSettings: { selectedTab = 4 },
                     onOpenSchedule: { selectedTab = 2 })
                .tabItem {
                    Label("الرئيسية", systemImage: "house.fill")
                }
                .tag(0)

            MyListView(onOpenSettings: { selectedTab = 4 })
                .tabItem {
                    Label("قائمتي", systemImage: "play.rectangle.fill")
                }
                .tag(1)

            ScheduleView()
                .tabItem {
                    Label("الجدول", systemImage: "calendar")
                }
                .tag(2)

            NavigationStack {
                StatsView()
            }
            .tabItem {
                Label("إحصائيات", systemImage: "chart.bar.fill")
            }
            .tag(3)

            SettingsView()
                .tabItem {
                    Label("الإعدادات", systemImage: "gearshape.fill")
                }
                .tag(4)

            NewsView()
                .tabItem {
                    Label("الأخبار", systemImage: "newspaper.fill")
                }
                .tag(5)
        }
        .tint(Color(hex: store.accentColorHex) ?? Color.accentColor)
        .preferredColorScheme(colorScheme)
        .environment(\.layoutDirection, store.interfaceDirection == "ltr" ? .leftToRight : .rightToLeft)
        .onAppear {
            store.refreshAppleCredentialState()
            store.syncStremioIfConnected()
            Task {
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
