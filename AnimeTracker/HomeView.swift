import SwiftUI

// MARK: - Shared poster (also used by ScheduleView)

/// Poster thumbnail for an entry; placeholder when there is no art.
struct AnimePosterView: View {
    let entry: AnimeEntry
    var width: CGFloat
    var height: CGFloat

    var body: some View {
        AsyncImage(url: entry.posterURL) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            case .failure:
                placeholder
            case .empty:
                ZStack {
                    placeholder
                    ProgressView()
                }
            @unknown default:
                placeholder
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var placeholder: some View {
        ZStack {
            Color.accentColor.opacity(0.18)
            Image(systemName: "photo")
                .foregroundColor(Color.accentColor)
        }
    }
}

// MARK: - Home

extension Notification.Name {
    /// Posted when the Home tab is tapped again, to open the
    /// «تخصيص الرئيسية» sheet.
    static let customizeHome = Notification.Name("customizeHome")
}

/// Tracker-first home (redesigned in 3.1, inspired by general
/// tracking apps without copying any): profile header with
/// avatar/username plus notification and settings icons (RTL:
/// profile at the leading/right edge), a stats strip, «بانتظار
/// تقييمك» quick rating, a weekly schedule of day cards with
/// posters, «للمشاهدة» large planned posters, then the existing
/// tracking sections — all hideable from Settings. Hidden
/// entries never appear here.
struct HomeView: View {
    @EnvironmentObject private var store: Store
    /// Switches to the Settings tab (owned by ContentView).
    var onOpenSettings: () -> Void = {}
    /// Switches to the Schedule tab (owned by ContentView).
    var onOpenSchedule: () -> Void = {}

    @State private var correctionEntry: AnimeEntry?
    @State private var showingCustomize = false
    @State private var showingUpcoming = false
    @State private var revealedShieldIds: Set<UUID> = []
    @StateObject private var discover = HomeDiscoverModel()
    @State private var selectedDiscoverItem: HomeALItem?
    @State private var nextEpisodeStills: [UUID: URL] = [:]

    // MARK: Derived data

    private var visibleById: [UUID: AnimeEntry] {
        Dictionary(store.visibleEntries.map { ($0.id, $0) },
                   uniquingKeysWith: { first, _ in first })
    }

    private struct RecentItem: Identifiable {
        let event: WatchEvent
        let entry: AnimeEntry
        var id: UUID { event.id }
    }

    /// Last 5 tracked episodes, historical imports excluded.
    private var recentItems: [RecentItem] {
        let visible = visibleById
        return store.watchEvents
            .filter { $0.isHistorical != true }
            .sorted { $0.date > $1.date }
            .compactMap { event in
                visible[event.entryId].map { RecentItem(event: event, entry: $0) }
            }
            .prefix(5)
            .map { $0 }
    }

    private struct UpcomingItem: Identifiable {
        let entry: AnimeEntry
        let episode: Int
        let airDate: Date
        var id: String { "\(entry.id.uuidString)-\(episode)" }
    }

    /// Nearest upcoming (or just-aired) episode per visible anime
    /// being watched/planned, soonest first.
    private var upcomingItems: [UpcomingItem] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        // Aired within the last two weeks still counts as «نزلت الآن»
        // if it has not been watched yet; older dates are stale info.
        let earliestRelevant = calendar.date(byAdding: .day, value: -14, to: today) ?? today

        var items: [UpcomingItem] = []
        for entry in store.visibleEntries
        where entry.status == .watching || entry.status == .plan {
            var candidates: [(episode: Int, airDate: Date)] =
                (entry.upcomingEpisodes ?? []).map { ($0.episode, $0.airDate) }
            if let number = entry.nextEpisodeNumber, let date = entry.nextEpisodeAirDate,
               !candidates.contains(where: { $0.episode == number }) {
                candidates.append((number, date))
            }
            let relevant = candidates
                .filter { $0.airDate >= earliestRelevant && !entry.watchedSet.contains($0.episode) }
                .sorted { $0.airDate < $1.airDate }
            // Prefer the first today/future episode; otherwise the
            // most recently aired unwatched one.
            let chosen = relevant.first(where: { $0.airDate >= today }) ?? relevant.last
            if let chosen {
                items.append(UpcomingItem(entry: entry, episode: chosen.episode, airDate: chosen.airDate))
            }
        }
        return items.sorted { $0.airDate < $1.airDate }
    }

