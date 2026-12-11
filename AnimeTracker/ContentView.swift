import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            MyListView()
                .tabItem {
                    Label("قائمتي", systemImage: "list.bullet.rectangle.portrait.fill")
                }
                .tag(0)

            DiscoverView(selectedTab: $selectedTab)
                .tabItem {
                    Label("اكتشف", systemImage: "sparkles")
                }
                .tag(1)

            StatsView()
                .tabItem {
                    Label("إحصائيات", systemImage: "chart.bar.fill")
                }
                .tag(2)

            FriendsView()
                .tabItem {
                    Label("الأصدقاء", systemImage: "person.2.fill")
                }
                .tag(3)

            SettingsView()
                .tabItem {
                    Label("الإعدادات", systemImage: "gearshape.fill")
                }
                .tag(4)
        }
        .tint(.purple)
        .preferredColorScheme(.dark)
        .environment(\.layoutDirection, .rightToLeft)
        .onAppear {
            store.syncStremioIfConnected()
            Task {
                await store.refreshNotificationStatus()
                await store.refreshNextEpisodeInfo()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                store.syncStremioIfConnected()
                Task { await store.refreshNotifications() }
            }
        }
    }
}
