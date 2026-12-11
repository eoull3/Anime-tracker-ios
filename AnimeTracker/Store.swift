import Foundation

/// App state: the local anime list, API credentials (Keychain)
/// and Stremio sync. Entries persist as JSON in Documents.
@MainActor
final class Store: ObservableObject {
    @Published private(set) var entries: [AnimeEntry] = []

    /// User's TMDB API key. Assigning persists it to the Keychain
    /// (an empty value deletes it).
    @Published var tmdbApiKey: String = "" {
        didSet {
            let trimmed = tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                Keychain.delete(account: Self.tmdbKeyAccount)
            } else {
                Keychain.save(trimmed, account: Self.tmdbKeyAccount)
            }
        }
    }

    @Published private(set) var stremioConnected: Bool = false
    @Published private(set) var stremioSyncing: Bool = false
    @Published var lastSyncMessage: String?
    @Published private(set) var lastSyncDate: Date?

    private static let tmdbKeyAccount = "tmdbApiKey"
    private static let stremioAuthAccount = "stremioAuthKey"
    private static let lastSyncDateKey = "lastStremioSyncDate"

    private let tmdbService = TMDBService()
    private let stremioService = StremioService()

    init() {
        entries = Self.loadEntries()
        // didSet does not fire during initialization, so loading the
        // saved key here does not rewrite the Keychain.
        tmdbApiKey = Keychain.load(account: Self.tmdbKeyAccount) ?? ""
        stremioConnected = Keychain.load(account: Self.stremioAuthAccount) != nil
        let storedDate = UserDefaults.standard.double(forKey: Self.lastSyncDateKey)
        lastSyncDate = storedDate > 0 ? Date(timeIntervalSince1970: storedDate) : nil
    }

    var hasTMDBKey: Bool {
        !tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Persistence

    private static var entriesFileURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return documents.appendingPathComponent("anime-list.json")
    }

    private static func loadEntries() -> [AnimeEntry] {
        guard let data = try? Data(contentsOf: entriesFileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([AnimeEntry].self, from: data)) ?? []
    }

    private func saveEntries() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: Self.entriesFileURL, options: [.atomic])
    }

    // MARK: - Entry mutations

    func contains(tmdbId: Int) -> Bool {
        entries.contains { $0.tmdbId == tmdbId }
    }

    func entry(tmdbId: Int) -> AnimeEntry? {
        entries.first { $0.tmdbId == tmdbId }
    }

    private func index(matching candidate: AnimeEntry) -> Int? {
        if let tmdbId = candidate.tmdbId,
           let index = entries.firstIndex(where: { $0.tmdbId == tmdbId }) {
            return index
        }
        if let imdbId = candidate.imdbId, !imdbId.isEmpty,
           let index = entries.firstIndex(where: { $0.imdbId == imdbId }) {
            return index
        }
        if let stremioId = candidate.stremioId, !stremioId.isEmpty,
           let index = entries.firstIndex(where: { $0.stremioId == stremioId }) {
            return index
        }
        let title = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !title.isEmpty,
           let index = entries.firstIndex(where: {
               $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == title
           }) {
            return index
        }
        return nil
    }

    /// Inserts a new entry or merges into the existing one (matched by
    /// TMDB / IMDb / Stremio id, then title). Rating, favorite and notes
    /// are always preserved on merge; empty incoming fields never erase
    /// existing data and watched progress never goes backwards.
    @discardableResult
    func addOrUpdate(_ candidate: AnimeEntry) -> AnimeEntry {
        guard let index = index(matching: candidate) else {
            entries.append(candidate)
            sortEntries()
            saveEntries()
            return candidate
        }

        var merged = candidate
        let existing = entries[index]
        merged.id = existing.id
        merged.rating = existing.rating
        merged.favorite = existing.favorite
        merged.notes = existing.notes
        merged.tmdbId = candidate.tmdbId ?? existing.tmdbId
        merged.imdbId = candidate.imdbId ?? existing.imdbId
        merged.stremioId = candidate.stremioId ?? existing.stremioId
        if merged.originalTitle.isEmpty { merged.originalTitle = existing.originalTitle }
        if merged.posterPath == nil { merged.posterPath = existing.posterPath }
        if merged.overview.isEmpty { merged.overview = existing.overview }
        if merged.totalEpisodes == 0 { merged.totalEpisodes = existing.totalEpisodes }
        if merged.genres.isEmpty { merged.genres = existing.genres }
        if merged.lastWatched == nil { merged.lastWatched = existing.lastWatched }
        merged.watchedEpisodes = max(existing.watchedEpisodes, candidate.watchedEpisodes)
        if merged.totalEpisodes > 0 {
            merged.watchedEpisodes = min(merged.watchedEpisodes, merged.totalEpisodes)
        }

        entries[index] = merged
        sortEntries()
        saveEntries()
        return merged
    }

    func update(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entry
        updated.rating = min(10, max(0, updated.rating))
        updated.totalEpisodes = max(0, updated.totalEpisodes)
        updated.watchedEpisodes = max(0, updated.watchedEpisodes)
        if updated.totalEpisodes > 0 {
            updated.watchedEpisodes = min(updated.watchedEpisodes, updated.totalEpisodes)
        }
        entries[index] = updated
        saveEntries()
    }

    func delete(_ entry: AnimeEntry) {
        entries.removeAll { $0.id == entry.id }
        saveEntries()
    }

    func delete(atOffsets offsets: IndexSet, in list: [AnimeEntry]) {
        let ids = offsets.map { list[$0].id }
        entries.removeAll { ids.contains($0.id) }
        saveEntries()
    }

    func incrementEpisode(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entries[index]
        if updated.totalEpisodes > 0, updated.watchedEpisodes >= updated.totalEpisodes {
            return
        }
        updated.watchedEpisodes += 1
        updated.lastWatched = Date()
        if updated.totalEpisodes > 0, updated.watchedEpisodes >= updated.totalEpisodes {
            updated.status = .completed
        } else if updated.status == .plan || updated.status == .paused || updated.status == .dropped {
            updated.status = .watching
        }
        entries[index] = updated
        saveEntries()
    }

    func toggleFavorite(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].favorite.toggle()
        saveEntries()
    }

    private func sortEntries() {
        entries.sort {
            let leftDate = $0.lastWatched ?? .distantPast
            let rightDate = $1.lastWatched ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    // MARK: - Credentials

    func saveTMDBKey(_ key: String) {
        tmdbApiKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func clearTMDBKey() {
        tmdbApiKey = ""
    }

    func connectStremio(authKey: String) {
        Keychain.save(authKey, account: Self.stremioAuthAccount)
        stremioConnected = true
    }

    func disconnectStremio() {
        Keychain.delete(account: Self.stremioAuthAccount)
        stremioConnected = false
        lastSyncMessage = "تم فصل حساب Stremio."
    }

    // MARK: - Stremio sync

    /// Fire-and-forget sync used on launch and when returning to foreground.
    func syncStremioIfConnected() {
        guard stremioConnected, !stremioSyncing else { return }
        Task { await syncStremio() }
    }

    /// Imports anime series from the Stremio library. Existing entries
    /// are updated in place; rating/favorite/notes are preserved and
    /// entries missing from Stremio are never deleted.
    func syncStremio() async {
        guard !stremioSyncing else { return }
        guard let authKey = Keychain.load(account: Self.stremioAuthAccount) else {
            stremioConnected = false
            lastSyncMessage = "اربط حساب Stremio من الإعدادات أولًا."
            return
        }

        stremioSyncing = true
        defer { stremioSyncing = false }

        do {
            let library = try await stremioService.fetchLibrary(authKey: authKey)
            var syncedCount = 0

            for item in library {
                guard item.type == "series", item.removed != true else { continue }
                if let entry = await makeEntry(from: item) {
                    addOrUpdate(entry)
                    syncedCount += 1
                }
            }

            lastSyncDate = Date()
            if let lastSyncDate {
                UserDefaults.standard.set(lastSyncDate.timeIntervalSince1970, forKey: Self.lastSyncDateKey)
            }
            lastSyncMessage = "تمت مزامنة \(syncedCount) أنمي من Stremio."
        } catch StremioError.reconnectNeeded {
            Keychain.delete(account: Self.stremioAuthAccount)
            stremioConnected = false
            lastSyncMessage = StremioError.reconnectNeeded.errorDescription
        } catch {
            lastSyncMessage = (error as? LocalizedError)?.errorDescription
                ?? "تعذّرت المزامنة مع Stremio."
        }
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }

    /// Builds an entry for one Stremio library item, or nil when the
    /// item is not anime. Metadata comes from TMDB when a key is saved,
    /// otherwise from Cinemeta / the library item itself.
    private func makeEntry(from item: StremioLibraryItem) async -> AnimeEntry? {
        let stremioId = item.id
        let isAnimeAddonId = stremioId.hasPrefix("kitsu:")
            || stremioId.hasPrefix("mal:")
            || stremioId.hasPrefix("anilist:")
        let imdbId: String? = stremioId.hasPrefix("tt")
            ? String(stremioId.split(separator: ":").first ?? "")
            : nil

        var cinemeta: CinemetaMeta?
        var tmdbShow: TMDBShow?
        var tmdbDetails: TMDBDetails?
        var isAnime = isAnimeAddonId

        if let imdbId, !imdbId.isEmpty {
            cinemeta = try? await stremioService.fetchCinemeta(imdbId: imdbId)
            if cinemeta?.isJapaneseAnimation == true {
                isAnime = true
            }
            if hasTMDBKey {
                tmdbShow = try? await tmdbService.findByIMDb(apiKey: tmdbApiKey, imdbId: imdbId)
                if let tmdbShow,
                   (tmdbShow.genreIds ?? []).contains(16),
                   tmdbShow.originalLanguage == "ja" {
                    isAnime = true
                }
            }
            guard isAnime else { return nil }

            if let tmdbShow, hasTMDBKey {
                tmdbDetails = try? await tmdbService.details(apiKey: tmdbApiKey, id: tmdbShow.id)
            }
        }

        // Anything that is neither an anime-addon id nor a confirmed
        // Japanese-animation IMDb series is skipped.
        guard isAnime else { return nil }

        let videos = cinemeta?.regularVideos ?? []
        let totalEpisodes = tmdbDetails?.numberOfEpisodes
            ?? (videos.isEmpty ? 0 : videos.count)
        let state = item.state
        var watched = StremioService.watchedCount(
            state: state,
            totalEpisodes: totalEpisodes,
            videos: videos
        )

        // Never let sync move progress backwards versus manual edits.
        let probe = AnimeEntry(
            tmdbId: tmdbShow?.id ?? tmdbDetails?.id,
            imdbId: imdbId,
            stremioId: stremioId,
            title: item.name ?? ""
        )
        if let existingIndex = index(matching: probe) {
            watched = max(watched, entries[existingIndex].watchedEpisodes)
            if totalEpisodes > 0 {
                watched = min(watched, totalEpisodes)
            }
        }

        let lastWatched = state?.lastWatchedDate
        let status: WatchStatus
        if state?.flaggedWatched == true || (totalEpisodes > 0 && watched >= totalEpisodes) {
            status = .completed
        } else if watched > 0 || lastWatched != nil {
            status = .watching
        } else {
            status = .plan
        }

        let title = Self.firstNonEmpty(
            tmdbDetails?.name, tmdbShow?.name, cinemeta?.name, item.name,
            tmdbDetails?.originalName, tmdbShow?.originalName
        ) ?? "بدون عنوان"
        let originalTitle = Self.firstNonEmpty(
            tmdbDetails?.originalName, tmdbShow?.originalName
        ) ?? ""
        let posterPath = Self.firstNonEmpty(
            tmdbDetails?.posterPath, tmdbShow?.posterPath, cinemeta?.poster, item.poster
        )
        let overview = Self.firstNonEmpty(
            tmdbDetails?.overview, tmdbShow?.overview, cinemeta?.description
        ) ?? ""
        var genres = TMDBService.genreNames(for: tmdbDetails?.genres)
        if genres.isEmpty {
            genres = TMDBService.genreNames(for: tmdbShow?.genreIds)
        }
        if genres.isEmpty {
            genres = cinemeta?.genres ?? []
        }

        return AnimeEntry(
            tmdbId: tmdbDetails?.id ?? tmdbShow?.id,
            imdbId: imdbId,
            stremioId: stremioId,
            title: title,
            originalTitle: originalTitle,
            posterPath: posterPath,
            overview: overview,
            totalEpisodes: totalEpisodes,
            watchedEpisodes: watched,
            status: status,
            genres: genres,
            lastWatched: lastWatched
        )
    }
}