    /// Completed works still waiting for a rating (3.1).
    private var awaitingRating: [AnimeEntry] {
        store.visibleEntries
            .filter { ($0.status == .completed || $0.isFinished) && $0.rating == 0 }
            .sorted { ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast) }
    }

    private var animeFilmCount: Int {
        store.visibleEntries.filter { $0.isMovie }.count
    }

    private var knownWatchMinutes: Int {
        let runtimeById = Dictionary(
            store.entries.map { ($0.id, $0.episodeRuntimeMinutes) },
            uniquingKeysWith: { first, _ in first })
        return store.watchEvents
            .filter { $0.isHistorical != true }
            .reduce(0) { total, event in
                let duration: Int
                if let known = event.durationMinutes {
                    duration = known
                } else if let runtime = runtimeById[event.entryId] ?? nil {
                    duration = runtime
                } else {
                    duration = 0
                }
                return total + duration
            }
    }

    /// Episodes airing today (notification badge).
    private var airingTodayCount: Int {
        upcomingItems.filter { Calendar.current.isDateInToday($0.airDate) }.count
    }

    private struct WeekDay: Identifiable {
        let day: Date
        let items: [UpcomingItem]
        var id: Date { day }
    }

    /// Today + 6 days, each with its upcoming episodes (3.1
    /// weekly schedule cards). Uses every dated upcoming episode,
    /// not just the nearest per entry.
    private var weekDays: [WeekDay] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var byDay: [Date: [UpcomingItem]] = [:]
        for entry in store.visibleEntries
        where entry.status == .watching || entry.status == .plan {
            var candidates: [(episode: Int, airDate: Date)] =
                (entry.upcomingEpisodes ?? []).map { ($0.episode, $0.airDate) }
            if let number = entry.nextEpisodeNumber, let date = entry.nextEpisodeAirDate,
               !candidates.contains(where: { $0.episode == number }) {
                candidates.append((number, date))
            }
            var seenEpisodes: Set<Int> = []
            for candidate in candidates
            where !entry.watchedSet.contains(candidate.episode)
                && seenEpisodes.insert(candidate.episode).inserted {
                let day = calendar.startOfDay(for: candidate.airDate)
                guard let offset = calendar.dateComponents([.day], from: today, to: day).day,
                      (0..<7).contains(offset) else { continue }
                byDay[day, default: []].append(
                    UpcomingItem(entry: entry, episode: candidate.episode, airDate: candidate.airDate))
            }
        }
        return (0..<7).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: today)
            else { return nil }
            let items = (byDay[day] ?? []).sorted { $0.airDate < $1.airDate }
            return WeekDay(day: day, items: items)
        }
    }

    /// «نسيت أنمي؟»: visible watching anime with no activity for
    /// `staleReminderDays` or more, stalest first.
    private var staleEntries: [AnimeEntry] {
        store.visibleEntries
            .filter { $0.isStale(afterDays: store.staleReminderDays) }
            .sorted {
                ($0.lastActivityDate ?? .distantPast) < ($1.lastActivityDate ?? .distantPast)
            }
    }

    // MARK: Nexep 2.7 home rows

    private var continueEntries: [AnimeEntry] {
        store.visibleEntries
            .filter { $0.status == .watching && $0.nextEpisodeToWatch != nil }
            .sorted { ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast) }
    }

    /// Current watch streak in days (Nexep 3.9), from real
    /// non-historical watch events; alive if watched yesterday.
    private var watchStreak: Int {
        let calendar = Calendar.current
        let days = Set(store.watchEvents
            .filter { $0.isHistorical != true }
            .map { calendar.startOfDay(for: $0.date) })
        var day = calendar.startOfDay(for: Date())
        if !days.contains(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day),
                  days.contains(yesterday) else { return 0 }
            day = yesterday
        }
        var streak = 0
        while days.contains(day) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return streak
    }

    private var favoriteEntries: [AnimeEntry] {
        store.visibleEntries
            .filter { $0.favorite }
            .sorted { ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast) }
    }

    private var completedRecently: [AnimeEntry] {
        store.visibleEntries
            .filter { $0.status == .completed || $0.isFinished }
            .sorted { ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast) }
    }

    private var plannedNotStarted: [AnimeEntry] {
        store.visibleEntries
            .filter { $0.status == .plan && $0.watchedEpisodes == 0 }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var trendingShows: [TMDBShow] {
        store.trendingAnime.filter { !store.contains(tmdbId: $0.id) }
    }


    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    profileHeader
                    if store.isHomeSectionVisible("stats"),
                       !store.visibleEntries.isEmpty {
                        statsStrip
                    }
                    if !store.stremioConnected, !store.visibleEntries.isEmpty {
                        connectStremioPrompt
                    }

                    if let recovery = store.dataRecoveryMessage {
                        Label(recovery, systemImage: "externaldrive.badge.checkmark")
                            .font(.footnote)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !store.progressConflicts.isEmpty {
                        conflictSection
                    }

                    if store.visibleEntries.isEmpty {
                        emptyState
                        if store.isHomeSectionVisible("trending"), !trendingShows.isEmpty {
                            trendingSection
                        }
                    } else {
                        // «أكمل المشاهدة» + «مقترح لك» + «رائج هالموسم». الملخص الشهري في الملف الشخصي.
                        if store.isHomeSectionVisible("continue"), !continueEntries.isEmpty {
                            continueSection
                        }
                        if watchStreak > 0 {
                            streakBanner
                        }
                        if store.isHomeSectionVisible("tonight") {
                            TonightPlanSection()
                        }
                        if store.isHomeSectionVisible("mood") {
                            MoodTonightSection()
                        }
                        weeklySection
                        if store.isHomeSectionVisible("recommendations"),
                           !store.recommendations.isEmpty || store.recommendationsLoading {
                            recommendationsSection
                        }
                        if store.isHomeSectionVisible("trending"), !trendingShows.isEmpty {
                            trendingSection
                        }
                    }

                    discoverSections
                }
                .padding()
            }
            .nexepBackground()
            .navigationTitle("الرئيسية")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showingCustomize) {
                NavigationStack {
                    customizeSheet
                        .environmentObject(store)
                }
                .presentationDetents([.medium, .large])
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingCustomize = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("تخصيص الرئيسية")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if store.stremioSyncing {
                        ProgressView()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .customizeHome)) { _ in
                showingCustomize = true
            }
            .sheet(isPresented: $showingUpcoming) {
                NavigationStack {
                    upcomingSheet
                        .environmentObject(store)
                }
            }
            .refreshable {
                await store.syncStremio()
                await discover.load(force: true)
            }
            .task {
                await store.loadRecommendations()
                await store.loadTrendingAnime()
                await discover.load()
                await loadNextEpisodeStills()
            }
            .sheet(item: $correctionEntry) { entry in
                NavigationStack {
                    MatchCorrectionView(entry: entry)
                }
            }
            .sheet(item: $selectedDiscoverItem) { item in
                NavigationStack {
                    HomeDiscoverPreviewView(item: item)
                        .environmentObject(store)
                }
            }
        }
    }

    // MARK: - Profile header (3.1)

    /// Header with the notification and settings icons only
    /// (the account card was removed; the profile has its own tab).
    private var profileHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("مرحبًا، \(store.profileDisplayName == "ضيف" ? "غزول" : store.profileDisplayName)")
                    .font(.title2.bold())
                Text("Nexep • تابع أنميك")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(NexepTheme.violet)
            }
            Spacer()

            Button {
                showingUpcoming = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "bell.fill")
                        .font(.headline)
                        .foregroundColor(Color.accentColor)
                        .frame(width: 44, height: 44)
                        .background(Color.accentColor.opacity(0.12), in: Circle())
                    if airingTodayCount > 0 {
                        Text("\(airingTodayCount)")
                            .font(.caption2.bold())
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.red, in: Capsule())
                            .offset(x: 4, y: -4)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("الحلقات القادمة والإشعارات")

            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.headline)
                    .foregroundColor(Color.accentColor)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("فتح الإعدادات")
        }
    }

    /// Upcoming episodes sheet behind the bell, with a route to
    /// notification settings.
    private var upcomingSheet: some View {
        List {
            Section {
                if upcomingItems.isEmpty {
                    Text("ما عندنا مواعيد حلقات قادمة للحين. حدّث المواعيد من تبويب «الجدول».")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(upcomingItems.prefix(20)) { item in
                        HStack(spacing: 12) {
                            AnimePosterView(entry: item.entry, width: 44, height: 64)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.entry.preferredTitle(language: store.titleLanguage))
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(2)
                                Text("الحلقة \(item.episode) • \(Self.dateFormatter.string(from: item.airDate))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Text(airBadgeText(for: item.airDate))
                                .font(.caption.bold())
                                .foregroundColor(Color.accentColor)
                        }
                    }
                }
            } header: {
                Text("الحلقات القادمة")
            }
            Section {
                Button {
                    showingUpcoming = false
                    onOpenSettings()
                } label: {
                    Label("إعدادات الإشعارات", systemImage: "bell.badge.fill")
                }
                Button {
                    showingUpcoming = false
                    onOpenSchedule()
                } label: {
                    Label("فتح الجدول الأسبوعي", systemImage: "calendar")
                }
            }
        }
        .navigationTitle("القادمة")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Stats strip (3.1)

    private var statsStrip: some View {
        HStack(spacing: 10) {
            statTile(value: "\(store.visibleEntries.count)", title: "أعمال",
                     icon: "play.rectangle.fill")
            statTile(value: "\(animeFilmCount)", title: "أفلام أنمي",
                     icon: "film.fill")
            statTile(value: MonthlySummaryData.formatMinutes(knownWatchMinutes),
                     title: "وقت مشاهدة", icon: "clock.fill")
        }
    }

    private func statTile(value: String, title: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: icon)
                .foregroundColor(Color.accentColor)
            Text(value)
                .font(.title3.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.16), Color.accentColor.opacity(0.05)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - «بانتظار تقييمك» (3.1)

    private var ratingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("بانتظار تقييمك", systemImage: "star.fill")
            ForEach(awaitingRating.prefix(3)) { entry in
                HStack(spacing: 14) {
                    NavigationLink {
                        EntryDetailView(entry: entry)
                    } label: {
                        AnimePosterView(entry: entry, width: 58, height: 84)
                    }
                    .buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(entry.preferredTitle(language: store.titleLanguage))
                            .font(.headline)
                            .lineLimit(2)
                        Text("أكملته ولسى ما قيّمته — كم يستاهل؟")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        HStack(spacing: 6) {
                            ForEach(1...5, id: \.self) { star in
                                Button {
                                    // 5 stars map onto the 0...10
                                    // rating scale (star × 2).
                                    store.setRating(entry, rating: Double(star * 2))
                                } label: {
                                    Image(systemName: "star")
                                        .font(.title3)
                                        .foregroundColor(.yellow)
                                        .frame(width: 36, height: 36)
                                        .background(Color.yellow.opacity(0.12), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("تقييم \(star * 2) من 10")
                            }
                        }
                    }
                    Spacer()
                }
                .padding(14)
                .background(Color.yellow.opacity(0.08))
                .cornerRadius(18)
            }
        }
    }

    // MARK: - Weekly schedule cards (3.1)

    private var weeklySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionHeader("جدول الأسبوع", systemImage: "calendar")
                Spacer()
                Button("الجدول كامل") { onOpenSchedule() }
                    .font(.footnote.bold())
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(weekDays) { weekDay in
                        weekDayCard(weekDay)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func weekDayCard(_ weekDay: WeekDay) -> some View {
        let isToday = Calendar.current.isDateInToday(weekDay.day)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(isToday ? "اليوم" : Self.weekdayFormatter.string(from: weekDay.day))
                    .font(.subheadline.bold())
                    .foregroundColor(isToday ? .white : .primary)
                Text(Self.dayNumberFormatter.string(from: weekDay.day))
                    .font(.caption.bold())
                    .foregroundColor(isToday ? .white.opacity(0.9) : .secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isToday ? Color.accentColor : Color.secondary.opacity(0.14),
                        in: Capsule())

            if weekDay.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "moon.zzz")
                        .foregroundColor(.secondary)
                    Text("ما فيه حلقات")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(width: 118, height: 150)
            } else {
                ForEach(weekDay.items.prefix(2)) { item in
                    NavigationLink {
                        EntryDetailView(entry: item.entry)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            AnimePosterView(entry: item.entry, width: 118, height: 150)
                            Text(item.entry.preferredTitle(language: store.titleLanguage))
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text("الحلقة \(item.episode)")
                                .font(.caption2.bold())
                                .foregroundColor(Color.accentColor)
                        }
                        .frame(width: 118, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
                if weekDay.items.count > 2 {
                    Text("+\(weekDay.items.count - 2) حلقات ثانية")
                        .font(.caption2.bold())
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(18)
    }

    // MARK: - «للمشاهدة» large planned posters (3.1)

    private var watchlistSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("للمشاهدة", systemImage: "bookmark.fill")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(plannedNotStarted.prefix(12)) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack(alignment: .topLeading) {
                                NavigationLink {
                                    EntryDetailView(entry: entry)
                                } label: {
                                    AnimePosterView(entry: entry, width: 168, height: 238)
                                }
                                .buttonStyle(.plain)
                                favoriteHeart(entry)
                                    .padding(8)
                            }
                            Text(entry.preferredTitle(language: store.titleLanguage))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(entry.isMovie
                                 ? "فيلم أنمي\(entry.episodeRuntimeMinutes.map { " • \($0) دقيقة" } ?? "")"
                                 : (entry.totalEpisodes > 0
                                    ? "\(entry.totalEpisodes) حلقة في مخططك"
                                    : "في مخططك"))
                                .font(.caption)
                                .foregroundColor(Color.accentColor)
                        }
                        .frame(width: 168, alignment: .leading)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - Stremio link prompt

    /// Sync is automatic; this only shows when Stremio is not linked.
    private var connectStremioPrompt: some View {
        Button {
            onOpenSettings()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "link")
                    .foregroundColor(Color.accentColor)
                Text("اربط Stremio عشان تنحسب مشاهداتك لحالها")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
                Spacer()
            }
            .padding(14)
            .background(Color.accentColor.opacity(0.10))
            .cornerRadius(16)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Customize home

    private struct SectionOption: Identifiable {
        let id: String
        let title: String
        let icon: String
    }

    private static let sectionOptions: [SectionOption] = [
        SectionOption(id: "stats", title: "الإحصائيات", icon: "chart.bar.fill"),
        SectionOption(id: "continue", title: "أكمل المشاهدة", icon: "play.circle.fill"),
        SectionOption(id: "tonight", title: "خطة الليلة", icon: "moon.stars.fill"),
        SectionOption(id: "mood", title: "مزاج الليلة", icon: "theatermasks.fill"),
        SectionOption(id: "recommendations", title: "مقترح لك", icon: "sparkles"),
        SectionOption(id: "trending", title: "رائج هالموسم", icon: "flame.fill"),
        SectionOption(id: "popular", title: "الأكثر شعبية", icon: "chart.line.uptrend.xyaxis"),
        SectionOption(id: "fresh", title: "جديد", icon: "wand.and.stars"),
        SectionOption(id: "top", title: "أفضل 10 على مدى التاريخ", icon: "trophy.fill")
    ]

    private var customizeSheet: some View {
        List {
            Section {
                ForEach(Self.sectionOptions) { option in
                    Toggle(isOn: Binding(
                        get: { store.isHomeSectionVisible(option.id) },
                        set: { store.setHomeSection(option.id, visible: $0) }
                    )) {
                        Label(option.title, systemImage: option.icon)
                    }
                }
            } header: {
                Text("اختر وش يظهر في الرئيسية")
            } footer: {
                Text("اختيارك ينحفظ تلقائيًا.")
            }
        }
        .navigationTitle("تخصيص الرئيسية")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("تم") { showingCustomize = false }
            }
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "play.tv.fill")
                .font(.system(size: 56))
                .foregroundColor(Color.accentColor)
            Text("اربط Stremio وابدأ المشاهدة وراح تظهر هنا")
                .font(.title3.bold())
                .multilineTextAlignment(.center)
            Text("أي حلقة تشاهدها بتنحسب هنا تلقائيًا، مع مواعيد الحلقات الجاية وتذكير إذا نسيت أنمي.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button {
                onOpenSettings()
            } label: {
                Label("الذهاب إلى الإعدادات", systemImage: "gearshape.fill")
                    .font(.headline)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .padding(.horizontal, 16)
    }

    // MARK: - Progress conflicts (Nexep 2.9)

    private var conflictSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("تعارض تقدم", systemImage: "exclamationmark.triangle.fill")
            ForEach(store.progressConflicts) { conflict in
                VStack(alignment: .leading, spacing: 10) {
                    Text("«\(conflict.title)»: تقدم \(conflict.service) (\(conflict.remoteProgress) حلقة) أعلى من المحلي (\(conflict.localProgress)).")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("اعتماد الأعلى يعلّم الحلقات حتى الرقم الأعلى، بدون إعادة أي حلقة أزلتها يدويًا وبدون تغيير حالتك اليدوية.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    HStack(spacing: 10) {
                        Button {
                            store.adoptRemoteProgress(conflict)
                        } label: {
                            Label("اعتماد الأعلى (\(conflict.remoteProgress))", systemImage: "checkmark.circle.fill")
                                .font(.footnote.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.accentColor)
                                .foregroundColor(.white)
                                .cornerRadius(10)
                        }
                        .buttonStyle(.plain)
                        Button {
                            store.keepLocalProgress(conflict)
                        } label: {
                            Label("إبقاء المحلي (\(conflict.localProgress))", systemImage: "hand.raised.fill")
                                .font(.footnote.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.secondary.opacity(0.18))
                                .foregroundColor(.primary)
                                .cornerRadius(10)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
                .background(Color.orange.opacity(0.12))
                .cornerRadius(16)
            }
        }
    }

    // MARK: - Recently tracked

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("تم تتبعها مؤخرًا", systemImage: "checkmark.circle.fill")

            if recentItems.isEmpty {
                Text("لسى ما تتبعنا أي حلقة. شاهد حلقة في Stremio وبتلقاها هنا.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(recentItems) { item in
                    HStack(spacing: 12) {
                        NavigationLink {
                            EntryDetailView(entry: item.entry)
                        } label: {
                            HStack(spacing: 12) {
                                AnimePosterView(entry: item.entry, width: 44, height: 64)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.entry.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Text("الحلقة \(item.event.episode) • \(Self.relativeFormatter.localizedString(for: item.event.date, relativeTo: Date()))")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            // Fresh copy so correction works on
                            // current data, not the row snapshot.
                            correctionEntry = store.entry(id: item.entry.id) ?? item.entry
                        } label: {
                            Text("غلط؟")
                                .font(.footnote.bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Color.orange.opacity(0.18))
                                .foregroundColor(.orange)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("تصحيح مطابقة \(item.entry.title)")

                        VStack(spacing: 6) {
                            Button {
                                store.undoTrackedEpisode(
                                    entryId: item.entry.id,
                                    episode: item.event.episode)
                            } label: {
                                Image(systemName: "arrow.uturn.backward.circle.fill")
                                    .font(.title3)
                                    .foregroundColor(.orange)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("إلغاء تعليم الحلقة \(item.event.episode)")
                            Button {
                                if let fresh = store.entry(id: item.entry.id),
                                   let next = fresh.nextEpisodeToWatch {
                                    store.toggleEpisode(fresh, episode: next)
                                }
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .font(.title3)
                                    .foregroundColor(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("تعليم الحلقة التالية مشاهدة")
                        }
                    }
                    .padding(12)
                    .background(Color.secondary.opacity(0.10))
                    .cornerRadius(16)
                }
            }
        }
    }

    // MARK: - Next episodes

    private var upcomingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("الحلقة القادمة", systemImage: "calendar.badge.clock")

            if upcomingItems.isEmpty {
                Text("ما عندنا مواعيد حلقات جاية للحين. حدّث المواعيد من تبويب «الجدول».")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(upcomingItems.prefix(10)) { item in
                    VStack(alignment: .leading, spacing: 8) {
                    NavigationLink {
                        EntryDetailView(entry: item.entry)
                    } label: {
                        HStack(spacing: 12) {
                            AnimePosterView(entry: item.entry, width: 54, height: 78)
                                .blur(radius: isShielded(item.entry) ? 10 : 0)
                                .overlay {
                                    if isShielded(item.entry) {
                                        Image(systemName: "eye.slash.fill")
                                            .foregroundColor(.white)
                                            .padding(6)
                                            .background(Color.black.opacity(0.45), in: Circle())
                                    }
                                }
                                .onTapGesture {
                                    revealedShieldIds.insert(item.entry.id)
                                }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.entry.title)
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text("الحلقة \(item.episode)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(Color.accentColor)
                                Text(Self.dateFormatter.string(from: item.airDate))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Text(airBadgeText(for: item.airDate))
                                .font(.caption.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(isAired(item.airDate) ? Color.green.opacity(0.18) : Color.accentColor.opacity(0.14))
                                .foregroundColor(isAired(item.airDate) ? .green : Color.accentColor)
                                .clipShape(Capsule())
                        }
                        .padding(12)
                        .background(Color.secondary.opacity(0.10))
                        .cornerRadius(16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    StremioPlayButton(entry: item.entry, compact: true)
                    }
                }
            }
        }
    }

    /// Spoiler shield on home cards (Nexep 2.9): poster blurred
    /// until tapped when the shield is on.
    private func isShielded(_ entry: AnimeEntry) -> Bool {
        store.spoilerShieldEnabled && !revealedShieldIds.contains(entry.id)
    }

    private func isAired(_ date: Date) -> Bool {
        let calendar = Calendar.current
        return calendar.startOfDay(for: date) <= calendar.startOfDay(for: Date())
    }

    private func airBadgeText(for date: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: Date()),
            to: calendar.startOfDay(for: date)
        ).day ?? 0
        switch days {
        case ...0:
            return "نزلت الآن"
        case 1:
            return "بكرة"
        case 2:
            return "بعد يومين"
        default:
            return "بعد \(days) أيام"
        }
    }


    // MARK: - Smart recommendations («مقترح لك»)

    private var recommendationsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionHeader("مقترح لك", systemImage: "sparkles")
                Spacer()
                Button {
                    Task { await store.loadRecommendations(force: true) }
                } label: {
                    if store.recommendationsLoading {
                        ProgressView()
                    } else {
                        Label("حدّث", systemImage: "arrow.clockwise")
                            .font(.footnote.bold())
                    }
                }
                .disabled(store.recommendationsLoading)
            }

            if store.recommendations.isEmpty {
                if store.recommendationsLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("ندور لك اقتراحات على ذوقك…")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                } else {
                    Text(store.recommendationsMessage
                        ?? "قيّم أنميات عجبتك وبنقترح لك أعمال تشبه ذوقك.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !store.hasTMDBKey && !store.anilistConnected {
                        Button {
                            onOpenSettings()
                        } label: {
                            Label("الذهاب إلى الإعدادات", systemImage: "gearshape.fill")
                                .font(.footnote.bold())
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.accentColor)
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(store.recommendations) { recommendation in
                            recommendationCard(recommendation)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func recommendationCard(_ recommendation: Recommendation) -> some View {
        NavigationLink {
            EntryDetailView(entry: AnimeEntry(
                tmdbId: recommendation.tmdbId,
                title: recommendation.title,
                originalTitle: recommendation.originalTitle,
                posterPath: recommendation.posterPath,
                overview: recommendation.overview,
                totalEpisodes: recommendation.totalEpisodes,
                status: .plan,
                genres: recommendation.genres,
                anilistId: recommendation.anilistId,
                malId: recommendation.malId,
                mediaKind: MediaKind.anime.rawValue,
                isFilmFormat: recommendation.isFilmFormat ?? false,
                firstAirYear: recommendation.year,
                englishTitle: recommendation.englishTitle
            ), isPreview: true, onAddPreview: { store.addRecommendationToPlan(recommendation) })
        } label: {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: recommendation.posterURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                case .failure:
                    recommendationPlaceholder
                case .empty:
                    ZStack {
                        recommendationPlaceholder
                        ProgressView()
                    }
                @unknown default:
                    recommendationPlaceholder
                }
            }
            .frame(width: 150, height: 210)
            .clipShape(RoundedRectangle(cornerRadius: 14))

            Text(recommendation.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(recommendation.reason)
                .font(.caption)
                .foregroundColor(Color.accentColor)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if !recommendation.genres.isEmpty {
                Text(recommendation.genres.prefix(3).joined(separator: " • "))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 150, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    private var recommendationPlaceholder: some View {
        ZStack {
            Color.accentColor.opacity(0.18)
            Image(systemName: "sparkles")
                .foregroundColor(Color.accentColor)
        }
    }

    // MARK: - Stale («نسيت أنمي؟»)

    private var staleSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("نسيت أنمي؟", systemImage: "moon.zzz.fill")

            ForEach(staleEntries) { entry in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        AnimePosterView(entry: entry, width: 44, height: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title)
                                .font(.headline)
                                .lineLimit(2)
                            Text(staleText(for: entry))
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                        Spacer()
                    }
                    HStack(spacing: 10) {
                        Button {
                            store.moveToPaused(entry)
                        } label: {
                            Label("انقلها لمتوقف", systemImage: "pause.circle.fill")
                                .font(.footnote.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.orange.opacity(0.85))
                                .foregroundColor(.white)
                                .cornerRadius(10)
                        }
                        .buttonStyle(.plain)

                        Button {
                            store.snoozeStaleReminder(entry)
                        } label: {
                            Label("لسى أتابعها", systemImage: "play.circle.fill")
                                .font(.footnote.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.accentColor)
                                .foregroundColor(.white)
                                .cornerRadius(10)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
                .background(Color.orange.opacity(0.10))
                .cornerRadius(18)
            }
        }
    }

    private func staleText(for entry: AnimeEntry) -> String {
        if let days = entry.daysSinceLastWatched {
            return "ما شاهدته من \(days) يوم، والحلقة الجاية \(entry.nextEpisodeToWatch ?? 0)."
        }
        return "توقفت عن متابعته من فترة."
    }

    // MARK: - Nexep 2.7 rows (continue / favorites / monthly /
    // trending / completed / planned)

    /// Streak banner (Nexep 3.9): flame + days, gradient card.
    private var streakBanner: some View {
        HStack(spacing: 14) {
            Image(systemName: "flame.fill")
                .font(.title)
                .foregroundColor(.orange)
                .frame(width: 52, height: 52)
                .background(Color.orange.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text("سلسلة مشاهدتك: \(watchStreak) \(watchStreak == 1 ? "يوم" : "أيام")")
                    .font(.headline)
                Text("شاهد حلقة اليوم عشان ما تنقطع السلسلة.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(
            LinearGradient(
                colors: [Color.orange.opacity(0.18), Color.accentColor.opacity(0.08)],
                startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18))
    }

    /// Large continue-watching cards (Nexep 3.9): wide poster,
    /// next episode, progress and remaining count at a glance.
    private var continueSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("أكمل المشاهدة", systemImage: "play.circle.fill")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(continueEntries.prefix(10))) { entry in
                        continueCard(entry)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    /// Full-bleed continue card (4.6): wide episode still that
    /// melts into the background with a gradient, title and
    /// teal progress overlaid, coral next-episode capsule.
    private func continueCard(_ entry: AnimeEntry) -> some View {
        let next = entry.nextEpisodeToWatch ?? 0
        let remaining = entry.totalEpisodes > 0
            ? max(0, entry.totalEpisodes - entry.watchedEpisodes) : nil
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                NavigationLink {
                    EntryDetailView(entry: entry)
                } label: {
                    AsyncImage(url: nextEpisodeStills[entry.id] ?? entry.posterURL) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            AnimePosterView(entry: entry, width: 330, height: 210)
                        }
                    }
                    .frame(width: 330, height: 210)
                    .clipped()
                }
                .buttonStyle(.plain)
                LinearGradient(
                    colors: [.clear, NexepTheme.background.opacity(0.55),
                             NexepTheme.background],
                    startPoint: .center, endPoint: .bottom)
                    .frame(width: 330, height: 210)
                    .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 6) {
                    Text("الحلقة الجاية \(next)")
                        .font(.caption.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(NexepTheme.coral, in: Capsule())
                    Text(entry.preferredTitle(language: store.titleLanguage))
                        .font(.title3.weight(.heavy))
                        .foregroundColor(NexepTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    HStack(spacing: 8) {
                        Text(entry.totalEpisodes > 0
                             ? "\(entry.watchedEpisodes) / \(entry.totalEpisodes) حلقة"
                             : "\(entry.watchedEpisodes) حلقة")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(NexepTheme.teal)
                        if let remaining, remaining > 0 {
                            Text("باقي \(remaining)")
                                .font(.caption)
                                .foregroundColor(NexepTheme.textSecondary)
                        }
                        Spacer()
                        if entry.totalEpisodes > 0 {
                            Text("\(Int((entry.progressFraction * 100).rounded()))%")
                                .font(.caption.bold())
                                .foregroundColor(NexepTheme.textSecondary)
                        }
                    }
                    if entry.totalEpisodes > 0 {
                        ProgressView(value: entry.progressFraction)
                            .tint(NexepTheme.teal)
                    }
                }
                .padding(16)
                .frame(width: 330, alignment: .leading)
                VStack {
                    HStack {
                        favoriteHeart(entry)
                        Spacer()
                    }
                    Spacer()
                }
                .padding(10)
                .frame(width: 330, height: 210)
            }
            .frame(width: 330, height: 210)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            StremioPlayButton(entry: entry, compact: false)
                .frame(width: 330)
        }
        .frame(width: 330, alignment: .leading)
    }

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("مفضلاتي", systemImage: "heart.fill")
            entryRow(entries: Array(favoriteEntries.prefix(12))) { entry in
                entry.totalEpisodes > 0
                    ? "\(entry.watchedEpisodes) / \(entry.totalEpisodes) حلقة"
                    : entry.status.label
            }
        }
    }

    private var monthlySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("ملخص الشهر", systemImage: "calendar.badge.checkmark")
            MonthlySummaryHomeCard()
        }
    }

    private var completedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("أكملتها مؤخرًا", systemImage: "checkmark.seal.fill")
            entryRow(entries: Array(completedRecently.prefix(10))) { entry in
                entry.rating > 0
                    ? "تقييمك \(String(format: "%.1f", entry.rating))"
                    : "مكتمل"
            }
        }
    }

    private var plannedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("لسى ما بديتها", systemImage: "bookmark.fill")
            entryRow(entries: Array(plannedNotStarted.prefix(10))) { entry in
                entry.totalEpisodes > 0 ? "\(entry.totalEpisodes) حلقة" : "في مخططك"
            }
        }
    }

    /// Horizontal poster row shared by the 2.7 home sections,
    /// with a clear favourite heart on every card.
    private func entryRow(
        entries: [AnimeEntry],
        subtitle: @escaping (AnimeEntry) -> String
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 8) {
                        ZStack(alignment: .topLeading) {
                            NavigationLink {
                                EntryDetailView(entry: entry)
                            } label: {
                                AnimePosterView(entry: entry, width: 128, height: 182)
                            }
                            .buttonStyle(.plain)
                            favoriteHeart(entry)
                                .padding(6)
                        }
                        Text(entry.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(subtitle(entry))
                            .font(.caption)
                            .foregroundColor(Color.accentColor)
                        if entry.totalEpisodes > 0 {
                            ProgressView(value: entry.progressFraction)
                                .tint(NexepTheme.teal)
                        }
                    }
                    .frame(width: 128, alignment: .leading)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func favoriteHeart(_ entry: AnimeEntry) -> some View {
        Button {
            store.toggleFavorite(entry)
        } label: {
            Image(systemName: entry.favorite ? "heart.fill" : "heart")
                .font(.headline)
                .foregroundColor(entry.favorite ? .pink : .white)
                .padding(7)
                .background(Color.black.opacity(0.45))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.favorite ? "إزالة من المفضلة" : "إضافة إلى المفضلة")
    }

    private var trendingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("رائج هالموسم", systemImage: "flame.fill")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(trendingShows.prefix(12)) { show in
                        trendingCard(show)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func trendingCard(_ show: TMDBShow) -> some View {
        NavigationLink {
            EntryDetailView(entry: AnimeEntry(
                tmdbId: show.id,
                title: show.displayTitle,
                originalTitle: show.originalName ?? "",
                posterPath: show.posterPath,
                overview: show.overview ?? "",
                totalEpisodes: 0,
                status: .plan,
                genres: TMDBService.genreNames(for: show.genreIds),
                mediaKind: MediaKind.anime.rawValue,
                isFilmFormat: false,
                firstAirYear: show.year.flatMap { Int($0) }
            ), isPreview: true, onAddPreview: { Task { await store.addTrendingToPlan(show) } })
        } label: {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: show.posterURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                case .failure:
                    recommendationPlaceholder
                case .empty:
                    ZStack {
                        recommendationPlaceholder
                        ProgressView()
                    }
                @unknown default:
                    recommendationPlaceholder
                }
            }
            .frame(width: 128, height: 182)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            Text(show.displayTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let vote = show.voteAverage, vote > 0 {
                Label(String(format: "%.1f", vote), systemImage: "star.fill")
                    .font(.caption)
                    .foregroundColor(.yellow)
            }
        }
        .frame(width: 128, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    /// Next-episode stills for «أكمل المشاهدة» (4.2): TMDB/Cinemeta
    /// episode still, poster fallback in the card when missing.
    private func loadNextEpisodeStills() async {
        for entry in continueEntries.prefix(10) {
            guard let next = entry.nextEpisodeToWatch,
                  nextEpisodeStills[entry.id] == nil else { continue }
            let catalog = await EpisodeCatalogService().load(for: entry, tmdbApiKey: store.tmdbApiKey)
            if let still = catalog.episodes.first(where: { $0.absolute == next })?.stillURL {
                nextEpisodeStills[entry.id] = still
            }
        }
    }

    // MARK: - Discover rows (AniList, no key needed)

    @ViewBuilder
    private var discoverSections: some View {
        if store.isHomeSectionVisible("popular"), !discover.popular.isEmpty {
            discoverRow("الأكثر شعبية", systemImage: "chart.line.uptrend.xyaxis", items: discover.popular)
        }
        if store.isHomeSectionVisible("fresh"), !discover.fresh.isEmpty {
            discoverRow("جديد", systemImage: "sparkles", items: discover.fresh)
        }
        if store.isHomeSectionVisible("top"), !discover.top.isEmpty {
            topRankedList
        }
        if !anyDiscoverVisible {
            EmptyView()
        } else if discover.loading && discover.popular.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                Text("نجيب لك الأقسام…")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        } else if discover.failed && discover.popular.isEmpty {
            Button {
                Task { await discover.load(force: true) }
            } label: {
                Label("تعذّر تحميل الأقسام، اضغط للمحاولة", systemImage: "arrow.clockwise")
                    .font(.footnote.bold())
            }
        }
    }

    private var anyDiscoverVisible: Bool {
        ["popular", "fresh", "top"].contains { store.isHomeSectionVisible($0) }
    }

    /// Numbered top-10 list (4.6 size variety): big rank
    /// numerals, small posters, no boxes.
    private var topRankedList: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("أفضل 10 على مدى التاريخ", systemImage: "trophy.fill")
            ForEach(Array(discover.top.prefix(10).enumerated()),
                    id: \.element.id) { index, item in
                Button { selectedDiscoverItem = item } label: {
                    HStack(spacing: 12) {
                        Text("\(index + 1)")
                            .font(.system(size: 34, weight: .heavy, design: .rounded))
                            .foregroundColor(index < 3
                                ? NexepTheme.coral : NexepTheme.textSecondary)
                            .frame(width: 44)
                        AsyncImage(url: item.coverURL) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            default:
                                recommendationPlaceholder
                            }
                        }
                        .frame(width: 46, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.displayTitle)
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            if let score = item.averageScore, score > 0 {
                                Label(String(format: "%.1f", Double(score) / 10.0),
                                      systemImage: "star.fill")
                                    .font(.caption)
                                    .foregroundColor(.yellow)
                            }
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if index < 9 { Divider().opacity(0.4) }
            }
        }
    }

    private func discoverRow(
        _ title: String,
        systemImage: String,
        items: [HomeALItem],
        ranked: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(title, systemImage: systemImage)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        discoverCard(item, rank: ranked ? index + 1 : nil)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private func discoverCard(_ item: HomeALItem, rank: Int?) -> some View {
        let card = VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                AsyncImage(url: item.coverURL) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    case .failure:
                        recommendationPlaceholder
                    case .empty:
                        ZStack {
                            recommendationPlaceholder
                            ProgressView()
                        }
                    @unknown default:
                        recommendationPlaceholder
                    }
                }
                .frame(width: 128, height: 182)
                .clipShape(RoundedRectangle(cornerRadius: 12))

                if let rank {
                    Text("\(rank)")
                        .font(.subheadline.weight(.heavy))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .padding(6)
                }
            }

            Text(item.displayTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let score = item.averageScore, score > 0 {
                Label(String(format: "%.1f", Double(score) / 10.0), systemImage: "star.fill")
                    .font(.caption)
                    .foregroundColor(.yellow)
            }
        }
        .frame(width: 128, alignment: .leading)

        Button {
            selectedDiscoverItem = item
        } label: {
            card
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String, systemImage: String) -> some View {
        NexepSectionHeader(title: title, systemImage: systemImage)
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.unitsStyle = .full
        return formatter
    }()

    private static let weekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateFormat = "EEEE"
        return formatter
    }()

    private static let dayNumberFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateFormat = "d MMM"
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}


