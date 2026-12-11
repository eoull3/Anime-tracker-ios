import SwiftUI

/// Discover/search screen, presented as a sheet from «قائمتي»
/// (no longer a tab). Owns its navigation stack and close button.
/// Series/movies expansion is deferred beyond 3.1 (only the
/// optional `mediaKind` structure was prepared), so this stays
/// anime-only exactly as before.
struct DiscoverView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    /// Optional: jump to Settings (e.g. to add the TMDB key).
    /// The caller owns tab selection; this view assumes no tab.
    var onOpenSettings: (() -> Void)? = nil
    var embedded: Bool = false

    @State private var shows: [TMDBShow] = []
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var page = 1
    @State private var totalPages = 1
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var addingIds: Set<Int> = []
    @State private var addedMessage: String?

    private let tmdbService = TMDBService()
    private let columns = [GridItem(.adaptive(minimum: 108), spacing: 14)]

    var body: some View {
        NavigationStack {
            Group {
                if !store.hasTMDBKey {
                    missingKeyState
                } else {
                    content
                }
            }
            .navigationTitle("اكتشف أنمي")
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            dismiss()
                        } label: {
                            Label("إغلاق", systemImage: "xmark.circle.fill")
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "ابحث عن أنمي")
            .onSubmit(of: .search) {
                Task { await runSearch() }
            }
            .onChange(of: searchText) { newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, isSearching {
                    Task { await loadPopular() }
                }
            }
            .task {
                if store.hasTMDBKey, shows.isEmpty {
                    await loadPopular()
                }
            }
            .onChange(of: store.tmdbApiKey) { _ in
                if store.hasTMDBKey, shows.isEmpty {
                    Task { await loadPopular() }
                }
            }
        }
    }

    // MARK: - States

    private var missingKeyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "key.fill")
                .font(.system(size: 48))
                .foregroundColor(Color.accentColor)
            Text("يلزم مفتاح TMDB API")
                .font(.title3.bold())
            Text("لاكتشاف الأنمي والبحث عنه، أضف مفتاح TMDB API الخاص بك من الإعدادات. المفتاح يُحفظ على جهازك فقط.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            if let onOpenSettings {
                Button {
                    dismiss()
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
            } else {
                Button {
                    dismiss()
                } label: {
                    Label("إغلاق", systemImage: "xmark.circle.fill")
                        .font(.headline)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Color.accentColor)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(isSearching ? "نتائج البحث" : "الأكثر رواجًا الآن")
                    .font(.headline)

                if let addedMessage {
                    Label(addedMessage, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundColor(.green)
                }

                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("جارٍ التحميل…")
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else if let errorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.title2)
                            .foregroundColor(.orange)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Button("إعادة المحاولة") {
                            Task {
                                if isSearching {
                                    await runSearch()
                                } else {
                                    await loadPopular()
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.accentColor)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                } else if shows.isEmpty {
                    Text(isSearching ? "لا توجد نتائج لهذا البحث." : "لا توجد عناصر لعرضها حاليًا.")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                } else {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(shows) { show in
                            DiscoverCard(
                                show: show,
                                isInList: store.contains(tmdbId: show.id),
                                isAdding: addingIds.contains(show.id)
                            ) {
                                Task { await add(show) }
                            }
                        }
                    }

                    if page < totalPages {
                        Button {
                            Task { await loadMore() }
                        } label: {
                            if isLoadingMore {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                            } else {
                                Text("تحميل المزيد")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(Color.accentColor)
                        .disabled(isLoadingMore)
                    }
                }
            }
            .padding()
        }
        .refreshable {
            if isSearching {
                await runSearch()
            } else {
                await loadPopular()
            }
        }
    }

    // MARK: - Loading

    @MainActor
    private func loadPopular() async {
        guard store.hasTMDBKey, !isLoading else { return }
        isSearching = false
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let response = try await tmdbService.discoverAnime(apiKey: store.tmdbApiKey, page: 1)
            shows = response.results
            page = response.page
            totalPages = response.totalPages
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "حدث خطأ غير متوقع."
        }
    }

    @MainActor
    private func runSearch() async {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard store.hasTMDBKey, !query.isEmpty, !isLoading else { return }
        isSearching = true
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let response = try await tmdbService.searchAnime(apiKey: store.tmdbApiKey, query: query, page: 1)
            shows = response.results
            page = response.page
            totalPages = response.totalPages
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "حدث خطأ غير متوقع."
        }
    }

    @MainActor
    private func loadMore() async {
        guard store.hasTMDBKey, !isLoadingMore, page < totalPages else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let nextPage = page + 1
            let response: TMDBListResponse
            if isSearching {
                response = try await tmdbService.searchAnime(
                    apiKey: store.tmdbApiKey,
                    query: searchText,
                    page: nextPage
                )
            } else {
                response = try await tmdbService.discoverAnime(apiKey: store.tmdbApiKey, page: nextPage)
            }
            let knownIds = Set(shows.map { $0.id })
            shows.append(contentsOf: response.results.filter { !knownIds.contains($0.id) })
            page = response.page
            totalPages = response.totalPages
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "حدث خطأ غير متوقع."
        }
    }

    @MainActor
    private func add(_ show: TMDBShow) async {
        guard !addingIds.contains(show.id), !store.contains(tmdbId: show.id) else { return }
        addingIds.insert(show.id)
        defer { addingIds.remove(show.id) }

        // Fetch details for the episode count; fall back to list data.
        let details = try? await tmdbService.details(apiKey: store.tmdbApiKey, id: show.id)
        var genres = TMDBService.genreNames(for: details?.genres)
        if genres.isEmpty {
            genres = TMDBService.genreNames(for: show.genreIds)
        }
        let englishTitle = details?.englishName
            ?? (AnimeEntry.looksJapanese(show.displayTitle)
                || AnimeEntry.looksArabic(show.displayTitle)
                ? nil : show.displayTitle)
        let arabicTitle = [details?.name, show.name]
            .compactMap { $0 }
            .first { AnimeEntry.looksArabic($0) }

        let entry = AnimeEntry(
            tmdbId: show.id,
            title: englishTitle ?? details?.displayTitle ?? show.displayTitle,
            originalTitle: details?.originalName ?? show.originalName ?? "",
            posterPath: details?.posterPath ?? show.posterPath,
            overview: details?.overview ?? show.overview ?? "",
            totalEpisodes: details?.numberOfEpisodes ?? 0,
            watchedEpisodes: 0,
            status: .plan,
            genres: genres,
            episodeRuntimeMinutes: details?.episodeRunTime?.first,
            seasons: (details?.seasonInfos.isEmpty ?? true) ? nil : details?.seasonInfos,
            mediaKind: MediaKind.anime.rawValue,
            isFilmFormat: false,
            firstAirYear: details?.firstAirYear,
            englishTitle: englishTitle,
            specialsEpisodeCount: details?.specialsEpisodeCount,
            arabicTitle: arabicTitle
        )
        store.addOrUpdate(entry)
        addedMessage = "أُضيف «\(entry.title)» إلى قائمتك."
    }
}

