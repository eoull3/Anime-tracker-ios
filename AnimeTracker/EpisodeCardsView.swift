import SwiftUI

// MARK: - Episodes list + episode detail (Nexep 2.9)
//
// Functional layout requested by the user (not a copy of any
// other app's identity): overall progress header, season card
// with season poster + progress ring + collapse, «mark season»
// row, episode rows (still, numbered title, S01 • runtime •
// air date, green watched line from the watch history, circular
// check toggle), and an episode detail sheet (big still with
// gradient, work title in accent, big episode title, meta,
// real ratings only, overview, big mark/unmark button,
// prev/next cards, where-to-watch for the user's region, and
// Trakt comments with count). Spoiler shield blurs stills and
// hides overviews of unwatched episodes until tapped.

struct EpisodeCardsSection: View {
    let entry: AnimeEntry

    @EnvironmentObject private var store: Store

    @State private var catalog: EpisodeCatalog?
    @State private var loading = false
    @State private var expandedSeasons: Set<Int> = []
    @State private var didInitSeasons = false
    @State private var revealedIds: Set<String> = []
    @State private var pendingSeasonAction: SeasonAction?
    @State private var detailEpisode: EpisodeInfo?
    @State private var episodeFlags: EpisodeFlags?
    @State private var hideFiller = false

    private struct SeasonAction: Identifiable {
        let season: Int
        let title: String
        let episodes: [Int]
        let watched: Bool
        var id: String { "\(season)-\(watched)" }
    }

    private var liveEntry: AnimeEntry {
        store.entry(id: entry.id) ?? entry
    }