// MARK: - AniList discover rows (Nexep home)

struct HomeALItem: Identifiable, Decodable {
    struct Title: Decodable {
        let romaji: String?
        let english: String?
    }
    struct Cover: Decodable {
        let large: String?
    }

    let id: Int
    let title: Title
    let coverImage: Cover?
    let averageScore: Int?
    let description: String?
    let episodes: Int?
    let genres: [String]?
    let seasonYear: Int?
    let format: String?
    let bannerImage: String?
    let duration: Int?
    let status: String?

    var displayTitle: String { title.english ?? title.romaji ?? "—" }
    var coverURL: URL? { coverImage?.large.flatMap { URL(string: $0) } }
    var bannerURL: URL? { bannerImage.flatMap { URL(string: $0) } }
    var cleanDescription: String {
        (description ?? "")
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
final class HomeDiscoverModel: ObservableObject {
    @Published var popular: [HomeALItem] = []
    @Published var fresh: [HomeALItem] = []
    @Published var top: [HomeALItem] = []
    @Published var loading = false
    @Published var failed = false

    private var loadedAt: Date?

    private struct Page: Decodable { let media: [HomeALItem] }
    private struct DataBox: Decodable {
        let popular: Page
        let fresh: Page
        let top: Page
    }
    private struct Response: Decodable { let data: DataBox? }

    private static let query = """
    query {
      popular: Page(perPage: 12) {
        media(type: ANIME, sort: POPULARITY_DESC, isAdult: false) { ...F }
      }
      fresh: Page(perPage: 12) {
        media(type: ANIME, status: RELEASING, sort: START_DATE_DESC, isAdult: false) { ...F }
      }
      top: Page(perPage: 10) {
        media(type: ANIME, sort: SCORE_DESC, isAdult: false) { ...F }
      }
    }
    fragment F on Media {
      id
      title { romaji english }
      coverImage { large }
      averageScore
      description(asHtml: false)
      episodes
      genres
      seasonYear
      format
      bannerImage
      duration
      status
    }
    """

    func load(force: Bool = false) async {
        if !force, let loadedAt, !popular.isEmpty,
           Date().timeIntervalSince(loadedAt) < 60 * 60 {
            return
        }
        guard !loading else { return }
        loading = true
        failed = false
        defer { loading = false }

        guard let url = URL(string: "https://graphql.anilist.co") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["query": Self.query])

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            guard let box = decoded.data else {
                failed = true
                return
            }
            popular = box.popular.media
            fresh = box.fresh.media
            top = box.top.media
            loadedAt = Date()
        } catch {
            failed = true
        }
    }
}


