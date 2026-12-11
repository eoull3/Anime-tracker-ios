import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab = 0

    private var colorScheme: ColorScheme? {
        switch store.appearanceMode {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some View {
        // Anitr is a tracker first: "قائمتي" (continue watching) is
        // the home tab, Discover is secondary, and stats/friends
        // live together under "المزيد".
        TabView(selection: $selectedTab) {
            MyListView()
                .tabItem {
                    Label("قائمتي", systemImage: "play.rectangle.fill")
                }
                .tag(0)

            DiscoverView(selectedTab: $selectedTab)
                .tabItem {
                    Label("اكتشف", systemImage: "sparkles")
                }
                .tag(1)

            MoreView()
                .tabItem {
                    Label("المزيد", systemImage: "ellipsis.circle.fill")
                }
                .tag(2)

            SettingsView()
                .tabItem {
                    Label("الإعدادات", systemImage: "gearshape.fill")
                }
                .tag(3)
        }
        .tint(.purple)
        .preferredColorScheme(colorScheme)
        .environment(\.layoutDirection, store.interfaceDirection == "ltr" ? .leftToRight : .rightToLeft)
        .onAppear {
            store.syncStremioIfConnected()
            Task {
                await store.refreshNotificationStatus()
                // Rebuilds notifications, which also resets the
                // day-6 signing-renewal reminder.
                await store.refreshNotifications()
                if !store.stremioConnected {
                    await store.refreshNextEpisodeInfo()
                }
            }
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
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

// MARK: - More (stats + friends)

private struct MoreView: View {
    var body: some View {
        NavigationStack {
            List {
                NavigationLink {
                    StatsView()
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("إحصائيات")
                                .font(.headline)
                            Text("ساعات المشاهدة، سلسلة الأيام والإنجازات")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    } icon: {
                        Image(systemName: "chart.bar.fill")
                            .foregroundColor(.purple)
                    }
                    .padding(.vertical, 6)
                }

                NavigationLink {
                    FriendsView()
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("الأصدقاء")
                                .font(.headline)
                            Text("صدّر قائمتك وقارنها مع قائمة صديقك")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    } icon: {
                        Image(systemName: "person.2.fill")
                            .foregroundColor(.purple)
                    }
                    .padding(.vertical, 6)
                }
            }
            .navigationTitle("المزيد")
        }
    }
}