// MARK: - Card

private struct DiscoverCard: View {
    let show: TMDBShow
    let isInList: Bool
    let isAdding: Bool
    let onAdd: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink {
                DiscoverPreviewView(show: show, onAdd: onAdd)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    AsyncImage(url: show.posterURL) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFill()
                        case .failure:
                            posterPlaceholder
                        case .empty:
                            ZStack {
                                posterPlaceholder
                                ProgressView()
                            }
                        @unknown default:
                            posterPlaceholder
                        }
                    }
                    .frame(height: 160)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    Text(show.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 8) {
                        if let year = show.year {
                            Text(year)
                        }
                        if let vote = show.voteAverage, vote > 0 {
                            Label(String(format: "%.1f", vote), systemImage: "star.fill")
                                .foregroundColor(.yellow)
                        }
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
            }
            .buttonStyle(.plain)

            Button(action: onAdd) {
                if isAdding {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                } else if isInList {
                    Label("في قائمتك", systemImage: "checkmark")
                        .font(.footnote.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                } else {
                    Label("إضافة", systemImage: "plus")
                        .font(.footnote.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(isInList ? .gray : Color.accentColor)
            .disabled(isInList || isAdding)
        }
    }

    private var posterPlaceholder: some View {
        ZStack {
            Color.accentColor.opacity(0.18)
            Image(systemName: "photo")
                .foregroundColor(Color.accentColor)
        }
    }
}

// MARK: - Preview (browse before adding)

/// Read-only page for a Discover result: lets you look at the work
/// (story, platforms, key facts) before deciding to add it. Nothing
/// is saved until you press «إضافة إلى قائمتي».
private struct DiscoverPreviewView: View {
    @EnvironmentObject private var store: Store

    let show: TMDBShow
    let onAdd: () -> Void

    @State private var providers: TMDBWatchRegion?
    @State private var workInfo: WorkInfo?
    @State private var storyExpanded = false
    @State private var tapped = false

    private var isInList: Bool { store.contains(tmdbId: show.id) }

    /// Throwaway entry (never saved) used only to ask the store for
    /// watch providers and work info.
    private var tempEntry: AnimeEntry {
        AnimeEntry(
            tmdbId: show.id,
            title: show.displayTitle,
            originalTitle: show.originalName ?? "",
            posterPath: show.posterPath,
            overview: show.overview ?? "",
            totalEpisodes: 0,
            watchedEpisodes: 0,
            status: .plan,
            genres: TMDBService.genreNames(for: show.genreIds),
            episodeRuntimeMinutes: nil,
            seasons: nil,
            mediaKind: MediaKind.anime.rawValue,
            isFilmFormat: false,
            firstAirYear: nil,
            englishTitle: nil,
            specialsEpisodeCount: nil,
            arabicTitle: nil
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                story
                platforms
                facts
            }
            .padding()
        }
        .navigationTitle(show.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { addBar }
        .task {
            let entry = tempEntry
            providers = await store.loadWatchProviders(for: entry)
            workInfo = await store.loadWorkInfo(for: entry)
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            AsyncImage(url: show.posterURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    ZStack {
                        Color.accentColor.opacity(0.18)
                        Image(systemName: "photo")
                            .foregroundColor(Color.accentColor)
                    }
                }
            }
            .frame(width: 110, height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 8) {
                Text(show.displayTitle)
                    .font(.title3.bold())
                if let original = show.originalName,
                   original != show.displayTitle {
                    Text(original)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 10) {
                    if let year = show.year {
                        Text(year)
                    }
                    if let vote = show.voteAverage, vote > 0 {
                        Label(String(format: "%.1f", vote), systemImage: "star.fill")
                            .foregroundColor(.yellow)
                    }
                }
                .font(.subheadline)
                .foregroundColor(.secondary)

                let genres = TMDBService.genreNames(for: show.genreIds)
                if !genres.isEmpty {
                    Text(genres.joined(separator: " • "))
                        .font(.subheadline)
                        .foregroundColor(Color.accentColor)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var story: some View {
        let overview = (show.overview ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !overview.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("القصة")
                    .font(.headline)
                TranslatableText(
                    original: overview,
                    font: .body,
                    lineLimit: storyExpanded ? nil : 4)
                if overview.count > 180 {
                    Button(storyExpanded ? "طيّ القصة" : "اقرأ المزيد") {
                        withAnimation { storyExpanded.toggle() }
                    }
                    .font(.footnote.bold())
                }
            }
        }
    }

    @ViewBuilder
    private var platforms: some View {
        if let providers {
            let list = uniqueProviders(providers.flatrate, providers.free, providers.ads)
            if !list.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("وين تشاهده")
                        .font(.headline)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(list) { provider in
                                VStack(spacing: 5) {
                                    AsyncImage(url: provider.logoURL) { phase in
                                        switch phase {
                                        case .success(let image):
                                            image.resizable().scaledToFill()
                                        default:
                                            Image(systemName: "tv")
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    .frame(width: 44, height: 44)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    Text(provider.providerName)
                                        .font(.caption2)
                                        .multilineTextAlignment(.center)
                                        .lineLimit(2)
                                        .frame(width: 64)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func uniqueProviders(
        _ lists: [TMDBWatchProvider]?...
    ) -> [TMDBWatchProvider] {
        var seen = Set<String>()
        var result: [TMDBWatchProvider] = []
        for list in lists {
            for provider in list ?? [] where seen.insert(provider.providerName).inserted {
                result.append(provider)
            }
        }
        return result
    }

    @ViewBuilder
    private var facts: some View {
        if let info = workInfo {
            VStack(alignment: .leading, spacing: 10) {
                Text("معلومات العمل")
                    .font(.headline)
                if let date = info.firstAirDate {
                    factRow(icon: "calendar", label: "تاريخ النزول", value: date)
                }
                if let status = info.workStatus {
                    factRow(icon: "antenna.radiowaves.left.and.right",
                            label: "حالة العمل", value: status)
                }
                if let episodes = info.episodeCount {
                    factRow(icon: "play.rectangle", label: "الحلقات",
                            value: "\(episodes)")
                }
                if let studio = info.studios.first {
                    factRow(icon: "building.2", label: "الاستوديو",
                            value: studio.name)
                }
            }
        }
    }

    private func factRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(Color.accentColor)
                .frame(width: 24)
            Text(label)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.semibold)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private var addBar: some View {
        Button {
            tapped = true
            onAdd()
        } label: {
            if isInList {
                Label("في قائمتك", systemImage: "checkmark")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else if tapped {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else {
                Label("إضافة إلى قائمتي", systemImage: "plus")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(isInList ? .gray : Color.accentColor)
        .disabled(isInList || tapped)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