/// In-app full work page for AniList discover rows (4.2).
private struct HomeDiscoverPreviewView: View {
    @EnvironmentObject private var store: Store
    let item: HomeALItem
    var body: some View {
        if let existing = store.entries.first(where: { $0.anilistId == item.id }) {
            EntryDetailView(entry: existing).environmentObject(store)
        } else {
            EntryDetailView(entry: AnimeEntry(
                title: item.displayTitle,
                originalTitle: item.title.romaji ?? "",
                posterPath: item.coverImage?.large,
                overview: item.cleanDescription,
                totalEpisodes: item.episodes ?? 0,
                status: .plan,
                genres: item.genres ?? [],
                anilistId: item.id,
                episodeRuntimeMinutes: item.duration,
                mediaKind: MediaKind.anime.rawValue,
                isFilmFormat: item.format == "MOVIE",
                firstAirYear: item.seasonYear,
                englishTitle: item.title.english
            ), isPreview: true)
            .environmentObject(store)
        }
    }
}

// MARK: - «مزاج الليلة» mood picks (Nexep 5.1)
//
// «خطة الليلة» answers "I have N minutes"; this answers
// "what fits my mood right now?". It only picks from the
// user's own list (watching / planned / paused, never
// finished or dropped), matching the stored genres — Arabic
// TMDB names and English AniList names alike — so it never
// recommends something he does not already have, and never
// claims an episode has aired. The chosen mood is saved.

