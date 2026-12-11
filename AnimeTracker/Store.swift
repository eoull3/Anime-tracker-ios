import Foundation

/// Optional built-in OAuth client ids. Empty for now: the user
/// creates their own AniList/MyAnimeList API app and pastes its
/// Client ID in Settings. If these are filled in a future build,
/// login works with one tap and the Client ID fields disappear
/// from Settings. Client ids are not secrets; never put a client
/// secret or token here.
enum EmbeddedClientIDs {
    static let anilist = ""
    static let myAnimeList = ""
}

/// App state: the local anime list, the per-episode watch history,
/// API credentials (Keychain), Stremio sync, AniList/MyAnimeList sync
/// and local notifications. Entries and events persist as JSON in
/// Documents; secrets live only in the Keychain.
@MainActor
final class Store: ObservableObject {
    @Published private(set) var entries: [AnimeEntry] = []
    @Published private(set) var watchEvents: [WatchEvent] = []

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

    @Published private(set) var anilistConnected: Bool = false
    @Published private(set) var anilistSyncing: Bool = false
    @Published private(set) var anilistLoggingIn: Bool = false
    @Published var anilistMessage: String?
    /// AniList OAuth client id. Not a secret; kept in UserDefaults.
    @Published var anilistClientId: String = "" {
        didSet { UserDefaults.standard.set(anilistClientId, forKey: Self.anilistClientIdKey) }
    }

    @Published private(set) var malConnected: Bool = false
    @Published private(set) var malSyncing: Bool = false
    @Published private(set) var malLoggingIn: Bool = false
    @Published var malMessage: String?
    /// MyAnimeList OAuth client id. Not a secret; kept in UserDefaults.
    @Published var malClientId: String = "" {
        didSet { UserDefaults.standard.set(malClientId, forKey: Self.malClientIdKey) }
    }

    @Published private(set) var notificationsAuthorized: Bool = false
    /// Last time a background refresh ran (nil if never).
    @Published private(set) var lastBackgroundRefreshDate: Date?

    /// The AniList client id actually used for login: the built-in
    /// one when present, otherwise the one saved in Settings.
    var effectiveAniListClientId: String {
        EmbeddedClientIDs.anilist.isEmpty ? anilistClientId : EmbeddedClientIDs.anilist
    }

    var hasEmbeddedAniListClientId: Bool { !EmbeddedClientIDs.anilist.isEmpty }

    var effectiveMALClientId: String {
        EmbeddedClientIDs.myAnimeList.isEmpty ? malClientId : EmbeddedClientIDs.myAnimeList
    }

    var hasEmbeddedMALClientId: Bool { !EmbeddedClientIDs.myAnimeList.isEmpty }

    private static let tmdbKeyAccount = "tmdbApiKey"
    private static let stremioAuthAccount = "stremioAuthKey"
    private static let anilistTokenAccount = "anilistAccessToken"
    private static let malTokenAccount = "malAccessToken"
    private static let malRefreshTokenAccount = "malRefreshToken"
    private static let malTokenExpiryAccount = "malTokenExpiry"
    private static let anilistClientIdKey = "anilistClientId"
    private static let malClientIdKey = "malClientId"
    private static let lastSyncDateKey = "lastStremioSyncDate"
    private static let lastBackgroundRefreshDateKey = "lastBackgroundRefreshDate"

    private let tmdbService = TMDBService()
    private let stremioService = StremioService()
    private let externalSyncService = ExternalSyncService()
    private let oauthService = OAuthService()

