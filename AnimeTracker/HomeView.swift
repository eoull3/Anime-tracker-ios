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

/// Tracker-first home: Stremio sync status, the latest tracked
/// episodes (with a «غلط؟» fix), the next episodes to air and the
/// «نسيت أنمي؟» stale reminders. Hidden entries never appear here.
struct HomeView: View {
    @EnvironmentObject private var store: Store
    /// Switches to the Settings tab (owned by ContentView).
    var onOpenSettings: () -> Void = {}

    @State private var correctionEntry: AnimeEntry?
    @State private var revealedShieldIds: Set<UUID> = []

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

    /// «نسيت أنمي؟»: visible watching anime with no activity for
    /// `staleReminderDays` or more, stalest first.
    private var staleEntries: [AnimeEntry] {
        store.visibleEntries
            .filter { $0.isStale(afterDays: store.staleReminderDays) }
            .sorted {
                ($0.lastActivityDate ?? .distantPast) < ($1.lastActivityDate ?? .distantPast)
            }
    }

    // MARK: Anitr 2.7 home rows

    private var continueEntries: [AnimeEntry] {
        store.visibleEntries
            .filter { $0.status == .watching && $0.nextEpisodeToWatch != nil }
            .sorted { ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast) }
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
                    syncStatusBar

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
                        if store.isHomeSectionVisible("tonight") {
                            SmartQueueSection()
                        }
                        if store.isHomeSectionVisible("continue"), !continueEntries.isEmpty {
                            continueSection
                        }
                        if store.isHomeSectionVisible("recent"), !recentItems.isEmpty {
                            recentSection
                        }
                        if store.isHomeSectionVisible("upcoming"), !upcomingItems.isEmpty {
                            upcomingSection
                        }
                        if store.isHomeSectionVisible("favorites"), !favoriteEntries.isEmpty {
                            favoritesSection
                        }
                        if store.isHomeSectionVisible("monthly") {
                            monthlySection
                        }
                        if store.isHomeSectionVisible("recommendations"),
                           !store.recommendations.isEmpty || store.recommendationsLoading {
                            recommendationsSection
                        }
                        if store.isHomeSectionVisible("trending"), !trendingShows.isEmpty {
                            trendingSection
                        }
                        if store.isHomeSectionVisible("completed"), !completedRecently.isEmpty {
                            completedSection
                        }
                        if store.isHomeSectionVisible("planned"), !plannedNotStarted.isEmpty {
                            plannedSection
                        }
                        if store.isHomeSectionVisible("stale"), !staleEntries.isEmpty {
                            staleSection
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("الرئيسية")
            .refreshable {
                await store.syncStremio()
            }
            .task {
                await store.loadRecommendations()
                await store.loadTrendingAnime()
            }
            .sheet(item: $correctionEntry) { entry in
                NavigationStack {
                    MatchCorrectionView(entry: entry)
                }
            }
        }
    }

    // MARK: - Stremio status bar

    private var syncStatusBar: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(store.stremioConnected ? Color.green : Color.gray)
                .frame(width: 12, height: 12)

            VStack(alignment: .leading, spacing: 2) {
                if store.stremioSyncing {
                    Text("جارٍ المزامنة مع Stremio…")
                        .font(.subheadline.weight(.semibold))
                } else if store.stremioConnected {
                    Text("Stremio متصل، التتبع التلقائي مفعّل")
                        .font(.subheadline.weight(.semibold))
                    Text(lastSyncText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("Stremio غير متصل")
                        .font(.subheadline.weight(.semibold))
                    Text("اربطه عشان تنحسب مشاهداتك لحالها.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            if store.stremioConnected {
                Button {
                    Task { await store.syncStremio() }
                } label: {
                    if store.stremioSyncing {
                        ProgressView()
                    } else {
                        Text("مزامنة الآن")
                            .font(.footnote.bold())
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.accentColor)
                .disabled(store.stremioSyncing)
            } else {
                Button {
                    onOpenSettings()
                } label: {
                    Text("اربط Stremio")
                        .font(.footnote.bold())
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.accentColor)
            }
        }
        .padding(14)
        .background(Color.accentColor.opacity(0.10))
        .cornerRadius(16)
    }

    private var lastSyncText: String {
        let dates = [store.lastSyncDate, store.lastBackgroundRefreshDate].compactMap { $0 }
        guard let latest = dates.max() else {
            return "لسى ما صارت أول مزامنة."
        }
        return "آخر مزامنة: \(Self.relativeFormatter.localizedString(for: latest, relativeTo: Date()))"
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

    // MARK: - Progress conflicts (Anitr 2.9)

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

    /// Spoiler shield on home cards (Anitr 2.9): poster blurred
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
            Button {
                store.addRecommendationToPlan(recommendation)
            } label: {
                Label("أضف للمخطط", systemImage: "plus.circle.fill")
                    .font(.footnote.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .cornerRadius(10)
            }
            .buttonStyle(.plain)
            Button {
                store.dismissRecommendation(recommendation)
            } label: {
                Text("مو مهتم")
                    .font(.footnote)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
        .frame(width: 150, alignment: .leading)
        .padding(10)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(16)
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

    // MARK: - Anitr 2.7 rows (continue / favorites / monthly /
    // trending / completed / planned)

    private var continueSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("أكمل المشاهدة", systemImage: "play.circle.fill")
            entryRow(entries: Array(continueEntries.prefix(10))) { entry in
                "الحلقة الجاية \(entry.nextEpisodeToWatch ?? 0)"
            }
        }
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
                                .tint(Color.accentColor)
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
            Button {
                Task { await store.addTrendingToPlan(show) }
            } label: {
                Label("أضف للمخطط", systemImage: "plus.circle.fill")
                    .font(.footnote.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .cornerRadius(10)
            }
            .buttonStyle(.plain)
        }
        .frame(width: 128, alignment: .leading)
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.title3.bold())
            .foregroundColor(.primary)
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.unitsStyle = .full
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