private struct MoodPick: Identifiable {
    let entry: AnimeEntry
    let matchedGenres: [String]
    let score: Double
    var id: UUID { entry.id }
}

private struct MoodOption: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    let keywords: [String]
}

struct MoodTonightSection: View {
    @EnvironmentObject private var store: Store
    @AppStorage("nexep.moodTonight") private var moodId = "hype"
    @State private var rotation = 0

    private static let moods: [MoodOption] = [
        MoodOption(id: "hype", title: "حماس", systemImage: "flame.fill",
                   keywords: ["أكشن", "مغامرة", "حرب", "رياض",
                              "action", "adventure", "war", "sports"]),
        MoodOption(id: "laugh", title: "ضحك", systemImage: "face.smiling.fill",
                   keywords: ["كوميد", "comedy"]),
        MoodOption(id: "calm", title: "هدوء", systemImage: "leaf.fill",
                   keywords: ["شريحة", "يومي", "slice of life", "iyashikei"]),
        MoodOption(id: "mystery", title: "غموض وتوتر", systemImage: "eye.fill",
                   keywords: ["غموض", "إثارة", "جريمة", "نفسي", "رعب",
                              "mystery", "thriller", "crime",
                              "psychological", "horror"]),
        MoodOption(id: "feels", title: "مشاعر", systemImage: "heart.fill",
                   keywords: ["دراما", "رومانس", "drama", "romance"]),
        MoodOption(id: "worlds", title: "عوالم ثانية", systemImage: "sparkles",
                   keywords: ["خيال", "فانتازيا", "fantasy", "sci-fi",
                              "science fiction", "supernatural"])
    ]

