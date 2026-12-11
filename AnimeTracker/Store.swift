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
    /// Stremio items that could not be matched/imported, with the
    /// reason. Shown in Settings; never skipped silently.
    @Published private(set) var unmatchedItems: [UnmatchedStremioItem] = []
    /// Arabic message describing a data recovery, when one happened
    /// while loading (corrupt file quarantined / backup restored).
    @Published var dataRecoveryMessage: String?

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
    private var refreshingNextEpisodeInfo = false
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
    /// Days before the «نسيت أنمي؟» reminder (0 = off, 7/14/30).
    @Published var staleReminderDays: Int = 14 {
        didSet {
            UserDefaults.standard.set(staleReminderDays, forKey: Self.staleReminderDaysKey)
            Task { await refreshNotifications() }
        }
    }
    /// Playback percent (50...100, default 85) at which the current
    /// Stremio episode counts as watched. Passed to
    /// `StremioService.watchedEpisodeSet` and included in the sync
    /// fingerprint, so changing it reprocesses items next sync.
    @Published var watchThresholdPercent: Int = 85 {
        didSet {
            let clamped = min(100, max(50, watchThresholdPercent))
            if clamped != watchThresholdPercent {
                watchThresholdPercent = clamped
            }
            UserDefaults.standard.set(clamped, forKey: Self.watchThresholdPercentKey)
        }
    }
    /// Local hour (0...23, default 20) for new-episode and
    /// «نسيت أنمي؟» notifications.
    @Published var notificationHour: Int = 20 {
        didSet {
            let clamped = min(23, max(0, notificationHour))
            if clamped != notificationHour {
                notificationHour = clamped
            }
            UserDefaults.standard.set(clamped, forKey: Self.notificationHourKey)
            Task { await refreshNotifications() }
        }
    }
    /// Immediate «سجّلنا حلقة» alert (with «تراجع») when Stremio
    /// sync records a genuinely new episode. Default on.
    @Published var trackedEpisodeNotificationsEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(
                trackedEpisodeNotificationsEnabled,
                forKey: Self.trackedEpisodeNotificationsEnabledKey
            )
        }
    }
    /// `watchThresholdPercent` as a 0.5...1.0 fraction.
    var watchThresholdFraction: Double {
        Double(min(100, max(50, watchThresholdPercent))) / 100.0
    }
    /// "system" / "light" / "dark".
    @Published var appearanceMode: String = "system" {
        didSet { UserDefaults.standard.set(appearanceMode, forKey: Self.appearanceModeKey) }
    }
    /// "rtl" (Arabic default) / "ltr".
    @Published var interfaceDirection: String = "rtl" {
        didSet { UserDefaults.standard.set(interfaceDirection, forKey: Self.interfaceDirectionKey) }
    }
    /// Last imported friend list, restored on open.
    @Published private(set) var savedFriendList: SharedListExport?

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
    private static let staleReminderDaysKey = "staleReminderDays"
    private static let watchThresholdPercentKey = "watchThresholdPercent"
    private static let notificationHourKey = "notificationHour"
    private static let trackedEpisodeNotificationsEnabledKey = "trackedEpisodeNotificationsEnabled"
    private static let appearanceModeKey = "appearanceMode"
    private static let interfaceDirectionKey = "interfaceDirection"

    private let tmdbService = TMDBService()
    private let stremioService = StremioService()
    private let externalSyncService = ExternalSyncService()
    private let oauthService = OAuthService()

    init() {
        let loadedEntries = Self.loadSafely([AnimeEntry].self, from: Self.entriesFileURL, label: "قائمتك")
        entries = loadedEntries.values
        let loadedEvents = Self.loadSafely([WatchEvent].self, from: Self.watchEventsFileURL, label: "سجل المشاهدة")
        watchEvents = loadedEvents.values
        let loadedUnmatched = Self.loadSafely(
            [UnmatchedStremioItem].self, from: Self.unmatchedFileURL, label: "العناصر غير المطابقة")
        unmatchedItems = loadedUnmatched.values
        let recoveryMessages = [loadedEntries.message, loadedEvents.message, loadedUnmatched.message]
            .compactMap { $0 }
        dataRecoveryMessage = recoveryMessages.isEmpty ? nil : recoveryMessages.joined(separator: "\n")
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
        if UserDefaults.standard.object(forKey: Self.staleReminderDaysKey) != nil {
            staleReminderDays = UserDefaults.standard.integer(forKey: Self.staleReminderDaysKey)
        }
        if UserDefaults.standard.object(forKey: Self.watchThresholdPercentKey) != nil {
            watchThresholdPercent = min(100, max(50,
                UserDefaults.standard.integer(forKey: Self.watchThresholdPercentKey)))
        }
        if UserDefaults.standard.object(forKey: Self.notificationHourKey) != nil {
            notificationHour = min(23, max(0,
                UserDefaults.standard.integer(forKey: Self.notificationHourKey)))
        }
        if UserDefaults.standard.object(forKey: Self.trackedEpisodeNotificationsEnabledKey) != nil {
            trackedEpisodeNotificationsEnabled = UserDefaults.standard.bool(
                forKey: Self.trackedEpisodeNotificationsEnabledKey)
        }
        appearanceMode = UserDefaults.standard.string(forKey: Self.appearanceModeKey) ?? "system"
        interfaceDirection = UserDefaults.standard.string(forKey: Self.interfaceDirectionKey) ?? "rtl"
        savedFriendList = Self.loadFriendList()
        // Tracked-episode «تراجع» action (Anitr 2.4): register the
        // category/delegate and route undo taps back into the store.
        NotificationService.registerCategoriesAndDelegate()
        NotificationService.onUndoTracked = { [weak self] entryId, episode in
            Task { @MainActor in
                self?.undoTrackedEpisode(entryId: entryId, episode: episode)
            }
        }
        updateWidgetSummary()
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

    private static var unmatchedFileURL: URL {
        documentsURL.appendingPathComponent("unmatched-stremio.json")
    }

    private static var friendListFileURL: URL {
        documentsURL.appendingPathComponent("friend-list.json")
    }

    private static func loadFriendList() -> SharedListExport? {
        guard let data = try? Data(contentsOf: friendListFileURL) else { return nil }
        return try? makeDecoder().decode(SharedListExport.self, from: data)
    }

    /// Persists the last imported friend list (name + date +
    /// entries) so comparison survives closing the app.
    func saveFriendList(_ export: SharedListExport) {
        savedFriendList = export
        if let data = try? Self.makeEncoder().encode(export) {
            Self.rotateBackups(for: Self.friendListFileURL, newData: data)
            try? data.write(to: Self.friendListFileURL, options: [.atomic])
        }
    }

    func clearFriendList() {
        savedFriendList = nil
        try? FileManager.default.removeItem(at: Self.friendListFileURL)
    }

    private static func backupURL(for url: URL, slot: Int) -> URL {
        url.deletingPathExtension()
            .appendingPathExtension("backup-\(slot).json")
    }

    /// Result of a safe load: recovered values plus an Arabic
    /// explanation when anything unusual happened.
    private struct LoadResult<T> {
        var values: [T]
        var message: String?
    }

    /// Lossy array decoding: valid elements survive even when a few
    /// elements are corrupt; the skipped count is reported.
    private struct LossyArray<T: Decodable>: Decodable {
        var values: [T] = []
        var skipped: Int = 0

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            while !container.isAtEnd {
                if let value = try? container.decode(T.self) {
                    values.append(value)
                } else {
                    skipped += 1
                    // Consume the broken element so decoding can continue.
                    _ = try? container.decode(AnyDecodablePlaceholder.self)
                }
            }
        }
    }

    private struct AnyDecodablePlaceholder: Decodable {
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() { return }
            if (try? container.decode(Bool.self)) != nil { return }
            if (try? container.decode(Double.self)) != nil { return }
            if (try? container.decode(String.self)) != nil { return }
            if (try? container.decode([AnyDecodablePlaceholder].self)) != nil { return }
            _ = try? container.decode([String: AnyDecodablePlaceholder].self)
        }
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    /// Loads a JSON array file without ever turning a decode
    /// failure into an empty, overwritable list:
    /// 1. Normal decode.
    /// 2. Lossy decode (keep valid elements, count skipped).
    /// 3. Quarantine the corrupt file with a timestamped name and
    ///    restore the newest valid rotating backup.
    /// A missing file is a fresh install: empty, no message.
    private static func loadSafely<T: Codable>(
        _ type: [T].Type,
        from url: URL,
        label: String
    ) -> LoadResult<T> {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return LoadResult(values: [], message: nil)
        }
        let decoder = makeDecoder()
        if let values = try? decoder.decode([T].self, from: data) {
            return LoadResult(values: values, message: nil)
        }
        if let lossy = try? decoder.decode(LossyArray<T>.self, from: data),
           !lossy.values.isEmpty {
            quarantine(url)
            writeAtomically(lossy.values, to: url)
            return LoadResult(
                values: lossy.values,
                message: "وجدنا \(lossy.skipped) عنصرًا تالفًا في \(label) وتجاوزناه، وبقية بياناتك سليمة. حُفظ الملف الأصلي جانبًا للمراجعة."
            )
        }
        quarantine(url)
        for slot in 1...3 {
            let backup = backupURL(for: url, slot: slot)
            guard let backupData = try? Data(contentsOf: backup),
                  let values = try? decoder.decode([T].self, from: backupData)
            else {
                continue
            }
            writeAtomically(values, to: url)
            return LoadResult(
                values: values,
                message: "تعذّرت قراءة ملف \(label)، فاسترجعنا أحدث نسخة احتياطية سليمة (\(values.count) عنصر). الملف التالف محفوظ جانبًا ولم يُحذف."
            )
        }
        return LoadResult(
            values: [],
            message: "تعذّرت قراءة ملف \(label) ولم نجد نسخة احتياطية سليمة. الملف التالف محفوظ جانبًا باسم مؤرخ ولم يُكتب فوقه."
        )
    }

    private static func quarantine(_ url: URL) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let destination = url.deletingPathExtension()
            .appendingPathExtension("corrupt-\(stamp).json")
        try? FileManager.default.moveItem(at: url, to: destination)
    }

    @discardableResult
    private static func writeAtomically<T: Encodable>(_ values: [T], to url: URL) -> Bool {
        guard let data = try? makeEncoder().encode(values) else { return false }
        do {
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    /// Rotates backups (current -> backup-1 -> backup-2 -> backup-3)
    /// when the on-disk content is about to change.
    private static func rotateBackups(for url: URL, newData: Data) {
        guard let existing = try? Data(contentsOf: url),
              !existing.isEmpty,
              existing != newData
        else {
            return
        }
        let fileManager = FileManager.default
        for slot in stride(from: 3, through: 2, by: -1) {
            let source = backupURL(for: url, slot: slot - 1)
            let destination = backupURL(for: url, slot: slot)
            if fileManager.fileExists(atPath: source.path) {
                try? fileManager.removeItem(at: destination)
                try? fileManager.copyItem(at: source, to: destination)
            }
        }
        let first = backupURL(for: url, slot: 1)
        try? fileManager.removeItem(at: first)
        try? existing.write(to: first, options: [.atomic])
    }

    /// Saves with rotating backups and an empty-overwrite guard: an
    /// empty list never replaces existing non-empty data unless the
    /// caller explicitly allows it (user deleted everything).
    private func saveSafely<T: Codable>(_ values: [T], to url: URL, allowEmpty: Bool) {
        guard let data = try? Self.makeEncoder().encode(values) else { return }
        if values.isEmpty, !allowEmpty,
           let existing = try? Data(contentsOf: url), !existing.isEmpty,
           let decoded = try? Self.makeDecoder().decode([T].self, from: existing),
           !decoded.isEmpty {
            dataRecoveryMessage = "منعنا حفظ قائمة فارغة فوق بيانات موجودة حمايةً لقائمتك. إذا كنت تريد حذف كل شيء فعلًا، احذف العناصر بنفسك من القائمة."
            return
        }
        Self.rotateBackups(for: url, newData: data)
        try? data.write(to: url, options: [.atomic])
    }

    private func saveEntries(allowEmpty: Bool = false) {
        saveSafely(entries, to: Self.entriesFileURL, allowEmpty: allowEmpty)
        updateWidgetSummary()
    }

    private func saveWatchEvents(allowEmpty: Bool = false) {
        saveSafely(watchEvents, to: Self.watchEventsFileURL, allowEmpty: allowEmpty)
    }

    private func saveUnmatchedItems(allowEmpty: Bool = false) {
        saveSafely(unmatchedItems, to: Self.unmatchedFileURL, allowEmpty: allowEmpty)
    }

    // MARK: - Watch history

    /// Events for one entry, newest first.
    func events(for entry: AnimeEntry) -> [WatchEvent] {
        watchEvents
            .filter { $0.entryId == entry.id }
            .sorted { $0.date > $1.date }
    }

    /// Records one event per newly watched episode in `episodes`,
    /// skipping episodes that already have an event (no duplicates
    /// when the same progress is reported twice).
    private func recordEvents(
        entryId: UUID,
        episodes: Set<Int>,
        date: Date,
        source: WatchSource,
        durationMinutes: Int?,
        isHistorical: Bool = false
    ) {
        guard !episodes.isEmpty else { return }
        var added = false
        for episode in episodes.sorted() where episode > 0 {
            let exists = watchEvents.contains {
                $0.entryId == entryId && $0.episode == episode
            }
            if !exists {
                watchEvents.append(WatchEvent(
                    entryId: entryId,
                    episode: episode,
                    date: date,
                    source: source,
                    durationMinutes: durationMinutes,
                    isHistorical: isHistorical ? true : nil
                ))
                added = true
            }
        }
        if added {
            saveWatchEvents()
        }
    }

    /// Compatibility wrapper: events for (from, to].
    private func recordEvents(
        entryId: UUID,
        from oldCount: Int,
        to newCount: Int,
        date: Date,
        source: WatchSource,
        durationMinutes: Int?
    ) {
        guard newCount > oldCount else { return }
        recordEvents(
            entryId: entryId,
            episodes: Set((oldCount + 1)...newCount),
            date: date,
            source: source,
            durationMinutes: durationMinutes
        )
    }

    /// Removes history events for episodes no longer watched.
    private func removeEvents(entryId: UUID, episodes: Set<Int>) {
        guard !episodes.isEmpty else { return }
        let before = watchEvents.count
        watchEvents.removeAll { $0.entryId == entryId && episodes.contains($0.episode) }
        if watchEvents.count != before {
            saveWatchEvents(allowEmpty: true)
        }
    }

    /// Drops history events above a corrected (lower) progress value.
    private func trimEvents(entryId: UUID, to count: Int) {
        let before = watchEvents.count
        watchEvents.removeAll { $0.entryId == entryId && $0.episode > count }
        if watchEvents.count != before {
            saveWatchEvents(allowEmpty: true)
        }
    }

    /// Reconciles history with an exact watched-set change:
    /// events added for newly watched, removed for unwatched.
    private func reconcileEvents(
        entryId: UUID,
        oldSet: Set<Int>,
        newSet: Set<Int>,
        date: Date,
        source: WatchSource,
        durationMinutes: Int?
    ) {
        recordEvents(
            entryId: entryId,
            episodes: newSet.subtracting(oldSet),
            date: date,
            source: source,
            durationMinutes: durationMinutes
        )
        removeEvents(entryId: entryId, episodes: oldSet.subtracting(newSet))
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

    /// Entries not hidden from tracking. Most UI lists, stats and
    /// syncs should use this instead of `entries`.
    var visibleEntries: [AnimeEntry] {
        entries.filter { !$0.isHiddenFromTracking }
    }

    /// Entries the user hid from tracking (for a «المخفية» section).
    var hiddenEntries: [AnimeEntry] {
        entries.filter { $0.isHiddenFromTracking }
    }

    /// Hides/unhides an entry from tracking. Hidden entries keep
    /// their progress untouched and are excluded from stale
    /// reminders, notifications, automatic Stremio/AniList/MAL
    /// sync, next-episode refresh and the widget summary. While
    /// hidden, Stremio sync only advances the baseline/fingerprint,
    /// so unhiding never makes progress jump by the episodes
    /// watched in the meantime (they stay unrecorded until a
    /// genuinely new episode appears after unhiding).
    func setHidden(_ entry: AnimeEntry, hidden: Bool) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].hiddenFromTracking = hidden ? true : nil
        saveEntries()
        Task { await refreshNotifications() }
    }

    /// «تراجع» from a tracked-episode notification: removes the
    /// episode from the watched set and the history, then
    /// reschedules notifications. The Stremio baseline is left
    /// as-is, so re-syncing the same Stremio state will not
    /// re-add (or re-notify) the episode.
    func undoTrackedEpisode(entryId: UUID, episode: Int) {
        guard episode > 0,
              let index = entries.firstIndex(where: { $0.id == entryId })
        else { return }
        var updated = entries[index]
        var newSet = updated.watchedSet
        guard newSet.contains(episode) else { return }
        newSet.remove(episode)
        updated.setWatchedSet(newSet)
        if updated.status == .completed {
            updated.status = newSet.isEmpty ? .plan : .watching
        }
        removeEvents(entryId: entryId, episodes: [episode])
        if newSet.isEmpty {
            updated.lastWatched = nil
        } else if let latest = watchEvents
            .filter({ $0.entryId == entryId })
            .map(\.date)
            .max() {
            updated.lastWatched = latest
        }
        entries[index] = updated
        saveEntries()
        Task { await refreshNotifications() }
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
    /// TMDB / MAL / AniList / IMDb / Stremio id, then title).
    ///
    /// Merge rules (Anitr 2.3):
    /// - Rating, favorite, notes and watch history are preserved.
    /// - A manually set status (`statusManuallySet`) is never
    ///   overwritten by sync/import, except genuine completion:
    ///   every known episode watched moves it to `.completed`.
    /// - Stremio candidates carry `lastSyncedStremioEpisodeNumbers`
    ///   as the remote set. Only episodes new relative to the
    ///   previously synced baseline are added, so a manual
    ///   correction 8 -> {1,2,3} survives re-syncing Stremio {1...8}
    ///   (no change, no new events), and a later Stremio {1...9}
    ///   adds only episode 9 -> {1,2,3,9}.
    /// - Manual/import candidates (Discover, Friends) never lower
    ///   or raise existing progress and never change its status.
    @discardableResult
    func addOrUpdate(
        _ candidate: AnimeEntry,
        source: WatchSource = .manual,
        historicalImport: Bool = false
    ) -> AnimeEntry {
        guard let index = index(matching: candidate) else {
            var inserted = candidate
            inserted.normalizeProgress()
            entries.append(inserted)
            sortEntries()
            saveEntries()
            // First import of existing progress is historical: it
            // must not inflate this week's stats or the streak.
            let historical = historicalImport || source == .stremio
            recordEvents(
                entryId: inserted.id,
                episodes: inserted.watchedSet,
                date: inserted.lastWatched ?? Date(),
                source: historical ? .imported : source,
                durationMinutes: inserted.episodeRuntimeMinutes,
                isHistorical: historical
            )
            return inserted
        }

        let existing = entries[index]
        if source == .stremio, existing.isHiddenFromTracking {
            // Hidden from tracking: automatic Stremio sync must not
            // touch progress/status/history. Only the baseline and
            // fingerprint advance, so unhiding later does not make
            // progress jump by episodes watched while hidden.
            var updated = existing
            updated.lastSyncedStremioEpisodeNumbers =
                candidate.lastSyncedStremioEpisodeNumbers
                ?? existing.lastSyncedStremioEpisodeNumbers
            updated.lastStremioFingerprint =
                candidate.lastStremioFingerprint ?? existing.lastStremioFingerprint
            if updated != existing {
                entries[index] = updated
                saveEntries()
            }
            return updated
        }

        var merged = candidate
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
        merged.seasons = candidate.seasons ?? existing.seasons
        merged.externalSeasonMappings = existing.externalSeasonMappings
        merged.mediaKind = candidate.mediaKind ?? existing.mediaKind
        merged.firstAirYear = candidate.firstAirYear ?? existing.firstAirYear
        merged.englishTitle = candidate.englishTitle ?? existing.englishTitle
        merged.statusManuallySet = existing.statusManuallySet
        merged.matchManuallyCorrected = existing.matchManuallyCorrected
        merged.lastAniListUploadFingerprint = existing.lastAniListUploadFingerprint
        merged.lastMALUploadFingerprint = existing.lastMALUploadFingerprint
        merged.hiddenFromTracking = existing.hiddenFromTracking
        merged.upcomingEpisodes = candidate.upcomingEpisodes ?? existing.upcomingEpisodes
        if existing.matchManuallyCorrected == true {
            // User corrected this match by hand: sync updates
            // progress only, never identity metadata.
            merged.tmdbId = existing.tmdbId
            merged.title = existing.title
            merged.originalTitle = existing.originalTitle
            merged.posterPath = existing.posterPath
            merged.overview = existing.overview
            merged.genres = existing.genres
            merged.seasons = existing.seasons
            merged.firstAirYear = existing.firstAirYear
            merged.englishTitle = existing.englishTitle
            if existing.totalEpisodes > 0 {
                merged.totalEpisodes = existing.totalEpisodes
            }
        }
        if merged.originalTitle.isEmpty { merged.originalTitle = existing.originalTitle }
        if merged.posterPath == nil { merged.posterPath = existing.posterPath }
        if merged.overview.isEmpty { merged.overview = existing.overview }
        if merged.totalEpisodes == 0 { merged.totalEpisodes = existing.totalEpisodes }
        if merged.genres.isEmpty { merged.genres = existing.genres }
        if merged.lastWatched == nil { merged.lastWatched = existing.lastWatched }

        let oldSet = existing.watchedSet
        var newSet = oldSet
        if source == .stremio {
            let remoteSet = Set(candidate.lastSyncedStremioEpisodeNumbers ?? [])
            if let baseline = existing.lastSyncedStremioEpisodeNumbers {
                // Only genuinely new remote episodes are applied.
                newSet.formUnion(remoteSet.subtracting(Set(baseline)))
            } else if oldSet.isEmpty {
                // First sync of an untouched entry: take remote as-is.
                newSet = remoteSet
            }
            // Legacy entry with progress but no baseline (pre-2.3):
            // keep local progress exactly as the user left it and
            // adopt the remote set as the baseline, so a correction
            // made before upgrading is not undone. Episodes watched
            // in Stremio before the upgrade but never synced will
            // be picked up when the next new episode appears.
            merged.lastSyncedStremioEpisodeNumbers = remoteSet.sorted()
            merged.lastStremioFingerprint = candidate.lastStremioFingerprint
                ?? existing.lastStremioFingerprint
        } else {
            merged.lastSyncedStremioEpisodeNumbers = existing.lastSyncedStremioEpisodeNumbers
            merged.lastStremioFingerprint = existing.lastStremioFingerprint
        }
        merged.setWatchedSet(newSet)

        // Status: manual status wins; otherwise derive from progress.
        if existing.statusManuallySet == true {
            merged.status = existing.status
            if merged.totalEpisodes > 0,
               (1...merged.totalEpisodes).allSatisfy({ merged.watchedSet.contains($0) }) {
                merged.status = .completed
            }
        } else if source == .stremio {
            merged.status = Self.derivedStatus(for: merged)
        } else {
            merged.status = existing.status
        }

        entries[index] = merged
        sortEntries()
        saveEntries()
        reconcileEvents(
            entryId: merged.id,
            oldSet: oldSet,
            newSet: merged.watchedSet,
            date: candidate.lastWatched ?? Date(),
            source: source,
            durationMinutes: merged.episodeRuntimeMinutes
        )
        return merged
    }

    /// Status implied by progress alone (used when the user has not
    /// set a status manually, and by «إعادة الحالة تلقائية»).
    static func derivedStatus(for entry: AnimeEntry) -> WatchStatus {
        if entry.totalEpisodes > 0,
           (1...entry.totalEpisodes).allSatisfy({ entry.watchedSet.contains($0) }) {
            return .completed
        }
        if !entry.watchedSet.isEmpty || entry.lastWatched != nil {
            return .watching
        }
        return .plan
    }

    /// «إعادة الحالة تلقائية»: clears the manual flag and derives
    /// the status from progress again.
    func resetStatusToAutomatic(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].statusManuallySet = false
        entries[index].status = Self.derivedStatus(for: entries[index])
        saveEntries()
        Task { await refreshNotifications() }
    }

    /// Explicit manual status change from the detail screen.
    func setStatusManually(_ entry: AnimeEntry, status: WatchStatus) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].status = status
        entries[index].statusManuallySet = true
        saveEntries()
        Task { await refreshNotifications() }
    }

    /// Saves edits from the detail screen. A status change made
    /// here is manual and sync will not overwrite it. Progress is
    /// reconciled per episode against the watch history.
    func update(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let old = entries[index]
        var updated = entry
        updated.rating = min(10, max(0, updated.rating))
        updated.totalEpisodes = max(0, updated.totalEpisodes)
        updated.normalizeProgress()
        if updated.status != old.status {
            updated.statusManuallySet = true
        }
        // Dedicated APIs own these (setHidden / episode refresh);
        // a stale detail-screen copy must not wipe them.
        if updated.hiddenFromTracking == nil {
            updated.hiddenFromTracking = old.hiddenFromTracking
        }
        if updated.upcomingEpisodes == nil {
            updated.upcomingEpisodes = old.upcomingEpisodes
        }
        entries[index] = updated
        saveEntries()
        reconcileEvents(
            entryId: updated.id,
            oldSet: old.watchedSet,
            newSet: updated.watchedSet,
            date: Date(),
            source: .manual,
            durationMinutes: updated.episodeRuntimeMinutes
        )
        Task { await refreshNotifications() }
    }

    /// Toggles one episode in the grid: watched {1,2,5} is kept
    /// exactly, gaps and all.
    func toggleEpisode(_ entry: AnimeEntry, episode: Int) {
        guard episode > 0,
              let index = entries.firstIndex(where: { $0.id == entry.id })
        else { return }
        var updated = entries[index]
        if updated.totalEpisodes > 0, episode > updated.totalEpisodes { return }
        let oldSet = updated.watchedSet
        var newSet = oldSet
        if newSet.contains(episode) {
            newSet.remove(episode)
        } else {
            newSet.insert(episode)
        }
        applyManualProgress(&updated, oldSet: oldSet, newSet: newSet)
        entries[index] = updated
        saveEntries()
        reconcileEvents(
            entryId: updated.id,
            oldSet: oldSet,
            newSet: updated.watchedSet,
            date: Date(),
            source: .manual,
            durationMinutes: updated.episodeRuntimeMinutes
        )
        Task { await refreshNotifications() }
    }

    /// Shared manual-progress bookkeeping: lastWatched, status
    /// transitions (never fighting a manual status except genuine
    /// completion), and clearing the stale snooze on new progress.
    private func applyManualProgress(
        _ updated: inout AnimeEntry,
        oldSet: Set<Int>,
        newSet: Set<Int>
    ) {
        updated.setWatchedSet(newSet)
        let gained = !newSet.subtracting(oldSet).isEmpty
        if gained {
            updated.lastWatched = Date()
            updated.reminderSnoozedUntil = nil
        }
        let allWatched = updated.totalEpisodes > 0
            && (1...updated.totalEpisodes).allSatisfy { updated.watchedSet.contains($0) }
        if allWatched {
            updated.status = .completed
        } else if updated.statusManuallySet == true {
            if updated.status == .completed, !newSet.isEmpty {
                // Un-watching an episode of a manually completed
                // entry keeps the manual flag but not "completed".
                updated.status = .watching
            }
        } else if gained {
            updated.status = .watching
        } else if updated.status == .completed {
            updated.status = newSet.isEmpty ? .plan : .watching
        }
    }

    /// Sets progress to exactly episodes 1...target (legacy
    /// contiguous behaviour, kept for any caller that wants it;
    /// the grid now toggles single episodes instead).
    func setProgress(_ entry: AnimeEntry, to episode: Int) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entries[index]
        var target = max(0, episode)
        if updated.totalEpisodes > 0 {
            target = min(target, updated.totalEpisodes)
        }
        let oldSet = updated.watchedSet
        let newSet: Set<Int> = target > 0 ? Set(1...target) : []
        applyManualProgress(&updated, oldSet: oldSet, newSet: newSet)
        entries[index] = updated
        saveEntries()
        reconcileEvents(
            entryId: updated.id,
            oldSet: oldSet,
            newSet: updated.watchedSet,
            date: Date(),
            source: .manual,
            durationMinutes: updated.episodeRuntimeMinutes
        )
        Task { await refreshNotifications() }
    }

    func delete(_ entry: AnimeEntry) {
        entries.removeAll { $0.id == entry.id }
        watchEvents.removeAll { $0.entryId == entry.id }
        saveEntries(allowEmpty: true)
        saveWatchEvents(allowEmpty: true)
        Task { await refreshNotifications() }
    }

    func delete(atOffsets offsets: IndexSet, in list: [AnimeEntry]) {
        let ids = offsets.map { list[$0].id }
        entries.removeAll { ids.contains($0.id) }
        watchEvents.removeAll { ids.contains($0.entryId) }
        saveEntries(allowEmpty: true)
        saveWatchEvents(allowEmpty: true)
        Task { await refreshNotifications() }
    }

    /// «شاهدت حلقة ✓»: marks the smallest unwatched episode, so
    /// gaps ({1,2,5} -> next is 3) fill in order.
    func incrementEpisode(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entries[index]
        guard let next = updated.nextEpisodeToWatch else { return }
        // Cap: never count past the last aired episode we know of.
        if let lastAired = updated.lastEpisodeNumber, lastAired > 0, next > lastAired {
            return
        }
        let oldSet = updated.watchedSet
        var newSet = oldSet
        newSet.insert(next)
        applyManualProgress(&updated, oldSet: oldSet, newSet: newSet)
        entries[index] = updated
        saveEntries()
        reconcileEvents(
            entryId: updated.id,
            oldSet: oldSet,
            newSet: updated.watchedSet,
            date: Date(),
            source: .manual,
            durationMinutes: updated.episodeRuntimeMinutes
        )
        Task { await refreshNotifications() }
    }

    /// Why +1 is unavailable, or nil when it can be used. Unknown
    /// totals are allowed (the UI shows a small warning instead).
    func incrementBlockReason(for entry: AnimeEntry) -> String? {
        guard let next = entry.nextEpisodeToWatch else {
            return "وصلت آخر حلقة معروفة"
        }
        if let lastAired = entry.lastEpisodeNumber, lastAired > 0, next > lastAired {
            return "الحلقة \(next) لسى ما نزلت"
        }
        return nil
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
        visibleEntries
            .filter { $0.isStale(afterDays: staleReminderDays) }
            .sorted {
                ($0.lastActivityDate ?? .distantPast) < ($1.lastActivityDate ?? .distantPast)
            }
    }

    func moveToPaused(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].status = .paused
        entries[index].statusManuallySet = true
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
        let oldSet = updated.watchedSet
        updated.tmdbId = show.id
        // A different show means old external ids/mappings are wrong.
        updated.anilistId = nil
        updated.malId = nil
        updated.externalSeasonMappings = nil
        updated.mediaKind = "series"
        updated.matchManuallyCorrected = true
        updated.firstAirYear = details?.firstAirYear
        updated.englishTitle = details?.englishName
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
        }
        if let seasons = details?.seasonInfos, !seasons.isEmpty {
            updated.seasons = seasons
        }
        updated.normalizeProgress()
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
        removeEvents(entryId: updated.id, episodes: oldSet.subtracting(updated.watchedSet))
        await refreshNotifications()
    }

    // MARK: - Next episode info

    /// Absolute (series-wide) number for a TMDB episode object,
    /// whose `episodeNumber` is per-season. Falls back to the raw
    /// number when the season map cannot resolve it.
    private static func absoluteNumber(
        for episode: TMDBEpisode,
        seasons: [SeasonInfo]
    ) -> Int? {
        guard let number = episode.episodeNumber, number > 0 else { return nil }
        return StremioService.absoluteEpisode(
            season: episode.seasonNumber, episode: number, videos: [], seasons: seasons
        ) ?? number
    }

    private func applyEpisodeInfo(_ details: TMDBDetails, to entry: inout AnimeEntry) {
        // Season map first: next/last numbers below are converted
        // to absolute numbering with it (TMDB reports per-season).
        let detailSeasons = details.seasonInfos
        let seasonsForAbsolute = detailSeasons.isEmpty ? (entry.seasons ?? []) : detailSeasons
        var upcoming: [UpcomingEpisode] = []
        if let next = details.nextEpisodeToAir {
            entry.nextEpisodeNumber = Self.absoluteNumber(for: next, seasons: seasonsForAbsolute)
            entry.nextEpisodeAirDate = next.airDateValue
            if let number = entry.nextEpisodeNumber, let date = next.airDateValue {
                upcoming.append(UpcomingEpisode(episode: number, airDate: date))
            }
        } else {
            entry.nextEpisodeNumber = nil
            entry.nextEpisodeAirDate = nil
        }
        if let last = details.lastEpisodeToAir {
            entry.lastEpisodeNumber = Self.absoluteNumber(for: last, seasons: seasonsForAbsolute)
            entry.lastEpisodeAirDate = last.airDateValue
            if let number = entry.lastEpisodeNumber, let date = last.airDateValue {
                upcoming.append(UpcomingEpisode(episode: number, airDate: date))
            }
        }
        // Sorted/deduplicated by normalizeProgress() below. Nil
        // when TMDB reports neither next nor last, so stale dates
        // never linger.
        entry.upcomingEpisodes = upcoming.isEmpty ? nil : upcoming
        if let runtime = details.episodeRunTime?.first, runtime > 0 {
            entry.episodeRuntimeMinutes = runtime
        }
        if let total = details.numberOfEpisodes, total > 0, entry.totalEpisodes == 0 {
            entry.totalEpisodes = total
        }
        let seasons = details.seasonInfos
        if !seasons.isEmpty {
            entry.seasons = seasons
        }
        if let year = details.firstAirYear {
            entry.firstAirYear = year
        }
        if let english = details.englishName, !english.isEmpty {
            entry.englishTitle = english
        }
        if entry.mediaKind == nil {
            entry.mediaKind = "series"
        }
        entry.normalizeProgress()
    }

    /// Refreshes next/last episode air dates and season maps from
    /// TMDB for entries being watched or planned (bounded parallel
    /// fetches, cached responses), then reschedules notifications.
    func refreshNextEpisodeInfo() async {
        guard !refreshingNextEpisodeInfo else { return }
        refreshingNextEpisodeInfo = true
        defer { refreshingNextEpisodeInfo = false }
        guard hasTMDBKey else {
            await refreshNextEpisodeInfoFromCinemeta()
            await refreshNotifications()
            return
        }
        let targets: [(UUID, Int)] = entries.compactMap { entry in
            guard !entry.isHiddenFromTracking,
                  entry.status == .watching || entry.status == .plan,
                  !entry.isMovie,
                  let tmdbId = entry.tmdbId else { return nil }
            return (entry.id, tmdbId)
        }
        let apiKey = tmdbApiKey
        let service = tmdbService
        var detailsByEntry: [UUID: TMDBDetails] = [:]
        await withTaskGroup(of: (UUID, TMDBDetails?).self) { group in
            var iterator = targets.makeIterator()
            var running = 0
            while running < 5, let target = iterator.next() {
                group.addTask {
                    (target.0, try? await service.details(apiKey: apiKey, id: target.1))
                }
                running += 1
            }
            for await (entryId, details) in group {
                if let details {
                    detailsByEntry[entryId] = details
                }
                if let target = iterator.next() {
                    group.addTask {
                        (target.0, try? await service.details(apiKey: apiKey, id: target.1))
                    }
                }
            }
        }
        var changed = false
        for index in entries.indices {
            guard let details = detailsByEntry[entries[index].id] else { continue }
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

    /// Next-episode dates from Cinemeta `videos[].released` when
    /// there is no TMDB key, so new-episode notifications still work.
    private func refreshNextEpisodeInfoFromCinemeta() async {
        var changed = false
        for index in entries.indices {
            let entry = entries[index]
            guard !entry.isHiddenFromTracking,
                  entry.status == .watching || entry.status == .plan,
                  !entry.isMovie,
                  let imdbId = entry.imdbId, !imdbId.isEmpty,
                  let meta = try? await stremioService.fetchCinemeta(imdbId: imdbId)
            else { continue }
            var updated = entries[index]
            Self.applyCinemetaNextEpisode(meta, to: &updated)
            if updated != entries[index] {
                entries[index] = updated
                changed = true
            }
        }
        if changed {
            saveEntries()
        }
    }

    /// Future/near episodes from Cinemeta `videos[].released`
    /// (absolute numbering, sorted, at most 8): released within
    /// the last 2 days or later, so a just-aired episode still
    /// shows. Empty when Cinemeta has no dated future episodes.
    static func cinemetaUpcomingEpisodes(
        _ meta: CinemetaMeta,
        seasons: [SeasonInfo]
    ) -> [UpcomingEpisode] {
        let videos = StremioService.sortedVideos(meta.videos ?? [])
            .filter { ($0.season ?? 1) > 0 }
        let cutoff = Date().addingTimeInterval(-2 * 24 * 60 * 60)
        var result: [UpcomingEpisode] = []
        for video in videos {
            guard let season = video.season, let episode = video.episodeNumber,
                  let absolute = StremioService.absoluteEpisode(
                      season: season, episode: episode, videos: videos, seasons: seasons
                  ),
                  let released = video.released,
                  let date = ISO8601DateParser.parse(released),
                  date >= cutoff
            else { continue }
            result.append(UpcomingEpisode(episode: absolute, airDate: date))
        }
        let normalized = AnimeEntry.normalizedUpcoming(result) ?? []
        return Array(normalized.prefix(8))
    }

    /// Records next/last episode info from Cinemeta: the smallest
    /// unwatched episode and its release date as next (or the
    /// first future episode when everything known is watched),
    /// the latest already-released episode as last, and the
    /// future/near list as `upcomingEpisodes`.
    static func applyCinemetaNextEpisode(_ meta: CinemetaMeta, to entry: inout AnimeEntry) {
        let videos = StremioService.sortedVideos(meta.videos ?? [])
            .filter { ($0.season ?? 1) > 0 }
        guard !videos.isEmpty else { return }
        if entry.totalEpisodes == 0 {
            entry.totalEpisodes = videos.count
        }
        let seasons = entry.seasons ?? []
        var dateByAbsolute: [Int: Date] = [:]
        for video in videos {
            guard let season = video.season, let episode = video.episodeNumber,
                  let absolute = StremioService.absoluteEpisode(
                      season: season, episode: episode, videos: videos, seasons: seasons
                  ),
                  let released = video.released,
                  let date = ISO8601DateParser.parse(released)
            else { continue }
            if dateByAbsolute[absolute] == nil {
                dateByAbsolute[absolute] = date
            }
        }
        let now = Date()
        if let last = dateByAbsolute
            .filter({ $0.value <= now })
            .max(by: { $0.value < $1.value }) {
            entry.lastEpisodeNumber = last.key
            entry.lastEpisodeAirDate = last.value
        }
        let upcoming = cinemetaUpcomingEpisodes(meta, seasons: seasons)
        entry.upcomingEpisodes = upcoming.isEmpty ? nil : upcoming
        if let next = entry.nextEpisodeToWatch {
            entry.nextEpisodeNumber = next
            entry.nextEpisodeAirDate = dateByAbsolute[next]
        } else if let firstFuture = upcoming.first(where: { $0.airDate > now }) {
            entry.nextEpisodeNumber = firstFuture.episode
            entry.nextEpisodeAirDate = firstFuture.airDate
        } else {
            entry.nextEpisodeNumber = nil
            entry.nextEpisodeAirDate = nil
        }
        entry.normalizeProgress()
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
        updateWidgetSummary()
        await NotificationService.refresh(
            entries: entries,
            staleDays: staleReminderDays,
            notificationHour: notificationHour
        )
    }

    // MARK: - Widget summary

    /// App Group suite shared with a future widget extension.
    /// NOTE: reading/writing this suite from a widget requires the
    /// App Groups entitlement (`group.com.ghazoul.animetracker`)
    /// on both the app and the widget extension; without it the
    /// suite is app-local only, which is why the same JSON is also
    /// mirrored to `UserDefaults.standard`. Nothing breaks either
    /// way.
    static let widgetAppGroupSuite = "group.com.ghazoul.animetracker"
    static let widgetNextEpisodeKey = "widgetNextEpisodeJSON"

    /// Writes the soonest upcoming episode (visible watching/
    /// planned entries) as `WidgetNextEpisodeSummary` JSON under
    /// `widgetNextEpisodeJSON`, or removes the key when there is
    /// none. Called after every entry save and notification
    /// refresh, so syncs keep it current.
    func updateWidgetSummary() {
        let now = Date()
        let cutoff = Calendar.current.startOfDay(for: now)
        var best: (entry: AnimeEntry, episode: Int?, airDate: Date)?
        for entry in visibleEntries
        where entry.status == .watching || entry.status == .plan {
            var candidates: [(episode: Int?, airDate: Date)] = []
            for upcoming in entry.upcomingEpisodes ?? [] where upcoming.airDate >= cutoff {
                candidates.append((upcoming.episode, upcoming.airDate))
            }
            if let airDate = entry.nextEpisodeAirDate, airDate >= cutoff {
                candidates.append((entry.nextEpisodeNumber, airDate))
            }
            guard let soonest = candidates.min(by: { $0.airDate < $1.airDate }) else { continue }
            if best == nil || soonest.airDate < best!.airDate {
                best = (entry, soonest.episode, soonest.airDate)
            }
        }
        let defaultsList: [UserDefaults] = [
            UserDefaults(suiteName: Self.widgetAppGroupSuite),
            UserDefaults.standard
        ].compactMap { $0 }
        guard let best else {
            for defaults in defaultsList {
                defaults.removeObject(forKey: Self.widgetNextEpisodeKey)
            }
            return
        }
        let summary = WidgetNextEpisodeSummary(
            entryId: best.entry.id.uuidString,
            title: best.entry.title,
            episode: best.episode,
            airDate: best.airDate,
            posterPath: best.entry.posterPath,
            posterURL: best.entry.posterURL?.absoluteString,
            updatedAt: now
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(summary),
              let json = String(data: data, encoding: .utf8) else { return }
        for defaults in defaultsList {
            defaults.set(json, forKey: Self.widgetNextEpisodeKey)
        }
    }

    // MARK: - Export

    /// JSON of the whole list, for sharing with friends. Safe by
    /// default: private notes and ratings are stripped unless the
    /// user explicitly opts in; sync internals (baselines,
    /// fingerprints, manual flags) never leave the device. Only
    /// ids needed for matching are kept.
    func exportData(includeNotes: Bool = false, includeRatings: Bool = false) -> Data? {
        // Hidden-from-tracking entries are private: never shared.
        let cleaned = visibleEntries.map { entry -> AnimeEntry in
            var copy = entry
            if !includeNotes { copy.notes = "" }
            if !includeRatings { copy.rating = 0 }
            copy.lastSyncedStremioEpisodeNumbers = nil
            copy.lastStremioFingerprint = nil
            copy.lastAniListUploadFingerprint = nil
            copy.lastMALUploadFingerprint = nil
            copy.statusManuallySet = nil
            copy.matchManuallyCorrected = nil
            copy.reminderSnoozedUntil = nil
            copy.hiddenFromTracking = nil
            return copy
        }
        let export = SharedListExport(version: 1, exportedAt: Date(), entries: cleaned)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(export)
    }

    // MARK: - Backup / restore

    /// Full private backup JSON (`BackupFile`): every entry
    /// (including hidden ones, ratings and sync baselines) plus
    /// the watch-event history. Notes are stripped when
    /// `includeNotes` is false. This file is for the user's own
    /// restore, not for sharing with friends (use `exportData`).
    func backupData(includeNotes: Bool) -> Data? {
        var backupEntries = entries
        if !includeNotes {
            for index in backupEntries.indices {
                backupEntries[index].notes = ""
            }
        }
        let backup = BackupFile(entries: backupEntries, watchEvents: watchEvents)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(backup)
    }

    /// Restores from backup data, returning an Arabic result or
    /// error message (never nil in practice; the optional matches
    /// the UI's alert binding).
    ///
    /// - Anitr backup (`BackupFile`, or any file carrying
    ///   `watchEvents`): replaces entries and history wholesale.
    /// - `SharedListExport` / bare entry array: merged into the
    ///   current list via `addOrUpdate` (existing progress, notes
    ///   and ratings are preserved; imported progress is
    ///   historical), so restoring a friend's list cannot wipe
    ///   the user's own.
    ///
    /// Before a wholesale replace, the current files are rotated
    /// into the existing backup slots (`anime-list.backup-1.json`
    /// etc.) through the normal save mechanisms, and the new data
    /// is written with the same rotating-backup/atomic save.
    /// Invalid or empty data changes nothing.
    @discardableResult
    func restoreBackup(from data: Data) -> String? {
        guard !data.isEmpty else {
            return "الملف فارغ، ما استعدنا شيء."
        }
        let decoder = Self.makeDecoder()
        let backup = try? decoder.decode(BackupFile.self, from: data)
        let bareEntries = backup == nil
            ? try? decoder.decode([AnimeEntry].self, from: data)
            : nil
        let restoredEntries = backup?.entries ?? bareEntries ?? []
        guard !restoredEntries.isEmpty else {
            return "ما قدرنا نقرأ النسخة الاحتياطية أو إنها فارغة، فما غيّرنا قائمتك."
        }
        // Dedupe by id (keep first) and normalize each entry.
        var seenIds: Set<UUID> = []
        var cleanedEntries: [AnimeEntry] = []
        for var entry in restoredEntries where !seenIds.contains(entry.id) {
            seenIds.insert(entry.id)
            entry.normalizeProgress()
            cleanedEntries.append(entry)
        }

        let isFullBackup = backup?.kind == "anitr-backup" || backup?.watchEvents != nil
        if isFullBackup, let backup {
            // Snapshot current data into the rotating backup slots
            // before replacing, via the existing rotation mechanism.
            Self.rotateBackups(for: Self.entriesFileURL, newData: Data([0]))
            Self.rotateBackups(for: Self.watchEventsFileURL, newData: Data([0]))
            let validIds = Set(cleanedEntries.map(\.id))
            var seenEvents: Set<String> = []
            let cleanedEvents = (backup.watchEvents ?? []).filter { event in
                guard validIds.contains(event.entryId), event.episode > 0 else { return false }
                let key = "\(event.entryId.uuidString)-\(event.episode)"
                return seenEvents.insert(key).inserted
            }
            entries = cleanedEntries
            sortEntries()
            watchEvents = cleanedEvents
            saveEntries(allowEmpty: true)
            saveWatchEvents(allowEmpty: true)
            Task { await refreshNotifications() }
            return "تمت الاستعادة: \(cleanedEntries.count) أنمي و\(cleanedEvents.count) سجل مشاهدة. قائمتك السابقة محفوظة في النسخ الاحتياطية الداخلية لو احتجتها."
        }

        // Shared list: merge, never replace.
        for entry in cleanedEntries {
            addOrUpdate(entry, source: .manual, historicalImport: true)
        }
        Task { await refreshNotifications() }
        return "دمجنا \(cleanedEntries.count) أنمي من الملف في قائمتك الحالية بدون حذف أي شيء منها."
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

        let outcome = await externalSyncService.syncAniList(token: token, entries: visibleEntries)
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

        let outcome = await externalSyncService.syncMyAnimeList(token: token, entries: visibleEntries)
        applyExternalIds(outcome)
        await refreshNotifications()
        malMessage = Self.externalMessage(service: "MyAnimeList", outcome: outcome)
    }

    private func applyExternalIds(_ outcome: ExternalSyncOutcome) {
        var changed = false
        for index in entries.indices {
            let entryId = entries[index].id
            if let anilistId = outcome.anilistIds[entryId],
               entries[index].anilistId != anilistId {
                entries[index].anilistId = anilistId
                changed = true
            }
            if let malId = outcome.malIds[entryId],
               entries[index].malId != malId {
                entries[index].malId = malId
                changed = true
            }
            if let fingerprint = outcome.anilistFingerprints[entryId],
               entries[index].lastAniListUploadFingerprint != fingerprint {
                entries[index].lastAniListUploadFingerprint = fingerprint
                changed = true
            }
            if let fingerprint = outcome.malFingerprints[entryId],
               entries[index].lastMALUploadFingerprint != fingerprint {
                entries[index].lastMALUploadFingerprint = fingerprint
                changed = true
            }
            if let mappings = outcome.seasonMappings[entryId], !mappings.isEmpty {
                var merged = entries[index].externalSeasonMappings ?? []
                for mapping in mappings {
                    if let existingIndex = merged.firstIndex(where: {
                        $0.segmentIndex == mapping.segmentIndex
                    }) {
                        if let anilistId = mapping.anilistId {
                            merged[existingIndex].anilistId = anilistId
                        }
                        if let malId = mapping.malId {
                            merged[existingIndex].malId = malId
                        }
                        if let count = mapping.episodeCount {
                            merged[existingIndex].episodeCount = count
                        }
                    } else {
                        merged.append(mapping)
                    }
                }
                merged.sort { $0.segmentIndex < $1.segmentIndex }
                if merged != (entries[index].externalSeasonMappings ?? []) {
                    entries[index].externalSeasonMappings = merged
                    changed = true
                }
            }
        }
        if changed {
            saveEntries()
        }
    }

    private static func externalMessage(service: String, outcome: ExternalSyncOutcome) -> String {
        var message = "تمت مزامنة \(outcome.updated) أنمي (\(outcome.updatedSegments) موسم) مع \(service)، وتُخطّي \(outcome.skippedUnchanged) بدون تغيير."
        if !outcome.warnings.isEmpty {
            message += "\nتنبيهات: " + outcome.warnings.joined(separator: "؛ ") + "."
        }
        if !outcome.failures.isEmpty {
            message += "\nتعذّرت مزامنة: " + outcome.failures.joined(separator: "، ") + "."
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
        var succeeded = true
        if stremioConnected {
            succeeded = await syncStremio()
        } else {
            await refreshNextEpisodeInfo()
        }
        if Task.isCancelled { return false }
        await refreshNotifications()
        if Task.isCancelled { return false }
        guard succeeded else { return false }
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

    private enum StremioItemOutcome {
        case entry(AnimeEntry)
        case unmatched(UnmatchedStremioItem)
        /// Confirmed non-anime (Cinemeta/TMDB say so): legitimately
        /// not imported, not an error.
        case nonAnime
    }

    /// Fingerprint of everything about a Stremio item that can
    /// change its import result. Unchanged items are skipped
    /// without any metadata request.
    private func fingerprint(for item: StremioLibraryItem) -> String {
        let state = item.state
        let ratioBucket: String
        if let duration = state?.duration, duration > 0, let offset = state?.timeOffset {
            ratioBucket = offset / duration >= watchThresholdFraction ? "done" : "partial"
        } else {
            ratioBucket = "none"
        }
        return [
            item.id,
            item.type ?? "",
            item.name ?? "",
            item.poster ?? "",
            state?.lastWatched ?? "",
            state?.videoId ?? "",
            state?.watched ?? "",
            state?.flaggedWatched == true ? "flagged" : "",
            ratioBucket,
            "thr\(watchThresholdPercent)",
            hasTMDBKey ? "tmdb" : "notmdb"
        ].joined(separator: "|")
    }

    /// Imports anime series and films from the Stremio library.
    /// Existing entries update in place; manual status/progress
    /// corrections survive (baseline-delta merge in `addOrUpdate`);
    /// entries missing from Stremio are never deleted. Unchanged
    /// items are skipped by fingerprint, metadata comes from cache
    /// when possible, items process with bounded parallelism, and
    /// anything that cannot be matched lands in `unmatchedItems`
    /// with a reason instead of being skipped silently.
    @discardableResult
    func syncStremio() async -> Bool {
        guard !stremioSyncing else { return false }
        guard let authKey = Keychain.load(account: Self.stremioAuthAccount) else {
            stremioConnected = false
            lastSyncMessage = "اربط حساب Stremio من الإعدادات أولًا."
            return false
        }

        stremioSyncing = true
        defer { stremioSyncing = false }

        do {
            let library = try await stremioService.fetchLibrary(authKey: authKey)
            let candidates = library.filter {
                ($0.type == "series" || $0.type == "movie" || $0.type == "anime")
                    && $0.removed != true && $0.temp != true
            }

            var toProcess: [StremioLibraryItem] = []
            var skippedUnchanged = 0
            for item in candidates {
                let print = fingerprint(for: item)
                if let existing = entries.first(where: { $0.stremioId == item.id }),
                   existing.lastStremioFingerprint == print,
                   existing.totalEpisodes > 0 || existing.isMovie,
                   existing.seasons != nil || !hasTMDBKey || existing.tmdbId == nil {
                    skippedUnchanged += 1
                } else {
                    toProcess.append(item)
                }
            }

            // Bounded parallelism (5) for metadata; merging stays
            // serial on the main actor so events cannot duplicate.
            var outcomes: [StremioItemOutcome] = []
            await withTaskGroup(of: StremioItemOutcome.self) { group in
                var iterator = toProcess.makeIterator()
                var running = 0
                while running < 5, let item = iterator.next() {
                    group.addTask { await self.makeOutcome(from: item) }
                    running += 1
                }
                for await outcome in group {
                    outcomes.append(outcome)
                    if let item = iterator.next() {
                        group.addTask { await self.makeOutcome(from: item) }
                    }
                }
            }

            var updatedCount = 0
            var nonAnimeCount = 0
            var newUnmatched: [UnmatchedStremioItem] = []
            // Genuinely new, non-historical episodes recorded by
            // this sync, for the «سجّلنا حلقة» alert. A brand-new
            // entry (first import) and an entry with no Stremio
            // baseline yet are historical and never notify; hidden
            // entries record nothing, so they never appear here.
            var newlyTracked: [(entryId: UUID, title: String, episode: Int)] = []
            for outcome in outcomes {
                if Task.isCancelled { break }
                switch outcome {
                case .entry(let entry):
                    let existingIndex = index(matching: entry)
                    let oldSet = existingIndex.map { entries[$0].watchedSet } ?? []
                    let hadBaseline = existingIndex.map {
                        entries[$0].lastSyncedStremioEpisodeNumbers != nil
                    } ?? false
                    let merged = addOrUpdate(entry, source: .stremio)
                    if existingIndex != nil, hadBaseline, !merged.isHiddenFromTracking {
                        for episode in merged.watchedSet.subtracting(oldSet).sorted() {
                            newlyTracked.append(
                                (entryId: merged.id, title: merged.title, episode: episode))
                        }
                    }
                    updatedCount += 1
                case .unmatched(let item):
                    newUnmatched.append(item)
                case .nonAnime:
                    nonAnimeCount += 1
                }
            }
            mergeUnmatched(newUnmatched, seenIds: Set(candidates.map { $0.id }))

            lastSyncDate = Date()
            if let lastSyncDate {
                UserDefaults.standard.set(lastSyncDate.timeIntervalSince1970, forKey: Self.lastSyncDateKey)
            }
            var message = "مزامنة Stremio: حُدّث \(updatedCount)، تُخطّي \(skippedUnchanged) بدون تغيير"
            if !newUnmatched.isEmpty {
                message += "، و\(newUnmatched.count) عنصر لم يُطابق (شوف الإعدادات)"
            }
            if nonAnimeCount > 0 {
                message += "، وتجاهلنا \(nonAnimeCount) مو أنمي"
            }
            message += "."
            lastSyncMessage = message
            await refreshNextEpisodeInfo()
            await notifyNewlyTracked(newlyTracked)
            return !Task.isCancelled
        } catch StremioError.reconnectNeeded {
            Keychain.delete(account: Self.stremioAuthAccount)
            stremioConnected = false
            lastSyncMessage = StremioError.reconnectNeeded.errorDescription
            return false
        } catch {
            lastSyncMessage = (error as? LocalizedError)?.errorDescription
                ?? "تعذّرت المزامنة مع Stremio."
            return false
        }
    }

    /// Fires the tracked-episode alert(s) for one Stremio sync:
    /// up to 3 new episodes get an individual alert each with a
    /// «تراجع» action; more than 3 collapse into one summary
    /// alert without undo (safer than a stack of undo buttons).
    /// Respects `trackedEpisodeNotificationsEnabled`; authorization
    /// is checked inside NotificationService.
    private func notifyNewlyTracked(
        _ newlyTracked: [(entryId: UUID, title: String, episode: Int)]
    ) async {
        guard trackedEpisodeNotificationsEnabled, !newlyTracked.isEmpty else { return }
        if newlyTracked.count <= 3 {
            for item in newlyTracked {
                await NotificationService.notifyTrackedEpisode(
                    entryId: item.entryId, title: item.title, episode: item.episode)
            }
        } else {
            await NotificationService.notifyTrackedSummary(
                episodeCount: newlyTracked.count,
                entryCount: Set(newlyTracked.map(\.entryId)).count
            )
        }
    }

    private func mergeUnmatched(_ newItems: [UnmatchedStremioItem], seenIds: Set<String>) {
        let dismissed = Set(UserDefaults.standard.stringArray(forKey: Self.dismissedUnmatchedKey) ?? [])
        var merged = unmatchedItems.filter { seenIds.contains($0.id) }
        for item in newItems where !dismissed.contains(item.id) {
            if let index = merged.firstIndex(where: { $0.id == item.id }) {
                merged[index] = item
            } else {
                merged.append(item)
            }
        }
        // Anything now in the list is no longer unmatched.
        let knownStremioIds = Set(entries.compactMap { $0.stremioId })
        merged.removeAll { knownStremioIds.contains($0.id) }
        merged.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if merged != unmatchedItems {
            unmatchedItems = merged
            saveUnmatchedItems(allowEmpty: true)
        }
    }

    private static let dismissedUnmatchedKey = "dismissedUnmatchedStremioIds"

    /// Adds an unmatched item manually as an anime entry.
    func addUnmatchedManually(_ item: UnmatchedStremioItem) {
        let isMovie = item.type == "movie"
        let watched = item.watchedEpisodes ?? 0
        var entry = AnimeEntry(
            stremioId: item.id,
            title: item.name,
            posterPath: item.posterPath,
            totalEpisodes: isMovie ? 1 : 0,
            watchedEpisodes: watched,
            status: watched > 0 ? .watching : .plan,
            lastWatched: item.lastWatched
        )
        entry.mediaKind = isMovie ? "movie" : "series"
        entry.normalizeProgress()
        addOrUpdate(entry, source: .manual)
        unmatchedItems.removeAll { $0.id == item.id }
        saveUnmatchedItems(allowEmpty: true)
        Task { await refreshNotifications() }
    }

    /// Hides an unmatched item permanently (it will not reappear
    /// on the next sync).
    func dismissUnmatched(_ item: UnmatchedStremioItem) {
        var dismissed = UserDefaults.standard.stringArray(forKey: Self.dismissedUnmatchedKey) ?? []
        if !dismissed.contains(item.id) {
            dismissed.append(item.id)
            UserDefaults.standard.set(dismissed, forKey: Self.dismissedUnmatchedKey)
        }
        unmatchedItems.removeAll { $0.id == item.id }
        saveUnmatchedItems(allowEmpty: true)
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }

    /// Builds an entry for one Stremio library item, or explains
    /// why it could not be matched. Anime films (`type == "movie"`)
    /// are imported as one-episode entries when confirmed anime.
    private func makeOutcome(from item: StremioLibraryItem) async -> StremioItemOutcome {
        let stremioId = item.id
        let isMovie = item.type == "movie"
        let parsedId = StremioService.parseVideoId(stremioId)
        var provider = ""
        var providerItemId = ""
        switch parsedId {
        case .episode(let parsedProvider, let itemId, _, _):
            provider = parsedProvider
            providerItemId = itemId
        case .movie(let parsedProvider, let itemId):
            provider = parsedProvider
            providerItemId = itemId
        case nil:
            break
        }
        let isAnimeAddonId = StremioService.isAnimeProvider(provider)
        let imdbId: String? = provider == "imdb" ? providerItemId : nil

        var malId: Int?
        var anilistId: Int?
        if provider == "mal" { malId = Int(providerItemId) }
        if provider == "anilist" { anilistId = Int(providerItemId) }

        var cinemeta: CinemetaMeta?
        var tmdbShow: TMDBShow?
        var tmdbMovie: TMDBMovie?
        var tmdbDetails: TMDBDetails?
        var isAnime = isAnimeAddonId
        var metadataMissing = false

        if let imdbId, !imdbId.isEmpty {
            cinemeta = try? await stremioService.fetchCinemeta(
                imdbId: imdbId,
                type: isMovie ? "movie" : "series"
            )
            if cinemeta?.isJapaneseAnimation == true {
                isAnime = true
            }
            if hasTMDBKey {
                let find = try? await tmdbService.findByIMDb(apiKey: tmdbApiKey, imdbId: imdbId)
                tmdbShow = find?.tvResults.first
                tmdbMovie = find?.movieResults?.first
                if let tmdbShow,
                   (tmdbShow.genreIds ?? []).contains(16),
                   tmdbShow.originalLanguage == "ja" {
                    isAnime = true
                }
                if let tmdbMovie,
                   (tmdbMovie.genreIds ?? []).contains(16),
                   tmdbMovie.originalLanguage == "ja" {
                    isAnime = true
                }
            }
            if cinemeta == nil, tmdbShow == nil, tmdbMovie == nil {
                metadataMissing = true
            }
        }

        guard isAnime else {
            if metadataMissing || imdbId == nil {
                return .unmatched(UnmatchedStremioItem(
                    id: stremioId,
                    name: item.name ?? stremioId,
                    type: item.type ?? "series",
                    reason: metadataMissing
                        ? "ما لقينا بياناته في Cinemeta/TMDB عشان نتأكد إنه أنمي"
                        : "معرّفه (\(stremioId)) مو معروف عندنا",
                    posterPath: item.poster,
                    lastSeen: Date(),
                    watchedEpisodes: StremioService.watchedEpisodeSet(
                        state: item.state,
                        totalEpisodes: isMovie ? 1 : 0,
                        videos: [],
                        isMovie: isMovie,
                        threshold: watchThresholdFraction
                    ).count,
                    lastWatched: item.state?.lastWatchedDate
                ))
            }
            return .nonAnime
        }

        if hasTMDBKey {
            if isMovie, let tmdbMovie {
                tmdbDetails = try? await tmdbService.movieDetails(apiKey: tmdbApiKey, id: tmdbMovie.id)
            } else if let tmdbShow {
                tmdbDetails = try? await tmdbService.details(apiKey: tmdbApiKey, id: tmdbShow.id)
            }
        }

        let videos = cinemeta?.videos ?? []
        let seasons = tmdbDetails?.seasonInfos ?? []
        let totalEpisodes: Int
        if isMovie {
            totalEpisodes = 1
        } else if let number = tmdbDetails?.numberOfEpisodes, number > 0 {
            totalEpisodes = number
        } else {
            totalEpisodes = cinemeta?.regularVideos.count ?? 0
        }

        let remoteSet = StremioService.watchedEpisodeSet(
            state: item.state,
            totalEpisodes: totalEpisodes,
            videos: videos,
            seasons: seasons,
            isMovie: isMovie,
            threshold: watchThresholdFraction
        )
        let lastWatched = item.state?.lastWatchedDate
        let status: WatchStatus
        if item.state?.flaggedWatched == true
            || (totalEpisodes > 0 && (1...totalEpisodes).allSatisfy { remoteSet.contains($0) }) {
            status = .completed
        } else if !remoteSet.isEmpty || lastWatched != nil {
            status = .watching
        } else {
            status = .plan
        }

        let title = Self.firstNonEmpty(
            tmdbDetails?.displayTitle, tmdbShow?.name, tmdbMovie?.title,
            cinemeta?.name, item.name,
            tmdbDetails?.originalName, tmdbShow?.originalName
        ) ?? "بدون عنوان"
        let originalTitle = Self.firstNonEmpty(
            tmdbDetails?.originalName, tmdbDetails?.originalTitle,
            tmdbShow?.originalName, tmdbMovie?.originalTitle
        ) ?? ""
        let posterPath = Self.firstNonEmpty(
            tmdbDetails?.posterPath, tmdbShow?.posterPath, tmdbMovie?.posterPath,
            cinemeta?.poster, item.poster
        )
        let overview = Self.firstNonEmpty(
            tmdbDetails?.overview, tmdbShow?.overview, tmdbMovie?.overview,
            cinemeta?.description
        ) ?? ""
        var genres = TMDBService.genreNames(for: tmdbDetails?.genres)
        if genres.isEmpty {
            genres = TMDBService.genreNames(for: tmdbShow?.genreIds ?? tmdbMovie?.genreIds)
        }
        if genres.isEmpty {
            genres = cinemeta?.genres ?? []
        }

        var entry = AnimeEntry(
            tmdbId: tmdbDetails?.id ?? tmdbShow?.id ?? tmdbMovie?.id,
            imdbId: imdbId,
            stremioId: stremioId,
            title: title,
            originalTitle: originalTitle,
            posterPath: posterPath,
            overview: overview,
            totalEpisodes: totalEpisodes,
            watchedEpisodes: remoteSet.count,
            status: status,
            genres: genres,
            lastWatched: lastWatched,
            watchedEpisodeNumbers: remoteSet.sorted(),
            lastSyncedStremioEpisodeNumbers: remoteSet.sorted(),
            lastStremioFingerprint: fingerprint(for: item),
            seasons: seasons.isEmpty ? nil : seasons,
            mediaKind: isMovie ? "movie" : "series",
            firstAirYear: tmdbDetails?.firstAirYear ?? tmdbMovie?.releaseYear ?? cinemeta?.releaseYear,
            englishTitle: tmdbDetails?.englishName
        )
        entry.anilistId = anilistId
        entry.malId = malId
        if let tmdbDetails, !isMovie {
            applyEpisodeInfo(tmdbDetails, to: &entry)
        }
        if isMovie, let runtime = tmdbDetails?.runtime, runtime > 0 {
            entry.episodeRuntimeMinutes = runtime
        }
        if entry.episodeRuntimeMinutes == nil,
           let runtimeText = cinemeta?.runtime,
           let minutes = Int(runtimeText.filter { $0.isNumber }),
           minutes > 0, minutes < 600 {
            entry.episodeRuntimeMinutes = minutes
        }
        if tmdbDetails == nil, let cinemeta {
            Self.applyCinemetaNextEpisode(cinemeta, to: &entry)
        } else if let cinemeta {
            // TMDB gave next/last; enrich with Cinemeta's dated
            // future episodes (absolute numbering), deduplicated
            // and capped by normalizeProgress().
            let extra = Self.cinemetaUpcomingEpisodes(cinemeta, seasons: entry.seasons ?? [])
            if !extra.isEmpty {
                entry.upcomingEpisodes = (entry.upcomingEpisodes ?? []) + extra
            }
        }
        entry.normalizeProgress()
        return .entry(entry)
    }
}