    var body: some View {
        Section {
            if liveEntry.isMovie {
                movieCard
            } else if loading && catalog == nil {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("نجيب صور وعناوين الحلقات…")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            } else if let catalog {
                progressHeader
                recapView(catalog)
                SeasonCurveView(entry: liveEntry, catalog: catalog)
                fillerToggleRow
                ForEach(catalog.seasons, id: \.self) { season in
                    seasonCard(season, catalog: catalog)
                }
                if let source = catalog.sourceNote {
                    Text("صور وعناوين الحلقات من \(source). اضغط الحلقة لتفاصيلها، والدائرة لتعليمها مشاهدة أو إلغائها وحدها؛ الفجوات تنحفظ.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("ما توفرت صور/عناوين حلقات من TMDB أو Cinemeta لهذا العمل، فالصفوف بصورة العمل. أضف مفتاح TMDB من الإعدادات أو صحّح المطابقة.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        } header: {
            Text(liveEntry.isMovie ? "الفيلم" : "الحلقات")
        }
        .task { await loadCatalog() }
        .confirmationDialog(
            Text(pendingSeasonAction?.watched == true
                ? "وضع علامة مشاهدة على \(pendingSeasonAction?.title ?? "") كاملًا؟"
                : "إلغاء علامة مشاهدة \(pendingSeasonAction?.title ?? "") كاملًا؟"),
            isPresented: Binding(
                get: { pendingSeasonAction != nil },
                set: { if !$0 { pendingSeasonAction = nil } }),
            titleVisibility: .visible
        ) {
            Button(pendingSeasonAction?.watched == true
                ? "وضع علامة مشاهدة للموسم" : "إلغاء التعليم") {
                if let action = pendingSeasonAction {
                    store.setEpisodesWatched(
                        liveEntry,
                        episodes: Set(action.episodes),
                        watched: action.watched)
                }
                pendingSeasonAction = nil
            }
            Button("إلغاء", role: .cancel) { pendingSeasonAction = nil }
        } message: {
            Text("ينعكس على تقدمك وسجل المشاهدة، وتقدر تعدّل أي حلقة وحدها بعدها.")
        }
        .sheet(item: $detailEpisode) { episode in
            if let catalog {
                EpisodeDetailSheet(
                    entry: liveEntry,
                    episode: episode,
                    catalog: catalog)
                    .environmentObject(store)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private func loadCatalog() async {
        guard !liveEntry.isMovie, catalog == nil, !loading else { return }
        loading = true
        let loaded = await EpisodeCatalogService().load(
            for: liveEntry, tmdbApiKey: store.tmdbApiKey)
        catalog = loaded
        loading = false
        initExpandedSeasons(loaded)
        episodeFlags = await FillerService.load(malId: liveEntry.malId)
    }

    private func initExpandedSeasons(_ catalog: EpisodeCatalog) {
        guard !didInitSeasons else { return }
        didInitSeasons = true
        let next = liveEntry.nextEpisodeToWatch
        if let next,
           let match = catalog.episodes.first(where: { $0.absolute == next }) {
            expandedSeasons = [match.season]
        } else if let first = catalog.seasons.first(where: { $0 > 0 })
            ?? catalog.seasons.first {
            expandedSeasons = [first]
        }
    }

    // MARK: - Overall progress header

    private var progressHeader: some View {
        let entry = liveEntry
        let total = entry.totalEpisodes
        let percent = total > 0
            ? Int((Double(entry.watchedEpisodes) / Double(total) * 100).rounded())
            : 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(total > 0
                    ? "\(entry.watchedEpisodes) / \(total) حلقة تمت مشاهدتها"
                    : "\(entry.watchedEpisodes) حلقة تمت مشاهدتها")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if total > 0 {
                    Text("\(percent)%")
                        .font(.subheadline.bold())
                        .foregroundColor(Color.accentColor)
                }
            }
            if total > 0 {
                ProgressView(value: entry.progressFraction)
                    .tint(Color.accentColor)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Movie

    private var movieCard: some View {
        let watched = liveEntry.watchedSet.contains(1) || liveEntry.isFinished
        return HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: liveEntry.posterURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                case .failure, .empty:
                    ZStack {
                        Color.accentColor.opacity(0.18)
                        Image(systemName: "photo")
                            .foregroundColor(Color.accentColor)
                    }
                @unknown default:
                    Color.accentColor.opacity(0.18)
                }
            }
            .frame(width: 92, height: 132)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 8) {
                Text(liveEntry.title)
                    .font(.headline)
                    .lineLimit(2)
                if let runtime = liveEntry.episodeRuntimeMinutes, runtime > 0 {
                    Label("\(runtime) دقيقة", systemImage: "clock")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Label(
                    watched ? "تمت المشاهدة" : "لسى ما شاهدته",
                    systemImage: watched ? "checkmark.circle.fill" : "circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(watched ? .green : .secondary)
                HStack(spacing: 10) {
                    StremioPlayButton(entry: liveEntry, compact: true)
                    Button {
                        store.toggleEpisode(liveEntry, episode: 1)
                    } label: {
                        Label(
                            watched ? "إلغاء التعليم" : "وضع علامة مشاهدة",
                            systemImage: watched ? "xmark.circle" : "checkmark.circle")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                    .tint(Color.accentColor)
                }
            }
            Spacer()
        }
        .padding(.vertical, 6)
    }

    // MARK: - «ما فاتني» recap (watched only, no spoilers)

    @ViewBuilder
    private func recapView(_ catalog: EpisodeCatalog) -> some View {
        let entry = liveEntry
        let awayLong = entry.status == .paused
            || (entry.daysSinceLastWatched ?? 0) >= 14
        let watched = catalog.episodes
            .filter { episode in
                guard let absolute = episode.absolute else { return false }
                return entry.watchedSet.contains(absolute)
            }
            .sorted { ($0.absolute ?? 0) < ($1.absolute ?? 0) }
        let recent = Array(watched.suffix(3))
        if awayLong, !recent.isEmpty,
           recent.contains(where: { $0.title != nil || $0.overview != nil }) {
            VStack(alignment: .leading, spacing: 8) {
                Label("ما فاتني — آخر ما شاهدته", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                if let days = entry.daysSinceLastWatched, days > 0 {
                    Text("توقفت من \(days) يوم. هذا تذكير بآخر حلقات شاهدتها فقط، بدون أي حرق للي جاي.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                ForEach(recent) { episode in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(episode.seasonEpisodeLabel)\(episode.title.map { " — \($0)" } ?? "")")
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if let overview = episode.overview {
                            Text(overview)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if let source = catalog.sourceNote {
                    Text("عناوين ونبذات الحلقات من \(source).")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.08))
            .cornerRadius(14)
            .padding(.vertical, 4)
        }
    }

    // MARK: - Filler guide (4.6, Jikan)

    @ViewBuilder
    private var fillerToggleRow: some View {
        if let flags = episodeFlags,
           !flags.filler.isEmpty || !flags.recap.isEmpty {
            Toggle(isOn: $hideFiller) {
                Label(
                    "تخطى الفلر والملخصات (\(flags.filler.count + flags.recap.count))",
                    systemImage: "forward.fill")
                    .font(.subheadline.weight(.semibold))
            }
            .tint(NexepTheme.violet)
        }
    }

    private func flagBadge(_ episode: EpisodeInfo) -> String? {
        guard let absolute = episode.absolute, let flags = episodeFlags
        else { return nil }
        if flags.filler.contains(absolute) { return "فلر" }
        if flags.recap.contains(absolute) { return "ملخص" }
        return nil
    }

    // MARK: - Season card

    private func seasonTitle(_ season: Int) -> String {
        if season == 0 { return "حلقات خاصة" }
        let name = (liveEntry.seasons ?? [])
            .first(where: { $0.seasonNumber == season })?.name?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, !name.isEmpty, name != "Season \(season)" {
            return name
        }
        return "الموسم \(season)"
    }

    private func seasonCard(_ season: Int, catalog: EpisodeCatalog) -> some View {
        let allEpisodes = catalog.episodes(inSeason: season)
        let episodes = hideFiller
            ? allEpisodes.filter { episode in
                guard let absolute = episode.absolute,
                      let flags = episodeFlags else { return true }
                return !flags.filler.contains(absolute)
                    && !flags.recap.contains(absolute)
            }
            : allEpisodes
        let absoluteNumbers = episodes.compactMap(\.absolute)
        let watchedCount = absoluteNumbers.filter {
            liveEntry.watchedSet.contains($0)
        }.count
        let isExpanded = expandedSeasons.contains(season)
        let allWatched = !absoluteNumbers.isEmpty
            && watchedCount == absoluteNumbers.count
        let fraction = absoluteNumbers.isEmpty
            ? 0.0
            : Double(watchedCount) / Double(absoluteNumbers.count)
        let posterURL = catalog.seasonPosterURLs?[String(season)]
            .flatMap { URL(string: $0) } ?? liveEntry.posterURL

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation {
                    if isExpanded {
                        expandedSeasons.remove(season)
                    } else {
                        expandedSeasons.insert(season)
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    AsyncImage(url: posterURL) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        case .failure, .empty:
                            ZStack {
                                Color.accentColor.opacity(0.18)
                                Image(systemName: "photo")
                                    .foregroundColor(Color.accentColor)
                            }
                        @unknown default:
                            Color.accentColor.opacity(0.18)
                        }
                    }
                    .frame(width: 48, height: 68)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(seasonTitle(season))
                            .font(.headline)
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text(season == 0
                            ? "\(episodes.count) حلقة خاصة، منفصلة عن تقدمك"
                            : "\(watchedCount) / \(absoluteNumbers.count) حلقة")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if season > 0 {
                        progressRing(fraction: fraction)
                    }
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
                .padding(.vertical, 8)
            }
            .buttonStyle(.plain)

            if isExpanded {
                if season > 0, !absoluteNumbers.isEmpty {
                    Button {
                        pendingSeasonAction = SeasonAction(
                            season: season,
                            title: seasonTitle(season),
                            episodes: absoluteNumbers,
                            watched: !allWatched)
                    } label: {
                        HStack(spacing: 12) {
                            checkCircle(watched: allWatched, size: 28)
                            Text(allWatched
                                ? "إلغاء علامة مشاهدة الموسم"
                                : "وضع علامة مشاهدة للموسم")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.primary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(episodes) { episode in
                    Divider()
                    episodeRow(episode)
                }
            }
        }
        .padding(.horizontal, 12)
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(16)
        .padding(.vertical, 4)
    }

    private func progressRing(fraction: Double) -> some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.30), lineWidth: 4)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, fraction)))
                .stroke(
                    Color.accentColor,
                    style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if fraction >= 1 {
                Image(systemName: "checkmark")
                    .font(.caption2.bold())
                    .foregroundColor(.green)
            }
        }
        .frame(width: 34, height: 34)
    }

    private func checkCircle(watched: Bool, size: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(watched ? Color.green : Color.secondary.opacity(0.22))
                .frame(width: size, height: size)
            if watched {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.45, weight: .bold))
                    .foregroundColor(.white)
            }
        }
    }

    // MARK: - Episode row

    private func isShielded(_ episode: EpisodeInfo) -> Bool {
        guard store.spoilerShieldEnabled else { return false }
        guard !revealedIds.contains(episode.id) else { return false }
        guard let absolute = episode.absolute else { return true }
        return !liveEntry.watchedSet.contains(absolute)
    }

    private func watchedDate(for absolute: Int) -> Date? {
        store.watchEvents
            .filter { $0.entryId == liveEntry.id && $0.episode == absolute }
            .map(\.date)
            .max()
    }

    private func metaLine(_ episode: EpisodeInfo) -> String {
        var parts: [String] = [String(format: "S%02d", episode.season)]
        if let runtime = episode.runtimeMinutes ?? liveEntry.episodeRuntimeMinutes,
           runtime > 0 {
            parts.append("\(runtime) د")
        }
        if let airDate = episode.airDate {
            parts.append(Self.dateFormatter.string(from: airDate))
        }
        if let rating = episode.tmdbRating, rating > 0 {
            parts.append("★ \(String(format: "%.1f", rating))")
        }
        return parts.joined(separator: " • ")
    }

    private func episodeRow(_ episode: EpisodeInfo) -> some View {
        let entry = liveEntry
        let watched = episode.absolute.map { entry.watchedSet.contains($0) } ?? false
        let shielded = isShielded(episode)

        return HStack(alignment: .center, spacing: 12) {
            Button {
                detailEpisode = episode
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        AsyncImage(url: episode.stillURL ?? entry.posterURL) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            case .failure, .empty:
                                ZStack {
                                    Color.accentColor.opacity(0.18)
                                    Image(systemName: "play.rectangle.fill")
                                        .foregroundColor(Color.accentColor)
                                }
                            @unknown default:
                                Color.accentColor.opacity(0.18)
                            }
                        }
                        .frame(width: 96, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .blur(radius: shielded ? 12 : 0)
                        .clipped()
                        if shielded {
                            Image(systemName: "eye.slash.fill")
                                .foregroundColor(.white)
                                .padding(6)
                                .background(Color.black.opacity(0.45), in: Circle())
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(shielded
                            ? "\(episode.episodeInSeason). عنوان مخفي بدرع الحرق"
                            : "\(episode.episodeInSeason). \(episode.title ?? "الحلقة \(episode.episodeInSeason)")")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            Text(metaLine(episode))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            if let badge = flagBadge(episode) {
                                Text(badge)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.22), in: Capsule())
                                    .foregroundColor(.orange)
                            }
                            if let absolute = episode.absolute,
                               let mine = liveEntry.episodeRatings?[String(absolute)] {
                                Text("★ \(String(format: "%.0f", mine))")
                                    .font(.caption2.bold())
                                    .foregroundColor(.yellow)
                            }
                        }
                        if watched, let absolute = episode.absolute {
                            if let date = watchedDate(for: absolute) {
                                Text("تمت المشاهدة • \(Self.dateFormatter.string(from: date))")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.green)
                            } else {
                                Text("تمت المشاهدة")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.green)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            StremioEpisodePlayButton(
                entry: entry,
                season: episode.season,
                episodeInSeason: episode.episodeInSeason,
                absolute: episode.absolute)

            if let absolute = episode.absolute {
                Button {
                    store.toggleEpisode(entry, episode: absolute)
                } label: {
                    checkCircle(watched: watched, size: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(watched
                    ? "إلغاء تعليم الحلقة \(episode.episodeInSeason)"
                    : "وضع علامة مشاهدة على الحلقة \(episode.episodeInSeason)")
            }
        }
        .padding(.vertical, 8)
    }

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}

// MARK: - Episode detail sheet

struct EpisodeDetailSheet: View {
    let entry: AnimeEntry
    let catalog: EpisodeCatalog

    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var episode: EpisodeInfo
    @State private var revealed = false
    @State private var providers: TMDBWatchRegion?
    @State private var providersLoaded = false
    @State private var anilistScore: Double?
    @State private var imdbRating: String?
    @State private var traktCommentCount: Int?
    @State private var showingComments = false
    @State private var arabicOverview: String?
    @State private var showingArabicOverview = false
    @State private var translateNote: String?
    @State private var translating = false
    @State private var shareCardImage: Image?