    private var mood: MoodOption {
        Self.moods.first { $0.id == moodId } ?? Self.moods[0]
    }

    private var picks: [MoodPick] {
        let keywords = mood.keywords
        var result: [MoodPick] = []
        for entry in store.visibleEntries
        where entry.status == .watching || entry.status == .plan
            || entry.status == .paused {
            guard !entry.isFinished else { continue }
            let matched = entry.genres.filter { genre in
                let key = genre.lowercased()
                return keywords.contains { key.contains($0) }
            }
            guard !matched.isEmpty else { continue }
            var score = Double(matched.count) * 10
            if entry.favorite { score += 3 }
            if entry.rating > 0 { score += entry.rating / 2 }
            switch entry.status {
            case .watching: score += 2
            case .plan: score += 1
            default: break
            }
            result.append(MoodPick(entry: entry, matchedGenres: matched,
                                   score: score))
        }
        return result.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.entry.title.localizedCaseInsensitiveCompare($1.entry.title)
                == .orderedAscending
        }
    }

    private var shownPicks: [MoodPick] {
        let all = picks
        guard all.count > 3 else { return all }
        let shift = rotation % all.count
        let rotated = shift == 0 ? all
            : Array(all[shift...]) + Array(all[..<shift])
        return Array(rotated.prefix(3))
    }

    var body: some View {
        let all = picks
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("مزاج الليلة", systemImage: "theatermasks.fill")
                    .font(.title3.bold())
                Spacer()
                if all.count > 3 {
                    Button {
                        rotation += 1
                    } label: {
                        Label("بدّل", systemImage: "shuffle")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("تبديل اقتراحات المزاج")
                }
            }

            Text("وش مزاجك الحين؟ نرشّح لك من قائمتك أنت، مو من برا.")
                .font(.subheadline)
                .foregroundColor(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.moods) { option in
                        Button {
                            moodId = option.id
                            rotation = 0
                        } label: {
                            Label(option.title, systemImage: option.systemImage)
                                .font(.caption.bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    moodId == option.id
                                        ? Color.accentColor
                                        : Color.secondary.opacity(0.14),
                                    in: Capsule())
                                .foregroundColor(moodId == option.id ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("مزاج \(option.title)")
                        .accessibilityAddTraits(moodId == option.id ? .isSelected : [])
                    }
                }
                .padding(.vertical, 2)
            }

            if all.isEmpty {
                Text("ما عندك في قائمتك (أشاهده/مخطط/متوقف) عمل يناسب مزاج «\(mood.title)» بأنواعه المسجلة — جرّب مزاجًا ثانيًا.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(all.count) عمل من قائمتك يناسب «\(mood.title)»")
                    .font(.caption.bold())
                    .foregroundColor(Color.accentColor)
                ForEach(shownPicks) { pick in
                    pickRow(pick)
                }
            }
        }
        .padding(16)
        .nexepCard()
    }

    private func statusText(for entry: AnimeEntry) -> String {
        switch entry.status {
        case .watching:
            if let next = entry.nextEpisodeToWatch {
                return "تكمل من الحلقة \(next)"
            }
            return "تشاهده الآن"
        case .paused:
            if let next = entry.nextEpisodeToWatch, entry.watchedEpisodes > 0 {
                return "متوقف — ترجع للحلقة \(next)"
            }
            return "متوقف مؤقتًا"
        case .plan:
            return entry.isMovie ? "فيلم في مخططك" : "في مخططك، لسى ما بدأته"
        default:
            return entry.status.label
        }
    }

    private func pickRow(_ pick: MoodPick) -> some View {
        NavigationLink {
            EntryDetailView(entry: pick.entry)
        } label: {
            HStack(spacing: 12) {
                AnimePosterView(entry: pick.entry, width: 48, height: 68)
                VStack(alignment: .leading, spacing: 3) {
                    Text(pick.entry.preferredTitle(language: store.titleLanguage))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(statusText(for: pick.entry))
                        .font(.caption.weight(.semibold))
                        .foregroundColor(Color.accentColor)
                    Text("يناسب مزاجك عشان: \(pick.matchedGenres.joined(separator: "، "))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                if pick.entry.favorite {
                    Image(systemName: "heart.fill")
                        .foregroundColor(.pink)
                        .accessibilityLabel("من مفضلتك")
                }
                Image(systemName: "chevron.left")
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(10)
        .background(Color.accentColor.opacity(0.07))
        .cornerRadius(16)
    }
}
