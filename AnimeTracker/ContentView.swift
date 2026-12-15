import SwiftUI
import CoreSpotlight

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
    @State private var spotlightEntry: AnimeEntry?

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
                .toolbar(.hidden, for: .tabBar)
                .tag(0)

            DiscoverView(onOpenSettings: { selectedTab = 4; settingsRequested = true }, embedded: true)
                .tabItem {
                    Label("بحث", systemImage: "magnifyingglass")
                }
                .toolbar(.hidden, for: .tabBar)
            .tag(1)

            ScheduleView()
                .tabItem {
                    Label("الجدول", systemImage: "calendar")
                }
                .toolbar(.hidden, for: .tabBar)
            .tag(2)

            NewsView()
                .tabItem {
                    Label("الأخبار", systemImage: "newspaper.fill")
                }
                .toolbar(.hidden, for: .tabBar)
            .tag(3)

            NavigationStack {
                ProfileView(settingsRequested: $settingsRequested)
            }
            .tabItem {
                Label("الملف الشخصي", systemImage: "person.crop.circle.fill")
            }
            .toolbar(.hidden, for: .tabBar)
            .tag(4)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { pillTabBar }
        .tint(Color(hex: store.accentColorHex) ?? Color.accentColor)
        .preferredColorScheme(colorScheme)
        .environment(\.layoutDirection, store.interfaceDirection == "ltr" ? .leftToRight : .rightToLeft)
        .onReceive(NotificationCenter.default.publisher(
            for: .nexepQuickAction)) { note in
            switch note.object as? String {
            case "continue": selectedTab = 0
            case "search": selectedTab = 1
            case "schedule": selectedTab = 2
            default: break
            }
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let identifier = activity.userInfo?[
                CSSearchableItemActivityIdentifier] as? String,
               let uuid = UUID(uuidString: identifier),
               let found = store.entry(id: uuid) {
                spotlightEntry = found
            }
        }
        .sheet(item: $spotlightEntry) { found in
            NavigationStack {
                EntryDetailView(entry: found)
            }
            .environmentObject(store)
        }
        .onChange(of: store.entries.count) { _ in
            SpotlightIndexer.index(entries: store.entries)
        }
        .onAppear {
            SpotlightIndexer.index(entries: store.entries)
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

    // MARK: - Pill tab bar (4.5 redesign)

    private struct TabItem: Identifiable {
        let index: Int
        let title: String
        let icon: String
        var id: Int { index }
    }

    private static let tabItems: [TabItem] = [
        TabItem(index: 0, title: "الرئيسية", icon: "house.fill"),
        TabItem(index: 1, title: "بحث", icon: "magnifyingglass"),
        TabItem(index: 2, title: "الجدول", icon: "calendar"),
        TabItem(index: 3, title: "الأخبار", icon: "newspaper.fill"),
        TabItem(index: 4, title: "الملف الشخصي", icon: "person.crop.circle.fill")
    ]

    /// Floating pill tab bar from the approved mockup: rounded
    /// card items, the active one filled violet.
    private var pillTabBar: some View {
        HStack(spacing: 8) {
            ForEach(Self.tabItems) { item in
                let active = selectedTab == item.index
                Button {
                    tabSelection.wrappedValue = item.index
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.icon)
                            .font(.headline)
                        Text(item.title)
                            .font(.caption2.weight(active ? .bold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .foregroundColor(active ? .white : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        active
                            ? AnyShapeStyle(LinearGradient(
                                colors: [NexepTheme.violet, NexepTheme.deepViolet],
                                startPoint: .topLeading, endPoint: .bottomTrailing))
                            : AnyShapeStyle(Color.secondary.opacity(0.12)),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(.ultraThinMaterial)
    }
}