    init() {
        entries = Self.loadEntries()
        watchEvents = Self.loadWatchEvents()
        // didSet does not fire during initialization, so loading the
        // saved key here does not rewrite the Keychain.
        tmdbApiKey = Keychain.load(account: Self.tmdbKeyAccount) ?? ""
        stremioConnected = Keychain.load(account: Self.stremioAuthAccount) != nil
        anilistConnected = Keychain.load(account: Self.anilistTokenAccount) != nil
        malConnected = Keychain.load(account: Self.malTokenAccount) != nil
        anilistClientId = UserDefaults.standard.string(forKey: Self.anilistClientIdKey) ?? ""
        malClientId = UserDefaults.standard.string(forKey: Self.malClientIdKey) ?? ""
        let storedDate = UserDefaults.standard.double(forKey: Self.lastSyncDateKey)
        lastSyncDate = storedDate > 0 ? Date(timeIntervalSince1970: storedDate) : nil
        let storedBackgroundDate = UserDefaults.standard.double(forKey: Self.lastBackgroundRefreshDateKey)
        lastBackgroundRefreshDate = storedBackgroundDate > 0
            ? Date(timeIntervalSince1970: storedBackgroundDate) : nil
        Task { await refreshNotificationStatus() }
    }

    var hasTMDBKey: Bool {
        !tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Persistence

    private static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    private static var entriesFileURL: URL {
        documentsURL.appendingPathComponent("anime-list.json")
    }

    private static var watchEventsFileURL: URL {
        documentsURL.appendingPathComponent("watch-events.json")
    }

    private static func loadEntries() -> [AnimeEntry] {
        guard let data = try? Data(contentsOf: entriesFileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([AnimeEntry].self, from: data)) ?? []
    }

    private static func loadWatchEvents() -> [WatchEvent] {
        guard let data = try? Data(contentsOf: watchEventsFileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([WatchEvent].self, from: data)) ?? []
    }

    private func saveEntries() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: Self.entriesFileURL, options: [.atomic])
    }

    private func saveWatchEvents() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(watchEvents) else { return }
        try? data.write(to: Self.watchEventsFileURL, options: [.atomic])
    }

    // MARK: - Watch history

    /// Events for one entry, newest first.
    func events(for entry: AnimeEntry) -> [WatchEvent] {
        watchEvents
            .filter { $0.entryId == entry.id }
            .sorted { $0.date > $1.date }
    }

    /// Records one event per newly watched episode in (from, to].
    private func recordEvents(
        entryId: UUID,
        from oldCount: Int,
        to newCount: Int,
        date: Date,
        source: WatchSource,
        durationMinutes: Int?
    ) {
        guard newCount > oldCount else { return }
        for episode in (oldCount + 1)...newCount {
            // Avoid duplicates if the same progress is reported twice.
            let exists = watchEvents.contains {
                $0.entryId == entryId && $0.episode == episode
            }
            if !exists {
                watchEvents.append(WatchEvent(
                    entryId: entryId,
                    episode: episode,
                    date: date,
                    source: source,
                    durationMinutes: durationMinutes
                ))
            }
        }
        saveWatchEvents()
    }

    /// Drops history events above a corrected (lower) progress value.
    private func trimEvents(entryId: UUID, to count: Int) {
        let before = watchEvents.count
        watchEvents.removeAll { $0.entryId == entryId && $0.episode > count }
        if watchEvents.count != before {
            saveWatchEvents()
        }
    }

    // MARK: - Entry lookup

    func contains(tmdbId: Int) -> Bool {
        entries.contains { $0.tmdbId == tmdbId }
    }

    func entry(tmdbId: Int) -> AnimeEntry? {
        entries.first { $0.tmdbId == tmdbId }
    }

    func entry(id: UUID) -> AnimeEntry? {
        entries.first { $0.id == id }
    }

    private func index(matching candidate: AnimeEntry) -> Int? {
        if let tmdbId = candidate.tmdbId,
           let index = entries.firstIndex(where: { $0.tmdbId == tmdbId }) {
            return index
        }
        if let malId = candidate.malId,
           let index = entries.firstIndex(where: { $0.malId == malId }) {
            return index
        }
        if let anilistId = candidate.anilistId,
           let index = entries.firstIndex(where: { $0.anilistId == anilistId }) {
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

    // MARK: - Entry mutations

    /// Inserts a new entry or merges into the existing one (matched by
    /// TMDB / MAL / AniList / IMDb / Stremio id, then title). Rating,
    /// favorite, notes and the watch history are always preserved on
    /// merge; empty incoming fields never erase existing data and
    /// watched progress never goes backwards. Any progress increase is
    /// written to the watch history with the given source.
    @discardableResult
    func addOrUpdate(_ candidate: AnimeEntry, source: WatchSource = .manual) -> AnimeEntry {
        guard let index = index(matching: candidate) else {
            var inserted = candidate
            if inserted.totalEpisodes > 0 {
                inserted.watchedEpisodes = min(inserted.watchedEpisodes, inserted.totalEpisodes)
            }
            entries.append(inserted)
            sortEntries()
            saveEntries()
            recordEvents(
                entryId: inserted.id,
                from: 0,
                to: inserted.watchedEpisodes,
                date: inserted.lastWatched ?? Date(),
                source: source,
                durationMinutes: inserted.episodeRuntimeMinutes
            )
            return inserted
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
        merged.anilistId = candidate.anilistId ?? existing.anilistId
        merged.malId = candidate.malId ?? existing.malId
        merged.nextEpisodeNumber = candidate.nextEpisodeNumber ?? existing.nextEpisodeNumber
        merged.nextEpisodeAirDate = candidate.nextEpisodeAirDate ?? existing.nextEpisodeAirDate
        merged.lastEpisodeNumber = candidate.lastEpisodeNumber ?? existing.lastEpisodeNumber
        merged.lastEpisodeAirDate = candidate.lastEpisodeAirDate ?? existing.lastEpisodeAirDate
        merged.episodeRuntimeMinutes = candidate.episodeRuntimeMinutes ?? existing.episodeRuntimeMinutes
        merged.reminderSnoozedUntil = existing.reminderSnoozedUntil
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
        recordEvents(
            entryId: merged.id,
            from: existing.watchedEpisodes,
            to: merged.watchedEpisodes,
            date: candidate.lastWatched ?? Date(),
            source: source,
            durationMinutes: merged.episodeRuntimeMinutes
        )
        return merged
    }

    /// Saves edits from the detail screen. Progress changes made here
    /// are reflected in the watch history (new episodes recorded,
    /// events above a lowered progress removed).
    func update(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let oldCount = entries[index].watchedEpisodes
        var updated = entry
        updated.rating = min(10, max(0, updated.rating))
        updated.totalEpisodes = max(0, updated.totalEpisodes)
        updated.watchedEpisodes = max(0, updated.watchedEpisodes)
        if updated.totalEpisodes > 0 {
            updated.watchedEpisodes = min(updated.watchedEpisodes, updated.totalEpisodes)
        }
        entries[index] = updated
        saveEntries()
        if updated.watchedEpisodes > oldCount {
            recordEvents(
                entryId: updated.id,
                from: oldCount,
                to: updated.watchedEpisodes,
                date: Date(),
                source: .manual,
                durationMinutes: updated.episodeRuntimeMinutes
            )
        } else if updated.watchedEpisodes < oldCount {
            trimEvents(entryId: updated.id, to: updated.watchedEpisodes)
        }
        Task { await refreshNotifications() }
    }

    /// Sets progress directly (episode grid taps). Tapping episode N
    /// means "watched up to N"; tapping the current last watched
    /// episode again steps back by one.
    func setProgress(_ entry: AnimeEntry, to episode: Int) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entries[index]
        let oldCount = updated.watchedEpisodes
        var target = max(0, episode)
        if updated.totalEpisodes > 0 {
            target = min(target, updated.totalEpisodes)
        }
        updated.watchedEpisodes = target
        if target > oldCount {
            updated.lastWatched = Date()
            if updated.totalEpisodes > 0, target >= updated.totalEpisodes {
                updated.status = .completed
            } else if updated.status == .plan || updated.status == .paused || updated.status == .dropped {
                updated.status = .watching
            }
        } else if target < oldCount, updated.status == .completed {
            updated.status = .watching
        }
        entries[index] = updated
        saveEntries()
        if target > oldCount {
            recordEvents(
                entryId: updated.id,
                from: oldCount,
                to: target,
                date: Date(),
                source: .manual,
                durationMinutes: updated.episodeRuntimeMinutes
            )
        } else if target < oldCount {
            trimEvents(entryId: updated.id, to: target)
        }
        Task { await refreshNotifications() }
    }

    func delete(_ entry: AnimeEntry) {
        entries.removeAll { $0.id == entry.id }
        watchEvents.removeAll { $0.entryId == entry.id }
        saveEntries()
        saveWatchEvents()
        Task { await refreshNotifications() }
    }

    func delete(atOffsets offsets: IndexSet, in list: [AnimeEntry]) {
        let ids = offsets.map { list[$0].id }
        entries.removeAll { ids.contains($0.id) }
        watchEvents.removeAll { ids.contains($0.entryId) }
        saveEntries()
        saveWatchEvents()
        Task { await refreshNotifications() }
    }

    func incrementEpisode(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entries[index]
        if updated.totalEpisodes > 0, updated.watchedEpisodes >= updated.totalEpisodes {
            return
        }
        let oldCount = updated.watchedEpisodes
        updated.watchedEpisodes += 1
        updated.lastWatched = Date()
        updated.reminderSnoozedUntil = nil
        if updated.totalEpisodes > 0, updated.watchedEpisodes >= updated.totalEpisodes {
            updated.status = .completed
        } else if updated.status == .plan || updated.status == .paused || updated.status == .dropped {
            updated.status = .watching
        }
        entries[index] = updated
        saveEntries()
        recordEvents(
            entryId: updated.id,
            from: oldCount,
            to: updated.watchedEpisodes,
            date: Date(),
            source: .manual,
            durationMinutes: updated.episodeRuntimeMinutes
        )
        Task { await refreshNotifications() }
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

    // MARK: - Stale anime ("توقفت عنها من فترة")

    /// Watching entries with no activity for 14+ days, stalest first.
    var staleEntries: [AnimeEntry] {
        entries
            .filter { $0.isStale }
            .sorted {
                ($0.lastActivityDate ?? .distantPast) < ($1.lastActivityDate ?? .distantPast)
            }
    }

    func moveToPaused(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].status = .paused
        saveEntries()
        Task { await refreshNotifications() }
    }

    /// "لسى أتابعها": snoozes the stale reminder for another 14 days.
    func snoozeStaleReminder(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].reminderSnoozedUntil = Date()
        saveEntries()
        Task { await refreshNotifications() }
    }

    // MARK: - Match correction

    /// Points an entry at a different TMDB show chosen by the user,
    /// keeping progress, rating, favorite, notes and watch history.
    func correctMatch(entryId: UUID, show: TMDBShow, details: TMDBDetails?) async {
        guard let index = entries.firstIndex(where: { $0.id == entryId }) else { return }
        var updated = entries[index]
        updated.tmdbId = show.id
        updated.title = details?.displayTitle ?? show.displayTitle
        let original = details?.originalName ?? show.originalName ?? ""
        if !original.isEmpty { updated.originalTitle = original }
        if let poster = details?.posterPath ?? show.posterPath {
            updated.posterPath = poster
        }
        if let overview = details?.overview ?? show.overview, !overview.isEmpty {
            updated.overview = overview
        }
        if let total = details?.numberOfEpisodes, total > 0 {
            updated.totalEpisodes = total
            updated.watchedEpisodes = min(updated.watchedEpisodes, total)
        }
        var genres = TMDBService.genreNames(for: details?.genres)
        if genres.isEmpty {
            genres = TMDBService.genreNames(for: show.genreIds)
        }
        if !genres.isEmpty { updated.genres = genres }
        if let details {
            applyEpisodeInfo(details, to: &updated)
        }
        entries[index] = updated
        saveEntries()
        await refreshNotifications()
    }

    // MARK: - Next episode info

    private func applyEpisodeInfo(_ details: TMDBDetails, to entry: inout AnimeEntry) {
        if let next = details.nextEpisodeToAir {
            entry.nextEpisodeNumber = next.episodeNumber
            entry.nextEpisodeAirDate = next.airDateValue
        } else {
            entry.nextEpisodeNumber = nil
            entry.nextEpisodeAirDate = nil
        }
        if let last = details.lastEpisodeToAir {
            entry.lastEpisodeNumber = last.episodeNumber
            entry.lastEpisodeAirDate = last.airDateValue
        }
        if let runtime = details.episodeRunTime?.first, runtime > 0 {
            entry.episodeRuntimeMinutes = runtime
        }
        if let total = details.numberOfEpisodes, total > 0, entry.totalEpisodes == 0 {
            entry.totalEpisodes = total
        }
    }

    /// Refreshes next/last episode air dates from TMDB for entries
    /// being watched or planned, then reschedules notifications.
    func refreshNextEpisodeInfo() async {
        guard hasTMDBKey else {
            await refreshNotifications()
            return
        }
        var changed = false
        for index in entries.indices {
            let entry = entries[index]
            guard entry.status == .watching || entry.status == .plan,
                  let tmdbId = entry.tmdbId else { continue }
            guard let details = try? await tmdbService.details(apiKey: tmdbApiKey, id: tmdbId)
            else { continue }
            var updated = entries[index]
            applyEpisodeInfo(details, to: &updated)
            if updated != entries[index] {
                entries[index] = updated
                changed = true
            }
        }
        if changed {
            saveEntries()
        }
        await refreshNotifications()
    }

    // MARK: - Notifications

    func refreshNotificationStatus() async {
        notificationsAuthorized = await NotificationService.isAuthorized()
    }

    func requestNotificationPermission() async {
        notificationsAuthorized = await NotificationService.requestAuthorization()
        if notificationsAuthorized {
            await refreshNotifications()
        }
    }

    func refreshNotifications() async {
        await NotificationService.refresh(entries: entries)
    }

    // MARK: - Export

    /// JSON of the whole list, for sharing with friends.
    func exportData() -> Data? {
        let export = SharedListExport(version: 1, exportedAt: Date(), entries: entries)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(export)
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

    func saveAniListToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            Keychain.delete(account: Self.anilistTokenAccount)
            anilistConnected = false
        } else {
            Keychain.save(trimmed, account: Self.anilistTokenAccount)
            anilistConnected = true
        }
    }

    func disconnectAniList() {
        Keychain.delete(account: Self.anilistTokenAccount)
        anilistConnected = false
        anilistMessage = "تم فصل حساب AniList."
    }

    /// In-app AniList login (implicit grant through the anitr://
    /// scheme). The token lands in the Keychain; no password or
    /// manual token pasting involved.
    func loginAniList() async {
        guard !anilistLoggingIn else { return }
        anilistClientId = anilistClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !effectiveAniListClientId.isEmpty else {
            anilistMessage = "أدخل Client ID الخاص بـ AniList أولًا."
            return
        }
        anilistLoggingIn = true
        anilistMessage = "جارٍ تسجيل الدخول إلى AniList…"
        defer { anilistLoggingIn = false }
        do {
            let token = try await oauthService.loginAniList(clientId: effectiveAniListClientId)
            saveAniListToken(token)
            anilistMessage = "تم تسجيل الدخول إلى AniList بنجاح. اضغط مزامنة لرفع قائمتك."
        } catch let error as OAuthError {
            anilistMessage = error.errorDescription
        } catch {
            anilistMessage = "تعذّر تسجيل الدخول إلى AniList. حاول مرة أخرى."
        }
    }

    func saveMALToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        // A manually pasted token has no refresh token or known
        // expiry, so drop any left over from an OAuth login.
        Keychain.delete(account: Self.malRefreshTokenAccount)
        Keychain.delete(account: Self.malTokenExpiryAccount)
        if trimmed.isEmpty {
            Keychain.delete(account: Self.malTokenAccount)
            malConnected = false
        } else {
            Keychain.save(trimmed, account: Self.malTokenAccount)
            malConnected = true
        }
    }

    private func saveMALTokens(_ tokens: MALTokens) {
        Keychain.save(tokens.accessToken, account: Self.malTokenAccount)
        if let refreshToken = tokens.refreshToken, !refreshToken.isEmpty {
            Keychain.save(refreshToken, account: Self.malRefreshTokenAccount)
        } else {
            Keychain.delete(account: Self.malRefreshTokenAccount)
        }
        if let expiresAt = tokens.expiresAt {
            Keychain.save(String(expiresAt.timeIntervalSince1970), account: Self.malTokenExpiryAccount)
        } else {
            Keychain.delete(account: Self.malTokenExpiryAccount)
        }
        malConnected = true
    }

    func disconnectMAL() {
        Keychain.delete(account: Self.malTokenAccount)
        Keychain.delete(account: Self.malRefreshTokenAccount)
        Keychain.delete(account: Self.malTokenExpiryAccount)
        malConnected = false
        malMessage = "تم فصل حساب MyAnimeList."
    }

    /// In-app MyAnimeList login (authorization code + plain PKCE,
    /// no client secret). Access/refresh tokens and expiry land in
    /// the Keychain and are refreshed automatically before sync.
    func loginMyAnimeList() async {
        guard !malLoggingIn else { return }
        malClientId = malClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !effectiveMALClientId.isEmpty else {
            malMessage = "أدخل Client ID الخاص بـ MyAnimeList أولًا."
            return
        }
        malLoggingIn = true
        malMessage = "جارٍ تسجيل الدخول إلى MyAnimeList…"
        defer { malLoggingIn = false }
        do {
            let tokens = try await oauthService.loginMyAnimeList(clientId: effectiveMALClientId)
            saveMALTokens(tokens)
            malMessage = "تم تسجيل الدخول إلى MyAnimeList بنجاح. اضغط مزامنة لرفع قائمتك."
        } catch let error as OAuthError {
            malMessage = error.errorDescription
        } catch {
            malMessage = "تعذّر تسجيل الدخول إلى MyAnimeList. حاول مرة أخرى."
        }
    }

    /// Returns a usable MAL access token, refreshing it first when
    /// it has expired or is about to. Sets `malMessage` and returns
    /// nil when the user needs to log in again.
    private func freshMALToken() async -> String? {
        guard let token = Keychain.load(account: Self.malTokenAccount) else {
            malConnected = false
            malMessage = "سجّل الدخول إلى MyAnimeList أولًا."
            return nil
        }
        let expiry = Double(Keychain.load(account: Self.malTokenExpiryAccount) ?? "") ?? 0
        // Unknown expiry (manually pasted token): use it as-is.
        guard expiry > 0, expiry <= Date().addingTimeInterval(300).timeIntervalSince1970 else {
            return token
        }
        guard let refreshToken = Keychain.load(account: Self.malRefreshTokenAccount),
              !effectiveMALClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            malMessage = "انتهت جلسة MyAnimeList. سجّل الدخول من جديد."
            return nil
        }
        do {
            let tokens = try await oauthService.refreshMyAnimeList(
                clientId: effectiveMALClientId,
                refreshToken: refreshToken
            )
            // MAL may rotate the refresh token; keep the old one if
            // the response did not include a new one.
            saveMALTokens(MALTokens(
                accessToken: tokens.accessToken,
                refreshToken: tokens.refreshToken ?? refreshToken,
                expiresAt: tokens.expiresAt
            ))
            return tokens.accessToken
        } catch {
            malMessage = "انتهت جلسة MyAnimeList وتعذّر تجديدها. سجّل الدخول من جديد."
            return nil
        }
    }

    // MARK: - AniList / MyAnimeList sync

    /// Pushes progress, status and rating for the whole list to
    /// AniList. Newly found AniList ids are stored on the entries.
    func syncAniList() async {
        guard !anilistSyncing else { return }
        guard let token = Keychain.load(account: Self.anilistTokenAccount) else {
            anilistConnected = false
            anilistMessage = "سجّل الدخول إلى AniList أولًا."
            return
        }
        anilistSyncing = true
        defer { anilistSyncing = false }

        let outcome = await externalSyncService.syncAniList(token: token, entries: entries)
        applyExternalIds(outcome)
        await refreshNotifications()
        anilistMessage = Self.externalMessage(service: "AniList", outcome: outcome)
    }

    /// Pushes progress, status and rating for the whole list to
    /// MyAnimeList. Newly found MAL ids are stored on the entries.
    func syncMyAnimeList() async {
        guard !malSyncing else { return }
        guard let token = await freshMALToken() else { return }
        malSyncing = true
        defer { malSyncing = false }

        let outcome = await externalSyncService.syncMyAnimeList(token: token, entries: entries)
        applyExternalIds(outcome)
        await refreshNotifications()
        malMessage = Self.externalMessage(service: "MyAnimeList", outcome: outcome)
    }

    private func applyExternalIds(_ outcome: ExternalSyncOutcome) {
        var changed = false
        for index in entries.indices {
            if let anilistId = outcome.anilistIds[entries[index].id],
               entries[index].anilistId != anilistId {
                entries[index].anilistId = anilistId
                changed = true
            }
            if let malId = outcome.malIds[entries[index].id],
               entries[index].malId != malId {
                entries[index].malId = malId
                changed = true
            }
        }
        if changed {
            saveEntries()
        }
    }

    private static func externalMessage(service: String, outcome: ExternalSyncOutcome) -> String {
        var message = "تمت مزامنة \(outcome.updated) أنمي مع \(service)."
        if !outcome.failures.isEmpty {
            message += " تعذّرت مزامنة: " + outcome.failures.joined(separator: "، ") + "."
        }
        return message
    }

    // MARK: - Background refresh

    /// Work performed by the BGAppRefreshTask: Stremio sync when
    /// linked (which also refreshes TMDB air dates), otherwise just
    /// TMDB air dates, then a full notification reschedule (which
    /// also resets the day-6 signing reminder). Returns false only
    /// when the system expired the task mid-run.
    func performBackgroundRefresh() async -> Bool {
        if stremioConnected {
            await syncStremio()
        } else {
            await refreshNextEpisodeInfo()
        }
        if Task.isCancelled { return false }
        await refreshNotifications()
        if Task.isCancelled { return false }
        lastBackgroundRefreshDate = Date()
        if let lastBackgroundRefreshDate {
            UserDefaults.standard.set(
                lastBackgroundRefreshDate.timeIntervalSince1970,
                forKey: Self.lastBackgroundRefreshDateKey
            )
        }
        return true
    }

    // MARK: - Stremio sync

    /// Fire-and-forget sync used on launch and when returning to foreground.
    func syncStremioIfConnected() {
        guard stremioConnected, !stremioSyncing else { return }
        Task { await syncStremio() }
    }

    /// Imports anime series from the Stremio library. Existing entries
    /// are updated in place; rating/favorite/notes are preserved and
    /// entries missing from Stremio are never deleted. Progress uses
    /// the smart 85% rule (see StremioService.watchedCount) and never
    /// moves backwards; increases land in the watch history.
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
                    addOrUpdate(entry, source: .stremio)
                    syncedCount += 1
                }
            }

            lastSyncDate = Date()
            if let lastSyncDate {
                UserDefaults.standard.set(lastSyncDate.timeIntervalSince1970, forKey: Self.lastSyncDateKey)
            }
            lastSyncMessage = "تمت مزامنة \(syncedCount) أنمي من Stremio."
            await refreshNextEpisodeInfo()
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

        // Anime-addon ids carry the external id directly.
        var malId: Int?
        var anilistId: Int?
        if stremioId.hasPrefix("mal:") {
            malId = Int(stremioId.dropFirst("mal:".count).split(separator: ":").first ?? "")
        }
        if stremioId.hasPrefix("anilist:") {
            anilistId = Int(stremioId.dropFirst("anilist:".count).split(separator: ":").first ?? "")
        }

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

        var entry = AnimeEntry(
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
        entry.anilistId = anilistId
        entry.malId = malId
        if let tmdbDetails {
            applyEpisodeInfo(tmdbDetails, to: &entry)
        }
        return entry
    }
}