    init(entry: AnimeEntry, episode: EpisodeInfo, catalog: EpisodeCatalog) {
        self.entry = entry
        self.catalog = catalog
        _episode = State(initialValue: episode)
    }

    private var liveEntry: AnimeEntry {
        store.entry(id: entry.id) ?? entry
    }

    private var watched: Bool {
        episode.absolute.map { liveEntry.watchedSet.contains($0) } ?? false
    }

    private var shielded: Bool {
        store.spoilerShieldEnabled && !watched && !revealed
    }

    private var orderedEpisodes: [EpisodeInfo] {
        catalog.episodes.sorted {
            if $0.season != $1.season { return $0.season < $1.season }
            return $0.episodeInSeason < $1.episodeInSeason
        }
    }

    private var previousEpisode: EpisodeInfo? {
        guard let index = orderedEpisodes.firstIndex(where: { $0.id == episode.id }),
              index > 0 else { return nil }
        return orderedEpisodes[index - 1]
    }

    private var nextEpisode: EpisodeInfo? {
        guard let index = orderedEpisodes.firstIndex(where: { $0.id == episode.id }),
              index + 1 < orderedEpisodes.count else { return nil }
        return orderedEpisodes[index + 1]
    }

    var body: some View {
        // Full-bleed episode page (Nexep 3.0, user's reference):
        // big still with gradient + circular close/options,
        // work title in accent caps, big episode title over the
        // gradient, meta + rating badges, overview with a
        // translate action, wide mark button, prev/next cards,
        // where-to-watch, and a floating comments pill.
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    hero
                    VStack(alignment: .leading, spacing: 18) {
                        ratingsRow
                        overviewBlock
                        markButton
                        if let absolute = episode.absolute {
                            EpisodeRatingControl(entry: liveEntry, absolute: absolute)
                        }
                        StremioEpisodePlayButton(
                            entry: liveEntry,
                            season: episode.season,
                            episodeInSeason: episode.episodeInSeason,
                            absolute: episode.absolute)
                        prevNextRow
                        whereToWatch
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 110)
            }
            commentsPill
                .padding(.bottom, 18)
        }
        .background(Color(.systemBackground))
        .task(id: episode.id) {
            shareCardImage = renderShareCard()
            revealed = false
            arabicOverview = nil
            showingArabicOverview = false
            translateNote = nil
            await loadExtras()
        }
        .sheet(isPresented: $showingComments) {
            TraktCommentsView(
                entry: liveEntry,
                season: episode.season,
                episode: episode.episodeInSeason)
                .environmentObject(store)
        }
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            AsyncImage(url: episode.stillURL ?? liveEntry.posterURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                case .failure, .empty:
                    ZStack {
                        Color.accentColor.opacity(0.25)
                        Image(systemName: "play.rectangle.fill")
                            .font(.largeTitle)
                            .foregroundColor(Color.accentColor)
                    }
                @unknown default:
                    Color.accentColor.opacity(0.25)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 300)
            .clipped()
            .blur(radius: shielded ? 18 : 0)

            LinearGradient(
                colors: [
                    Color.black.opacity(0.35), .clear,
                    Color.black.opacity(0.45), Color.black.opacity(0.88)
                ],
                startPoint: .top,
                endPoint: .bottom)
            .frame(height: 300)

            VStack(spacing: 0) {
                HStack {
                    Menu {
                        if let absolute = episode.absolute {
                            Button {
                                store.toggleEpisode(liveEntry, episode: absolute)
                            } label: {
                                Label(
                                    watched
                                        ? "إلغاء علامة المشاهدة"
                                        : "وضع علامة مشاهدة على الحلقة",
                                    systemImage: watched
                                        ? "xmark.circle" : "checkmark.circle")
                            }
                        }
                        ShareLink(item: shareText) {
                            Label("مشاركة الحلقة", systemImage: "square.and.arrow.up")
                        }
                        if let shareCardImage {
                            ShareLink(
                                item: shareCardImage,
                                preview: SharePreview(shareText, image: shareCardImage)) {
                                Label("مشاركة كبطاقة صورة", systemImage: "photo")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.headline.bold())
                            .foregroundColor(.white)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.35), in: Circle())
                    }
                    .accessibilityLabel("خيارات الحلقة")
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.headline.bold())
                            .foregroundColor(.white)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.35), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("إغلاق")
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)

                Spacer()

                if shielded {
                    Button {
                        revealed = true
                    } label: {
                        Label("صورة ونبذة مخفيتان بدرع الحرق — اضغط للكشف",
                              systemImage: "eye.slash.fill")
                            .font(.footnote.bold())
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color.black.opacity(0.55), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 10)
                }

                titleBlock
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }
            .frame(height: 300)
        }
    }

    private var shareText: String {
        let work = liveEntry.preferredTitle(language: store.titleLanguage)
        let title = episode.title ?? "الحلقة \(episode.episodeInSeason)"
        return "\(work) — \(String(format: "S%02d • E%02d", episode.season, episode.episodeInSeason)) \(title)"
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(liveEntry.preferredTitle(
                    language: store.titleLanguage).uppercased())
                    .font(.subheadline.bold())
                    .foregroundColor(Color.accentColor)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundColor(Color.accentColor)
            }
            Text(shielded
                ? "الحلقة \(episode.episodeInSeason)"
                : (episode.title ?? "الحلقة \(episode.episodeInSeason)"))
                .font(.title2.bold())
                .foregroundColor(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            HStack(spacing: 6) {
                Text(String(format: "S%02d • E%02d",
                            episode.season, episode.episodeInSeason))
                if let airDate = episode.airDate {
                    Text("•")
                    Image(systemName: "calendar")
                        .font(.caption)
                    Text(EpisodeCardsSection.dateFormatter.string(from: airDate))
                }
                if let runtime = episode.runtimeMinutes
                    ?? liveEntry.episodeRuntimeMinutes, runtime > 0 {
                    Text("• \(runtime) د")
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.white.opacity(0.85))
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    /// Real ratings only: TMDB episode vote, IMDb/AniList work
    /// scores when fetched, and the user's own rating. Nothing
    /// is shown for a source we have no number from.
    @ViewBuilder
    private var ratingsRow: some View {
        let hasAny = episode.tmdbRating != nil
            || imdbRating != nil
            || anilistScore != nil
            || liveEntry.rating > 0
        if hasAny {
            HStack(spacing: 14) {
                if let rating = episode.tmdbRating, rating > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .foregroundColor(.yellow)
                        Text(String(format: "%.1f", rating / 2))
                            .font(.subheadline.bold())
                        if let count = episode.tmdbVoteCount {
                            Text("(\(count))")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                if let rating = episode.tmdbRating, rating > 0 {
                    ratingBadge(
                        label: "TMDB",
                        value: String(format: "%.1f", rating),
                        detail: episode.tmdbVoteCount.map { "(\($0))" })
                }
                if let imdbRating, !imdbRating.isEmpty {
                    ratingBadge(label: "IMDb", value: imdbRating, detail: nil)
                }
                if let anilistScore, anilistScore > 0 {
                    ratingBadge(
                        label: "AniList",
                        value: String(format: "%.1f", anilistScore / 10),
                        detail: nil)
                }
                if liveEntry.rating > 0 {
                    ratingBadge(
                        label: "تقييمك",
                        value: String(format: "%.1f", liveEntry.rating),
                        detail: nil)
                }
                Spacer()
            }
        }
    }

    private func ratingBadge(label: String, value: String, detail: String?) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.caption2.bold())
                .foregroundColor(label == "IMDb" ? .black : .white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    label == "IMDb" ? Color.yellow
                        : label == "AniList" ? Color.pink
                        : Color.accentColor,
                    in: RoundedRectangle(cornerRadius: 4))
            Text(value)
                .font(.subheadline.bold())
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder
    private var overviewBlock: some View {
        if shielded {
            Text("نبذة الحلقة مخفية بدرع الحرق. اضغط صورة الحلقة للكشف.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        } else if let overview = episode.overview {
            VStack(alignment: .leading, spacing: 8) {
                Text(showingArabicOverview
                    ? (arabicOverview ?? overview) : overview)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                if !AnimeEntry.looksArabic(overview) {
                    Button {
                        Task { await toggleArabicOverview() }
                    } label: {
                        if translating {
                            HStack(spacing: 6) {
                                ProgressView()
                                Text("نجيب الترجمة…")
                            }
                            .font(.subheadline.weight(.semibold))
                        } else {
                            Text(showingArabicOverview ? "الأصل" : "ترجمة")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .disabled(translating)
                }
                if let translateNote {
                    Text(translateNote)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        } else {
            Text("ما عندنا نبذة لهذه الحلقة من TMDB أو Cinemeta.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }

    /// «ترجمة»: Arabic episode overview from TMDB ar-SA when it
    /// exists. No machine-translation service is bundled, so a
    /// missing Arabic overview is reported honestly.
    private func toggleArabicOverview() async {
        if showingArabicOverview {
            showingArabicOverview = false
            return
        }
        if arabicOverview != nil {
            showingArabicOverview = true
            return
        }
        guard store.hasTMDBKey, let tmdbId = liveEntry.tmdbId else {
            translateNote = "الترجمة تحتاج مفتاح TMDB وربط العمل به."
            return
        }
        translating = true
        defer { translating = false }
        let details = try? await TMDBService().seasonDetails(
            apiKey: store.tmdbApiKey, id: tmdbId,
            season: episode.season, language: "ar-SA")
        let arabic = (details?.episodes ?? [])
            .first { $0.episodeNumber == episode.episodeInSeason }?
            .overview?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let arabic, !arabic.isEmpty, AnimeEntry.looksArabic(arabic) {
            arabicOverview = arabic
            showingArabicOverview = true
            translateNote = nil
        } else {
            translateNote = "ما توفرت نبذة عربية لهذه الحلقة في TMDB."
        }
    }

    @ViewBuilder
    private var markButton: some View {
        if let absolute = episode.absolute {
            Button {
                store.toggleEpisode(liveEntry, episode: absolute)
            } label: {
                Label(
                    watched
                        ? "إلغاء علامة المشاهدة"
                        : "وضع علامة مشاهدة على الحلقة",
                    systemImage: watched ? "xmark.circle.fill" : "checkmark.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(watched ? Color.green : Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        } else {
            Text("حلقة خاصة منفصلة عن تقدمك الأساسي، فما تدخل في حساب المشاهدة.")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    private var prevNextRow: some View {
        HStack(spacing: 12) {
            navCard(title: "التالي", target: nextEpisode, isNext: true)
            navCard(title: "السابق", target: previousEpisode, isNext: false)
        }
    }

    @ViewBuilder
    private func navCard(title: String, target: EpisodeInfo?, isNext: Bool) -> some View {
        if let target {
            Button {
                episode = target
            } label: {
                HStack(spacing: 10) {
                    if !isNext {
                        Image(systemName: "chevron.left")
                    }
                    VStack(alignment: isNext ? .trailing : .leading, spacing: 2) {
                        Text(title)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(String(
                            format: "S%02d • E%02d",
                            target.season, target.episodeInSeason))
                            .font(.headline)
                            .foregroundColor(.primary)
                    }
                    if isNext {
                        Image(systemName: "chevron.right")
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
                .padding(14)
                .background(Color.secondary.opacity(0.12))
                .cornerRadius(14)
            }
            .buttonStyle(.plain)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("—")
                    .font(.headline)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color.secondary.opacity(0.06))
            .cornerRadius(14)
        }
    }

    private var regionName: String {
        switch store.watchRegion {
        case "SA": return "السعودية"
        case "AE": return "الإمارات"
        case "KW": return "الكويت"
        case "QA": return "قطر"
        case "EG": return "مصر"
        case "US": return "أمريكا"
        default: return store.watchRegion
        }
    }

    private var whereToWatch: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("أين يمكن المشاهدة؟")
                    .font(.headline)
                Text(regionName)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
            }
            HStack(spacing: 10) {
                Image(systemName: "play.tv.fill")
                    .foregroundColor(Color.accentColor)
                Text("Stremio — خيارك الحالي في Nexep")
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            if !providersLoaded {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("ندور منصات العرض…")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            } else if let providers, !providers.isEmpty {
                providerGroup(title: "اشتراك", providers: providers.flatrate)
                providerGroup(title: "مجاني", providers: providers.free)
                providerGroup(title: "مع إعلانات", providers: providers.ads)
                providerGroup(title: "إيجار", providers: providers.rent)
                providerGroup(title: "شراء", providers: providers.buy)
                Text("بيانات المنصات من TMDB / JustWatch لمنطقة \(regionName).")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text(store.hasTMDBKey
                    ? "ما لقينا منصات عرض مسجلة في \(regionName) في TMDB / JustWatch."
                    : "أضف مفتاح TMDB من الإعدادات لعرض منصات البث في \(regionName).")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder
    private func providerGroup(title: String, providers: [TMDBWatchProvider]?) -> some View {
        if let providers, !providers.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(providers) { provider in
                            VStack(spacing: 5) {
                                AsyncImage(url: provider.logoURL) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().scaledToFill()
                                    case .failure, .empty:
                                        Image(systemName: "tv")
                                            .foregroundColor(.secondary)
                                    @unknown default:
                                        Image(systemName: "tv")
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                Text(provider.providerName)
                                    .font(.caption2)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(width: 68)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var commentsPill: some View {
        Button {
            showingComments = true
        } label: {
            HStack(spacing: 10) {
                AsyncImage(url: liveEntry.posterURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure, .empty:
                        Image(systemName: "text.bubble.fill")
                            .foregroundColor(Color.accentColor)
                    @unknown default:
                        Image(systemName: "text.bubble.fill")
                            .foregroundColor(Color.accentColor)
                    }
                }
                .frame(width: 34, height: 34)
                .clipShape(Circle())
                Text(traktCommentCount.map { "التعليقات (\($0))" } ?? "التعليقات")
                    .font(.headline)
                    .foregroundColor(.primary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Color.secondary.opacity(0.18), in: Capsule())
            .shadow(color: Color.black.opacity(0.25), radius: 12, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("تعليقات Trakt على الحلقة")
    }

    @MainActor
    private func renderShareCard() -> Image? {
        renderNexepShareCard(
            workTitle: liveEntry.preferredTitle(language: store.titleLanguage),
            headline: episode.title ?? "الحلقة \(episode.episodeInSeason)",
            detail: String(format: "S%02d • E%02d", episode.season, episode.episodeInSeason))
    }

    // MARK: - Extras loading (ratings, providers, comment count)

    private func loadExtras() async {
        if !providersLoaded {
            providers = await store.loadWatchProviders(for: liveEntry)
            providersLoaded = true
        }
        if anilistScore == nil, let anilistId = liveEntry.anilistId {
            anilistScore = await Self.fetchAniListScore(id: anilistId)
        }
        if imdbRating == nil, let imdbId = liveEntry.imdbId,
           imdbId.hasPrefix("tt"),
           let meta = try? await StremioService().fetchCinemeta(imdbId: imdbId) {
            imdbRating = meta.imdbRating
        }
        if store.hasTraktClientId {
            let token = store.traktConnected ? await store.freshTraktToken() : nil
            let service = TraktService(
                clientId: store.traktClientId, accessToken: token)
            if let comments = try? await service.comments(
                for: liveEntry, sort: .newest,
                season: episode.season, episode: episode.episodeInSeason) {
                traktCommentCount = comments.count
            }
        }
    }

    /// AniList average score (0...100) from the public API.
    private static func fetchAniListScore(id: Int) async -> Double? {
        let query = "query ($id: Int) { Media(id: $id, type: ANIME) { averageScore } }"
        let payload: [String: Any] = ["query": query, "variables": ["id": id]]
        guard let url = URL(string: "https://graphql.anilist.co"),
              let body = try? JSONSerialization.data(withJSONObject: payload)
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObject = json["data"] as? [String: Any],
              let media = dataObject["Media"] as? [String: Any],
              let score = media["averageScore"] as? Double
        else { return nil }
        return score
    }
}


/// Shareable episode/work card image (Nexep 3.9). Text-only
/// rendering (no network poster) so ImageRenderer is reliable.
struct NexepShareCard: View {
    let workTitle: String
    let headline: String
    let detail: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Nexep", systemImage: "play.rectangle.fill")
                .font(.headline.bold())
                .foregroundColor(.white.opacity(0.85))
            Spacer()
            Text(workTitle.uppercased())
                .font(.subheadline.bold())
                .foregroundColor(accent)
                .lineLimit(2)
            Text(headline)
                .font(.largeTitle.bold())
                .foregroundColor(.white)
                .lineLimit(3)
            Text(detail)
                .font(.headline)
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(2)
        }
        .padding(28)
        .frame(width: 540, height: 540, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color.black, accent.opacity(0.55)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
        .environment(\.layoutDirection, .leftToRight)
    }
}

@MainActor
func renderNexepShareCard(workTitle: String, headline: String, detail: String) -> Image? {
    let renderer = ImageRenderer(content: NexepShareCard(
        workTitle: workTitle, headline: headline, detail: detail,
        accent: Color.accentColor))
    renderer.scale = 2
    guard let uiImage = renderer.uiImage else { return nil }
    return Image(uiImage: uiImage)
}
