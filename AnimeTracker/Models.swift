import Foundation

// MARK: - Watch status

enum WatchStatus: String, Codable, CaseIterable, Identifiable, Equatable {
    case watching
    case completed
    case plan
    case paused
    case dropped

    var id: String { rawValue }

    var label: String {
        switch self {
        case .watching: return "أشاهده الآن"
        case .completed: return "أكملته"
        case .plan: return "أخطط لمشاهدته"
        case .paused: return "متوقف مؤقتًا"
        case .dropped: return "تركته"
        }
    }

    var systemImage: String {
        switch self {
        case .watching: return "play.circle.fill"
        case .completed: return "checkmark.circle.fill"
        case .plan: return "bookmark.fill"
        case .paused: return "pause.circle.fill"
        case .dropped: return "xmark.circle.fill"
        }
    }
}

/// Work kind (Nexep 3.1): the app is no longer anime-only.
/// Stored in `AnimeEntry.mediaKind` as the raw value; nil/legacy
/// entries are anime (see the migration in `AnimeEntry.init(from:)`).
/// An anime film is `.anime` with `isFilmFormat == true`; `.movie`
/// is a live-action (non-anime) film and `.series` a live-action
/// (non-anime) series.
enum MediaKind: String, Codable, CaseIterable, Identifiable, Equatable {
    case anime
    case series
    case movie

    var id: String { rawValue }

    var label: String {
        switch self {
        case .anime: return "أنمي"
        case .series: return "مسلسل"
        case .movie: return "فيلم"
        }
    }

    var pluralLabel: String {
        switch self {
        case .anime: return "أنمي"
        case .series: return "مسلسلات"
        case .movie: return "أفلام"
        }
    }

    var systemImage: String {
        switch self {
        case .anime: return "sparkles.tv.fill"
        case .series: return "tv.fill"
        case .movie: return "film.fill"
        }
    }
}

// MARK: - Library entry

/// One TMDB season's episode range, used to split absolute progress
/// across the per-season entries AniList/MyAnimeList expect.
struct SeasonInfo: Codable, Equatable, Identifiable {
    var seasonNumber: Int
    var episodeCount: Int
    var name: String?
    var airDate: String?
    /// Season poster TMDB path (Nexep 2.9, optional for old JSON).
    var posterPath: String? = nil

    var id: Int { seasonNumber }
    var airYear: Int? {
        guard let airDate, airDate.count >= 4 else { return nil }
        return Int(airDate.prefix(4))
    }
}

/// Cached AniList/MyAnimeList ids for one external season segment.
/// `segmentIndex` is the position in the external sequel chain
/// (0 = first season/cour), which may not equal the TMDB season
/// number when cours are split or merged.
struct ExternalSeasonMapping: Codable, Equatable, Identifiable {
    var segmentIndex: Int
    var anilistId: Int?
    var malId: Int?
    var episodeCount: Int?

    var id: Int { segmentIndex }
}

/// A Stremio library item that could not be matched/imported, kept
/// so sync never skips anything silently.
struct UnmatchedStremioItem: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var type: String
    var reason: String
    var posterPath: String?
    var lastSeen: Date
    var watchedEpisodes: Int?
    var lastWatched: Date?
}


/// One upcoming (or most-recently-aired) episode with its air date.
/// Episode numbers are absolute (series-wide), matching
/// `watchedEpisodeNumbers`. Stored on the entry so the UI/widget can
/// show the next few air dates without a network request.
struct UpcomingEpisode: Codable, Equatable, Identifiable {
    var episode: Int
    var airDate: Date

    var id: String { "\(episode)-\(airDate.timeIntervalSince1970)" }

    init(episode: Int, airDate: Date) {
        self.episode = episode
        self.airDate = airDate
    }

    enum CodingKeys: String, CodingKey {
        case episode, airDate
    }

    /// Tolerant decoding: a malformed element degrades to episode 0 /
    /// distant past and is dropped by `AnimeEntry.normalizeProgress`,
    /// instead of failing the whole entry.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        episode = try container.decodeIfPresent(Int.self, forKey: .episode) ?? 0
        airDate = try container.decodeIfPresent(Date.self, forKey: .airDate) ?? .distantPast
    }
}

struct AnimeEntry: Codable, Identifiable, Equatable {
    var id: UUID
    var tmdbId: Int?
    var imdbId: String?
    var stremioId: String?
    var title: String
    var originalTitle: String
    var posterPath: String?
    var overview: String
    var totalEpisodes: Int
    var watchedEpisodes: Int
    var status: WatchStatus
    /// User rating, 0...10. 0 means unrated.
    var rating: Double
    var favorite: Bool
    var notes: String
    var genres: [String]
    var lastWatched: Date?
    // MARK: Nexep 2.0 fields (all optional for backward-compatible JSON)
    var anilistId: Int?
    var malId: Int?
    var nextEpisodeNumber: Int?
    var nextEpisodeAirDate: Date?
    var lastEpisodeNumber: Int?
    var lastEpisodeAirDate: Date?
    var episodeRuntimeMinutes: Int?
    var reminderSnoozedUntil: Date?
    // MARK: Nexep 2.3 fields (all optional for backward-compatible JSON)
    /// Exact watched episode numbers (absolute numbering), sorted.
    /// Nil in pre-2.3 data: migrated to 1...watchedEpisodes on load.
    var watchedEpisodeNumbers: [Int]?
    /// True when the user set `status` by hand; sync must not
    /// overwrite it (except genuine completion of every episode).
    var statusManuallySet: Bool?
    /// Exact episode set last observed from Stremio. Sync applies
    /// only episodes that are new relative to this baseline, so a
    /// manual correction downwards is never undone by re-syncing
    /// the same Stremio state.
    var lastSyncedStremioEpisodeNumbers: [Int]?
    /// Fingerprint of the Stremio state last processed, used to
    /// skip unchanged items without metadata requests.
    var lastStremioFingerprint: String?
    /// TMDB season breakdown (season 0 specials excluded).
    var seasons: [SeasonInfo]?
    /// Cached per-season AniList/MAL ids from chain resolution.
    var externalSeasonMappings: [ExternalSeasonMapping]?
    /// "anime" / "series" / "movie" (Nexep 3.1). Nil means anime:
    /// every pre-3.1 entry is anime. Legacy pre-3.1 values were
    /// "series" (anime series) / "movie" (anime film) and are
    /// migrated on decode using `isFilmFormat` below.
    var mediaKind: String?
    /// True for a film-format work: an anime film
    /// (`mediaKind == "anime"`) or a live-action movie
    /// (`mediaKind == "movie"`). Optional for backward-compatible
    /// JSON; its absence is exactly how legacy "series"/"movie"
    /// values are recognised and migrated to anime on decode.
    var isFilmFormat: Bool?
    var firstAirYear: Int?
    var englishTitle: String?
    /// True after the user corrected the TMDB match by hand; sync
    /// then updates progress only, never identity metadata.
    var matchManuallyCorrected: Bool?
    /// Fingerprints of the last successful AniList/MAL upload, so
    /// unchanged entries are skipped next time.
    var lastAniListUploadFingerprint: String?
    var lastMALUploadFingerprint: String?
    // MARK: Nexep 2.4 fields (all optional for backward-compatible JSON)
    /// True when the user hid this entry from tracking: excluded
    /// from stale reminders, notifications, automatic Stremio /
    /// AniList / MAL sync and next-episode refresh. Progress is
    /// kept untouched; only the Stremio baseline/fingerprint move.
    var hiddenFromTracking: Bool?
    /// Episodes the user explicitly un-watched by hand (Nexep 2.6).
    /// Stremio sync never re-adds these, even on a full resync, so
    /// a manual correction downwards survives every merge path.
    var manuallyRemovedEpisodeNumbers: [Int]?
    /// Next/last episodes with air dates (absolute numbering),
    /// sorted by air date, deduplicated by episode. May include
    /// the most recently aired episode; filter by date for
    /// strictly-future episodes.
    var upcomingEpisodes: [UpcomingEpisode]?
    /// Season-0 specials count (Nexep 2.7), kept apart from
    /// `seasons` so absolute numbering/mapping never shifts.
    var specialsEpisodeCount: Int?
    /// Arabic title from TMDB ar-SA when it differs (Nexep 2.8).
    /// `title` holds the currently preferred display title;
    /// englishTitle/originalTitle/arabicTitle keep the variants
    /// so the title-language setting can switch without refetch.
    var arabicTitle: String?
    /// User's own per-episode ratings (Nexep 4.6), keyed by
    /// absolute episode number as string, 0...10. Optional for
    /// backward-compatible JSON; sync never touches it.
    var episodeRatings: [String: Double]?

    init(
        id: UUID = UUID(),
        tmdbId: Int? = nil,
        imdbId: String? = nil,
        stremioId: String? = nil,
        title: String,
        originalTitle: String = "",
        posterPath: String? = nil,
        overview: String = "",
        totalEpisodes: Int = 0,
        watchedEpisodes: Int = 0,
        status: WatchStatus = .plan,
        rating: Double = 0,
        favorite: Bool = false,
        notes: String = "",
        genres: [String] = [],
        lastWatched: Date? = nil,
        anilistId: Int? = nil,
        malId: Int? = nil,
        nextEpisodeNumber: Int? = nil,
        nextEpisodeAirDate: Date? = nil,
        lastEpisodeNumber: Int? = nil,
        lastEpisodeAirDate: Date? = nil,
        episodeRuntimeMinutes: Int? = nil,
        reminderSnoozedUntil: Date? = nil,
        watchedEpisodeNumbers: [Int]? = nil,
        statusManuallySet: Bool? = nil,
        lastSyncedStremioEpisodeNumbers: [Int]? = nil,
        lastStremioFingerprint: String? = nil,
        seasons: [SeasonInfo]? = nil,
        externalSeasonMappings: [ExternalSeasonMapping]? = nil,
        mediaKind: String? = nil,
        isFilmFormat: Bool? = nil,
        firstAirYear: Int? = nil,
        englishTitle: String? = nil,
        matchManuallyCorrected: Bool? = nil,
        lastAniListUploadFingerprint: String? = nil,
        lastMALUploadFingerprint: String? = nil,
        hiddenFromTracking: Bool? = nil,
        manuallyRemovedEpisodeNumbers: [Int]? = nil,
        upcomingEpisodes: [UpcomingEpisode]? = nil,
        specialsEpisodeCount: Int? = nil,
        arabicTitle: String? = nil,
        episodeRatings: [String: Double]? = nil
    ) {
        self.id = id
        self.tmdbId = tmdbId
        self.imdbId = imdbId
        self.stremioId = stremioId
        self.title = title
        self.originalTitle = originalTitle
        self.posterPath = posterPath
        self.overview = overview
        self.totalEpisodes = max(0, totalEpisodes)
        self.watchedEpisodes = max(0, watchedEpisodes)
        self.status = status
        self.rating = min(10, max(0, rating))
        self.favorite = favorite
        self.notes = notes
        self.genres = genres
        self.lastWatched = lastWatched
        self.anilistId = anilistId
        self.malId = malId
        self.nextEpisodeNumber = nextEpisodeNumber
        self.nextEpisodeAirDate = nextEpisodeAirDate
        self.lastEpisodeNumber = lastEpisodeNumber
        self.lastEpisodeAirDate = lastEpisodeAirDate
        self.episodeRuntimeMinutes = episodeRuntimeMinutes
        self.reminderSnoozedUntil = reminderSnoozedUntil
        self.watchedEpisodeNumbers = watchedEpisodeNumbers
        self.statusManuallySet = statusManuallySet
        self.lastSyncedStremioEpisodeNumbers = lastSyncedStremioEpisodeNumbers
        self.lastStremioFingerprint = lastStremioFingerprint
        self.seasons = seasons
        self.externalSeasonMappings = externalSeasonMappings
        self.mediaKind = mediaKind
        // New-code invariant: a live-action movie is always film
        // format, a live-action series never is. Anime entries
        // pass isFilmFormat explicitly (film vs series).
        if mediaKind == MediaKind.movie.rawValue {
            self.isFilmFormat = true
        } else if mediaKind == MediaKind.series.rawValue {
            self.isFilmFormat = false
        } else {
            self.isFilmFormat = isFilmFormat
        }
        self.firstAirYear = firstAirYear
        self.englishTitle = englishTitle
        self.matchManuallyCorrected = matchManuallyCorrected
        self.lastAniListUploadFingerprint = lastAniListUploadFingerprint
        self.lastMALUploadFingerprint = lastMALUploadFingerprint
        self.hiddenFromTracking = hiddenFromTracking
        self.manuallyRemovedEpisodeNumbers = manuallyRemovedEpisodeNumbers
        self.upcomingEpisodes = upcomingEpisodes
        self.specialsEpisodeCount = specialsEpisodeCount
        self.arabicTitle = arabicTitle
        self.episodeRatings = episodeRatings
        normalizeProgress()
    }

    enum CodingKeys: String, CodingKey {
        case id, tmdbId, imdbId, stremioId, title, originalTitle
        case posterPath, overview, totalEpisodes, watchedEpisodes
        case status, rating, favorite, notes, genres, lastWatched
        case anilistId, malId, nextEpisodeNumber, nextEpisodeAirDate
        case lastEpisodeNumber, lastEpisodeAirDate
        case episodeRuntimeMinutes, reminderSnoozedUntil
        case watchedEpisodeNumbers, statusManuallySet
        case lastSyncedStremioEpisodeNumbers, lastStremioFingerprint
        case seasons, externalSeasonMappings, mediaKind, isFilmFormat
        case firstAirYear, englishTitle, matchManuallyCorrected
        case lastAniListUploadFingerprint, lastMALUploadFingerprint
        case hiddenFromTracking, manuallyRemovedEpisodeNumbers, upcomingEpisodes
        case specialsEpisodeCount, arabicTitle, episodeRatings
    }

    /// Tolerant decoding: every field falls back to a safe default
    /// and unknown statuses become `.plan`, so one new/renamed field
    /// in a future version can never make the whole list unreadable.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        tmdbId = try container.decodeIfPresent(Int.self, forKey: .tmdbId)
        imdbId = try container.decodeIfPresent(String.self, forKey: .imdbId)
        stremioId = try container.decodeIfPresent(String.self, forKey: .stremioId)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "بدون عنوان"
        originalTitle = try container.decodeIfPresent(String.self, forKey: .originalTitle) ?? ""
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
        overview = try container.decodeIfPresent(String.self, forKey: .overview) ?? ""
        totalEpisodes = max(0, try container.decodeIfPresent(Int.self, forKey: .totalEpisodes) ?? 0)
        watchedEpisodes = max(0, try container.decodeIfPresent(Int.self, forKey: .watchedEpisodes) ?? 0)
        let rawStatus = try container.decodeIfPresent(String.self, forKey: .status)
        status = rawStatus.flatMap(WatchStatus.init(rawValue:)) ?? .plan
        rating = min(10, max(0, try container.decodeIfPresent(Double.self, forKey: .rating) ?? 0))
        favorite = try container.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        notes = try container.decodeIfPresent(String.self, forKey: .notes) ?? ""
        genres = try container.decodeIfPresent([String].self, forKey: .genres) ?? []
        lastWatched = try container.decodeIfPresent(Date.self, forKey: .lastWatched)
        anilistId = try container.decodeIfPresent(Int.self, forKey: .anilistId)
        malId = try container.decodeIfPresent(Int.self, forKey: .malId)
        nextEpisodeNumber = try container.decodeIfPresent(Int.self, forKey: .nextEpisodeNumber)
        nextEpisodeAirDate = try container.decodeIfPresent(Date.self, forKey: .nextEpisodeAirDate)
        lastEpisodeNumber = try container.decodeIfPresent(Int.self, forKey: .lastEpisodeNumber)
        lastEpisodeAirDate = try container.decodeIfPresent(Date.self, forKey: .lastEpisodeAirDate)
        episodeRuntimeMinutes = try container.decodeIfPresent(Int.self, forKey: .episodeRuntimeMinutes)
        reminderSnoozedUntil = try container.decodeIfPresent(Date.self, forKey: .reminderSnoozedUntil)
        watchedEpisodeNumbers = try container.decodeIfPresent([Int].self, forKey: .watchedEpisodeNumbers)
        statusManuallySet = try container.decodeIfPresent(Bool.self, forKey: .statusManuallySet)
        lastSyncedStremioEpisodeNumbers = try container.decodeIfPresent(
            [Int].self, forKey: .lastSyncedStremioEpisodeNumbers)
        lastStremioFingerprint = try container.decodeIfPresent(String.self, forKey: .lastStremioFingerprint)
        seasons = try container.decodeIfPresent([SeasonInfo].self, forKey: .seasons)
        externalSeasonMappings = try container.decodeIfPresent(
            [ExternalSeasonMapping].self, forKey: .externalSeasonMappings)
        // Nexep 3.1 migration: pre-3.1 mediaKind meant format
        // ("series" = anime series, "movie" = anime film) and
        // isFilmFormat did not exist. New entries always store
        // isFilmFormat for series/movie kinds, so a legacy value
        // without it is anime, preserving the film distinction.
        let rawMediaKind = try container.decodeIfPresent(String.self, forKey: .mediaKind)
        let storedFilmFormat = try container.decodeIfPresent(Bool.self, forKey: .isFilmFormat)
        if storedFilmFormat == nil {
            switch rawMediaKind {
            case "movie":
                mediaKind = MediaKind.anime.rawValue
                isFilmFormat = true
            case "series":
                mediaKind = MediaKind.anime.rawValue
                isFilmFormat = false
            default:
                mediaKind = rawMediaKind
                isFilmFormat = nil
            }
        } else {
            mediaKind = rawMediaKind
            isFilmFormat = storedFilmFormat
        }
        firstAirYear = try container.decodeIfPresent(Int.self, forKey: .firstAirYear)
        englishTitle = try container.decodeIfPresent(String.self, forKey: .englishTitle)
        matchManuallyCorrected = try container.decodeIfPresent(Bool.self, forKey: .matchManuallyCorrected)
        lastAniListUploadFingerprint = try container.decodeIfPresent(String.self, forKey: .lastAniListUploadFingerprint)
        lastMALUploadFingerprint = try container.decodeIfPresent(String.self, forKey: .lastMALUploadFingerprint)
        hiddenFromTracking = try container.decodeIfPresent(Bool.self, forKey: .hiddenFromTracking)
        manuallyRemovedEpisodeNumbers = try container.decodeIfPresent(
            [Int].self, forKey: .manuallyRemovedEpisodeNumbers)
        upcomingEpisodes = try container.decodeIfPresent([UpcomingEpisode].self, forKey: .upcomingEpisodes)
        specialsEpisodeCount = try container.decodeIfPresent(Int.self, forKey: .specialsEpisodeCount)
        arabicTitle = try container.decodeIfPresent(String.self, forKey: .arabicTitle)
        episodeRatings = try container.decodeIfPresent(
            [String: Double].self, forKey: .episodeRatings)
        normalizeProgress()
    }

    /// Convenience for the optional 2.4 flag.
    var isHiddenFromTracking: Bool { hiddenFromTracking == true }

    /// True when a title is mostly Japanese kana/kanji (TMDB
    /// ar-SA falls back to the original Japanese name when no
    /// Arabic name exists — the user wants English instead).
    static func looksJapanese(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) || (0x4E00...0x9FFF).contains(v) {
                return true
            }
        }
        return false
    }

    static func looksArabic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
    }

    /// Preferred display title for a title-language setting
    /// ("english" default / "arabic" / "original"), falling back
    /// through the stored variants and never preferring a
    /// Japanese title over a Latin one in English mode.
    func preferredTitle(language: String) -> String {
        func clean(_ value: String?) -> String? {
            guard let value else { return nil }
            let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        // An englishTitle polluted with Arabic/Japanese (older
        // sync paths accepted any non-Japanese name) is not
        // English and must not win in English mode (Nexep 3.0).
        let storedEnglish = clean(englishTitle).flatMap {
            Self.looksJapanese($0) || Self.looksArabic($0) ? nil : $0
        }
        let english = storedEnglish
            ?? (Self.looksJapanese(title) || Self.looksArabic(title) ? nil : clean(title))
        let arabic = clean(arabicTitle)
            ?? (Self.looksArabic(title) ? clean(title) : nil)
        let original = clean(originalTitle)
        switch language {
        case "arabic":
            return arabic ?? english ?? clean(title) ?? "بدون عنوان"
        case "original":
            return original ?? english ?? clean(title) ?? "بدون عنوان"
        default:
            return english ?? arabic ?? clean(title) ?? "بدون عنوان"
        }
    }

    /// Subtitle under the display title, or nil. In English mode
    /// a Japanese/Arabic original is never shown under an English
    /// title (the user asked for English names, Nexep 3.0); in
    /// Arabic/original mode the other variant may show.
    func displaySubtitle(language: String) -> String? {
        let main = preferredTitle(language: language)
        func clean(_ value: String?) -> String? {
            let t = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.isEmpty || t == main ? nil : t
        }
        switch language {
        case "arabic":
            return clean(englishTitle).flatMap {
                Self.looksArabic($0) || Self.looksJapanese($0) ? nil : $0
            }
        case "original":
            return clean(englishTitle).flatMap {
                Self.looksArabic($0) || Self.looksJapanese($0) ? nil : $0
            } ?? clean(arabicTitle)
        default:
            // English main title: no Japanese/Arabic subtitle.
            return nil
        }
    }

    /// The exact watched set. Pre-2.3 entries (nil numbers) migrate
    /// to 1...watchedEpisodes, the only assumption the old
    /// single-number progress allows.
    var watchedSet: Set<Int> {
        if let watchedEpisodeNumbers {
            return Set(watchedEpisodeNumbers.filter { $0 > 0 })
        }
        return watchedEpisodes > 0 ? Set(1...watchedEpisodes) : []
    }

    /// Effective work kind; nil/unknown stored values are anime,
    /// so every pre-3.1 entry stays anime unless classified.
    var effectiveKind: MediaKind {
        mediaKind.flatMap(MediaKind.init(rawValue:)) ?? .anime
    }

    var isAnime: Bool { effectiveKind == .anime }

    /// Film-format work (anime film or live-action movie): one
    /// "episode", a runtime instead of an episode list. This is
    /// the pre-3.1 `isMovie` meaning, preserved for anime films.
    var isMovie: Bool {
        effectiveKind == .movie || isFilmFormat == true
    }

    /// Display label for the kind, distinguishing anime films.
    var kindLabel: String {
        if effectiveKind == .anime, isMovie { return "فيلم أنمي" }
        return effectiveKind.label
    }

    /// Highest watched episode number, if any.
    var lastWatchedEpisode: Int? { watchedSet.max() }

    /// Keeps `watchedEpisodeNumbers` sorted/unique/in-range and
    /// `watchedEpisodes` equal to its count. Call after any direct
    /// mutation of progress fields.
    mutating func normalizeProgress() {
        totalEpisodes = max(0, totalEpisodes)
        var set = watchedSet
        if totalEpisodes > 0 {
            set = set.filter { $0 <= totalEpisodes }
        }
        watchedEpisodeNumbers = set.sorted()
        watchedEpisodes = set.count
        if let baseline = lastSyncedStremioEpisodeNumbers {
            lastSyncedStremioEpisodeNumbers = Array(Set(baseline.filter { $0 > 0 })).sorted()
        }
        if let removed = manuallyRemovedEpisodeNumbers {
            let cleaned = Array(Set(removed.filter { $0 > 0 && !set.contains($0) })).sorted()
            manuallyRemovedEpisodeNumbers = cleaned.isEmpty ? nil : cleaned
        }
        upcomingEpisodes = Self.normalizedUpcoming(upcomingEpisodes)
    }

    /// Sorted by air date, deduplicated by episode (earliest date
    /// wins), invalid episodes dropped, capped. Nil when empty so
    /// pre-2.4 JSON round-trips unchanged.
    static func normalizedUpcoming(_ episodes: [UpcomingEpisode]?) -> [UpcomingEpisode]? {
        guard let episodes, !episodes.isEmpty else { return nil }
        var earliestByEpisode: [Int: Date] = [:]
        for item in episodes where item.episode > 0 && item.airDate > .distantPast {
            if let existing = earliestByEpisode[item.episode] {
                earliestByEpisode[item.episode] = min(existing, item.airDate)
            } else {
                earliestByEpisode[item.episode] = item.airDate
            }
        }
        let normalized = earliestByEpisode
            .map { UpcomingEpisode(episode: $0.key, airDate: $0.value) }
            .sorted {
                if $0.airDate != $1.airDate { return $0.airDate < $1.airDate }
                return $0.episode < $1.episode
            }
        let capped = Array(normalized.prefix(16))
        return capped.isEmpty ? nil : capped
    }

    mutating func setWatchedSet(_ set: Set<Int>) {
        watchedEpisodeNumbers = Array(set)
        normalizeProgress()
    }

    /// `posterPath` may be a TMDB path ("/abc.jpg") or a full URL
    /// (Cinemeta / Stremio posters).
    var posterURL: URL? {
        guard let posterPath, !posterPath.isEmpty else { return nil }
        if posterPath.hasPrefix("http://") || posterPath.hasPrefix("https://") {
            return URL(string: posterPath)
        }
        let path = posterPath.hasPrefix("/") ? posterPath : "/" + posterPath
        return URL(string: "https://image.tmdb.org/t/p/w500" + path)
    }

    var progressFraction: Double {
        guard totalEpisodes > 0 else { return 0 }
        return min(1, Double(watchedEpisodes) / Double(totalEpisodes))
    }

    /// True when marked completed, or every known episode is watched.
    /// With per-episode progress, watching {1,2,5} of 5 is not
    /// finished: episodes 3 and 4 are still missing.
    var isFinished: Bool {
        if status == .completed { return true }
        guard totalEpisodes > 0 else { return false }
        return (1...totalEpisodes).allSatisfy { watchedSet.contains($0) }
    }

    /// Smallest episode number not watched yet (the gap-aware
    /// "next episode"), or nil when every known episode is watched.
    var nextEpisodeToWatch: Int? {
        if status == .completed { return nil }
        var episode = 1
        while watchedSet.contains(episode) {
            episode += 1
        }
        if totalEpisodes > 0, episode > totalEpisodes {
            return nil
        }
        return episode
    }

    /// Most recent activity: last watch or a snoozed stale reminder,
    /// whichever is later.
    var lastActivityDate: Date? {
        switch (lastWatched, reminderSnoozedUntil) {
        case let (watched?, snoozed?):
            return max(watched, snoozed)
        case let (watched?, nil):
            return watched
        case let (nil, snoozed?):
            return snoozed
        case (nil, nil):
            return nil
        }
    }

    /// Watching, with no activity for 14+ days. An entry that was
    /// never watched (no `lastWatched`) is not stale.
    var isStale: Bool { isStale(afterDays: 14) }

    func isStale(afterDays days: Int) -> Bool {
        guard days > 0, status == .watching, lastWatched != nil,
              let lastActivityDate else { return false }
        return Date().timeIntervalSince(lastActivityDate) >= Double(days) * 24 * 60 * 60
    }

    /// Whole calendar days since the last watch, or nil if never watched.
    var daysSinceLastWatched: Int? {
        guard let lastWatched else { return nil }
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: lastWatched),
            to: calendar.startOfDay(for: Date())
        ).day ?? 0
        return max(0, days)
    }
}

// MARK: - Watch history

/// Where a watched-episode record came from.
enum WatchSource: String, Codable, CaseIterable {
    case manual
    case stremio
    case sync
    case imported

    var label: String {
        switch self {
        case .manual: return "يدوي"
        case .stremio: return "Stremio"
        case .sync: return "مزامنة"
        case .imported: return "مستورد"
        }
    }
}

/// One watched episode, for history and statistics.
struct WatchEvent: Codable, Identifiable, Equatable {
    var id: UUID
    var entryId: UUID
    var episode: Int
    var date: Date
    var source: WatchSource
    var durationMinutes: Int?
    /// Imported historical progress (first sync / friend import):
    /// excluded from week/streak/hours statistics so importing a
    /// library does not inflate current activity.
    var isHistorical: Bool?

    init(
        id: UUID = UUID(),
        entryId: UUID,
        episode: Int,
        date: Date = Date(),
        source: WatchSource = .manual,
        durationMinutes: Int? = nil,
        isHistorical: Bool? = nil
    ) {
        self.id = id
        self.entryId = entryId
        self.episode = episode
        self.date = date
        self.source = source
        self.durationMinutes = durationMinutes
        self.isHistorical = isHistorical
    }

    enum CodingKeys: String, CodingKey {
        case id, entryId, episode, date, source, durationMinutes, isHistorical
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        entryId = try container.decode(UUID.self, forKey: .entryId)
        episode = try container.decode(Int.self, forKey: .episode)
        date = try container.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        let rawSource = try container.decodeIfPresent(String.self, forKey: .source)
        source = rawSource.flatMap(WatchSource.init(rawValue:)) ?? .manual
        durationMinutes = try container.decodeIfPresent(Int.self, forKey: .durationMinutes)
        isHistorical = try container.decodeIfPresent(Bool.self, forKey: .isHistorical)
    }
}

/// A shareable export of the whole list.
struct SharedListExport: Codable {
    var version: Int
    var exportedAt: Date
    var entries: [AnimeEntry]
    var ownerName: String?

    init(version: Int = 1, exportedAt: Date = Date(), entries: [AnimeEntry], ownerName: String? = nil) {
        self.version = version
        self.exportedAt = exportedAt
        self.entries = entries
        self.ownerName = ownerName
    }
}

/// Full private backup (Nexep 2.4): entries plus the watch-event
/// history. Unlike `SharedListExport` this keeps ratings, hidden
/// flags and sync baselines, so it is for the user's own restore,
/// not for sharing. `kind` distinguishes it from a shared list on
/// restore; older/hand-made files without it are still accepted
/// when they carry `watchEvents`.
struct BackupFile: Codable {
    var kind: String?
    var version: Int
    var exportedAt: Date
    var entries: [AnimeEntry]
    var watchEvents: [WatchEvent]?
    var ownerName: String?

    init(
        kind: String? = "anitr-backup",
        version: Int = 2,
        exportedAt: Date = Date(),
        entries: [AnimeEntry],
        watchEvents: [WatchEvent]? = nil,
        ownerName: String? = nil
    ) {
        self.kind = kind
        self.version = version
        self.exportedAt = exportedAt
        self.entries = entries
        self.watchEvents = watchEvents
        self.ownerName = ownerName
    }

    enum CodingKeys: String, CodingKey {
        case kind, version, exportedAt, entries, watchEvents, ownerName
    }

    /// Tolerant decoding, mirroring `AnimeEntry`: missing fields
    /// fall back to safe defaults instead of failing the restore.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        entries = try container.decodeIfPresent([AnimeEntry].self, forKey: .entries) ?? []
        watchEvents = try container.decodeIfPresent([WatchEvent].self, forKey: .watchEvents)
        ownerName = try container.decodeIfPresent(String.self, forKey: .ownerName)
    }
}

/// «الحلقة القادمة» summary written as JSON for a future widget
/// (App Group suite `group.com.ghazoul.animetracker`, key
/// `widgetNextEpisodeJSON`; see Store.updateWidgetSummary).
/// Dates are ISO8601 in the stored JSON.
struct WidgetNextEpisodeSummary: Codable, Equatable {
    var entryId: String
    var title: String
    var episode: Int?
    var airDate: Date?
    /// Raw stored poster value (TMDB path or full URL).
    var posterPath: String?
    /// Ready-to-load poster URL string, when derivable.
    var posterURL: String?
    var updatedAt: Date
    // Nexep 2.9 (optional, backward compatible): «أكمل المشاهدة»
    // fallback + streak for home/lock-screen widgets.
    var continueTitle: String? = nil
    var continueEpisode: Int? = nil
    var streakDays: Int? = nil
}

/// AniList/MyAnimeList progress higher than local (Nexep 2.9),
/// surfaced for an explicit adopt/keep decision instead of a
/// silent merge. Adopting never re-adds manually removed episodes.
struct ProgressConflict: Identifiable, Equatable {
    var entryId: UUID
    var title: String
    var service: String
    var localProgress: Int
    var remoteProgress: Int
    var id: String { "\(entryId.uuidString)-\(service)-\(remoteProgress)" }
}


/// One smart recommendation (Nexep 2.5), from TMDB recommendations
/// for a highly rated entry or AniList recommendations. Cached as
/// JSON in UserDefaults; `id` is "tmdb:<id>" or "anilist:<id>" so
/// «مو مهتم» dismissals survive relaunches.
struct Recommendation: Codable, Identifiable, Equatable {
    var id: String
    var tmdbId: Int?
    var anilistId: Int?
    var malId: Int?
    var title: String
    var originalTitle: String
    var englishTitle: String?
    /// TMDB poster path ("/abc.jpg") or a full URL (AniList).
    var posterPath: String?
    var overview: String
    var genres: [String]
    var year: Int?
    var voteAverage: Double?
    var totalEpisodes: Int
    /// "anime" / "series" / "movie" (Nexep 3.1); cached pre-3.1
    /// values "series"/"movie" meant anime series/film and are
    /// interpreted as anime when added (see Store).
    var mediaKind: String?
    var isFilmFormat: Bool? = nil
    /// Arabic explanation, e.g. «لأنك قيّمت X عاليًا».
    var reason: String
    var score: Double

    var posterURL: URL? {
        guard let posterPath, !posterPath.isEmpty else { return nil }
        if posterPath.hasPrefix("http://") || posterPath.hasPrefix("https://") {
            return URL(string: posterPath)
        }
        let path = posterPath.hasPrefix("/") ? posterPath : "/" + posterPath
        return URL(string: "https://image.tmdb.org/t/p/w500" + path)
    }
}

// MARK: - Date parsing (Stremio / Cinemeta send ISO8601 strings)

enum ISO8601DateParser {
    private static let withFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parse(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        return withFractional.date(from: string) ?? plain.date(from: string)
    }
}

// MARK: - Flexible decoding helpers

/// Decodes a value that may arrive as a Bool, an Int (0/1) or a String.
struct FlexibleBool: Decodable, Equatable {
    var value: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int.self) {
            value = int != 0
        } else if let string = try? container.decode(String.self) {
            value = ["true", "1", "yes"].contains(string.lowercased())
        } else {
            value = false
        }
    }
}

/// Decodes a value that may arrive as a String or a number.
struct FlexibleString: Decodable, Equatable {
    var value: String

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            value = string
        } else if let int = try? container.decode(Int.self) {
            value = String(int)
        } else if let double = try? container.decode(Double.self) {
            value = String(Int(double))
        } else {
            value = ""
        }
    }
}

/// Decodes a value that may arrive as a single String or an array of Strings.
struct FlexibleStringArray: Decodable, Equatable {
    var value: [String]

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let array = try? container.decode([String].self) {
            value = array
        } else if let single = try? container.decode(String.self), !single.isEmpty {
            value = [single]
        } else {
            value = []
        }
    }
}

// MARK: - TMDB models

struct TMDBListResponse: Decodable {
    var page: Int
    var results: [TMDBShow]
    var totalPages: Int
    var totalResults: Int

    enum CodingKeys: String, CodingKey {
        case page
        case results
        case totalPages = "total_pages"
        case totalResults = "total_results"
    }
}

/// One TMDB list result, unified across TV and movie payloads
/// (Nexep 3.1): TV uses name/first_air_date, movies use
/// title/release_date, and search/multi adds media_type.
struct TMDBShow: Codable, Identifiable, Equatable {
    var id: Int
    var name: String?
    var originalName: String?
    var originalLanguage: String?
    var overview: String?
    var posterPath: String?
    var backdropPath: String?
    var firstAirDate: String?
    var genreIds: [Int]?
    var voteAverage: Double?
    var popularity: Double?
    var title: String?
    var originalTitle: String?
    var releaseDate: String?
    /// "tv" / "movie" from search/multi; nil on discover/search
    /// endpoints where the endpoint itself implies the type.
    var mediaType: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case originalName = "original_name"
        case originalLanguage = "original_language"
        case overview
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case firstAirDate = "first_air_date"
        case genreIds = "genre_ids"
        case voteAverage = "vote_average"
        case popularity
        case title
        case originalTitle = "original_title"
        case releaseDate = "release_date"
        case mediaType = "media_type"
    }

    var backdropURL: URL? {
        guard let backdropPath, !backdropPath.isEmpty else { return nil }
        let path = backdropPath.hasPrefix("/") ? backdropPath : "/" + backdropPath
        return URL(string: "https://image.tmdb.org/t/p/w780" + path)
    }

    var displayTitle: String {
        if let name, !name.isEmpty { return name }
        if let title, !title.isEmpty { return title }
        return originalName ?? originalTitle ?? "بدون عنوان"
    }

    var originalDisplayTitle: String {
        originalName ?? originalTitle ?? ""
    }

    var year: String? {
        let date = firstAirDate ?? releaseDate
        guard let date, date.count >= 4 else { return nil }
        return String(date.prefix(4))
    }

    /// Japanese animation (genre 16 + original language ja):
    /// the same rule Stremio sync has always used for anime.
    var isJapaneseAnimation: Bool {
        (genreIds ?? []).contains(16) && originalLanguage == "ja"
    }

    /// True when this result is a film (movie payload), as
    /// opposed to a TV series. Discover/search callers that hit
    /// a movie endpoint set `mediaType` when TMDB omits it.
    var isFilmResult: Bool { mediaType == "movie" }

    /// Classified kind: Japanese animation is anime (series or
    /// film), other films are movies, other TV is series.
    var inferredKind: MediaKind {
        if isJapaneseAnimation { return .anime }
        return isFilmResult ? .movie : .series
    }

    /// Stable identity across the TV/movie id spaces, which
    /// overlap numerically on TMDB.
    var kindScopedId: String { "\(isFilmResult ? "movie" : "tv")-\(id)" }

    var posterURL: URL? {
        guard let posterPath, !posterPath.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w500" + posterPath)
    }
}

struct TMDBGenre: Codable, Equatable {
    var id: Int
    var name: String
}

/// TMDB production company («المنتجون», Nexep 2.8).
struct TMDBCompany: Codable, Equatable {
    var id: Int?
    var name: String?
    var logoPath: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case logoPath = "logo_path"
    }
}

/// TMDB created_by entry («صانع العمل», Nexep 2.8).
struct TMDBCreator: Codable, Equatable {
    var id: Int?
    var name: String?
    var profilePath: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case profilePath = "profile_path"
    }
}

/// TMDB credits: cast (character + voice actor) and crew
/// (director / original creator), Nexep 2.8 fallback source.
struct TMDBCredits: Codable, Equatable {
    struct CastMember: Codable, Equatable {
        var name: String?
        var character: String?
        var profilePath: String?
        var order: Int?

        enum CodingKeys: String, CodingKey {
            case name
            case character
            case profilePath = "profile_path"
            case order
        }
    }

    struct CrewMember: Codable, Equatable {
        var name: String?
        var job: String?
        var department: String?
    }

    var cast: [CastMember]?
    var crew: [CrewMember]?
}

struct TMDBDetails: Codable, Identifiable, Equatable {
    var id: Int
    var name: String?
    var originalName: String?
    var originalLanguage: String?
    var overview: String?
    var posterPath: String?
    var backdropPath: String?
    var backdropURL: URL? {
        guard let backdropPath, !backdropPath.isEmpty else { return nil }
        let path = backdropPath.hasPrefix("/") ? backdropPath : "/" + backdropPath
        return URL(string: "https://image.tmdb.org/t/p/w780" + path)
    }
    var firstAirDate: String?
    var genres: [TMDBGenre]?
    var numberOfEpisodes: Int?
    var numberOfSeasons: Int?
    var voteAverage: Double?
    var status: String?
    var nextEpisodeToAir: TMDBEpisode?
    var lastEpisodeToAir: TMDBEpisode?
    var episodeRunTime: [Int]?
    var seasons: [TMDBSeason]?
    var runtime: Int?
    /// English name merged in by TMDBService for AniList/MAL
    /// matching; not part of the TMDB payload itself.
    var englishName: String?
    /// Movie payloads use title/original_title/release_date.
    var title: String?
    var originalTitle: String?
    var releaseDate: String?
    /// Production companies / creators («معلومات العمل», 2.8).
    /// Optional so older cached details still decode.
    var productionCompanies: [TMDBCompany]?
    var createdBy: [TMDBCreator]?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case originalName = "original_name"
        case originalLanguage = "original_language"
        case overview
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case firstAirDate = "first_air_date"
        case genres
        case numberOfEpisodes = "number_of_episodes"
        case numberOfSeasons = "number_of_seasons"
        case voteAverage = "vote_average"
        case status
        case nextEpisodeToAir = "next_episode_to_air"
        case lastEpisodeToAir = "last_episode_to_air"
        case episodeRunTime = "episode_run_time"
        case seasons
        case runtime
        case englishName = "english_name"
        case title
        case originalTitle = "original_title"
        case releaseDate = "release_date"
        case productionCompanies = "production_companies"
        case createdBy = "created_by"
    }

    /// Season breakdown for absolute-episode mapping, specials
    /// (season 0) excluded, empty seasons dropped.
    var seasonInfos: [SeasonInfo] {
        (seasons ?? [])
            .filter { ($0.seasonNumber ?? 0) > 0 && ($0.episodeCount ?? 0) > 0 }
            .sorted { ($0.seasonNumber ?? 0) < ($1.seasonNumber ?? 0) }
            .map {
                SeasonInfo(
                    seasonNumber: $0.seasonNumber ?? 0,
                    episodeCount: $0.episodeCount ?? 0,
                    name: $0.name,
                    airDate: $0.airDate,
                    posterPath: $0.posterPath
                )
            }
    }

    /// Season-0 specials episode count, if TMDB reports one.
    var specialsEpisodeCount: Int? {
        let count = (seasons ?? [])
            .filter { ($0.seasonNumber ?? -1) == 0 }
            .compactMap { $0.episodeCount }
            .reduce(0, +)
        return count > 0 ? count : nil
    }

    var firstAirYear: Int? {
        let date = firstAirDate ?? releaseDate
        guard let date, date.count >= 4 else { return nil }
        return Int(date.prefix(4))
    }

    var displayTitle: String {
        if let name, !name.isEmpty { return name }
        if let title, !title.isEmpty { return title }
        return originalName ?? originalTitle ?? "بدون عنوان"
    }
}

struct TMDBSeason: Codable, Equatable {
    var seasonNumber: Int?
    var episodeCount: Int?
    var name: String?
    var airDate: String?
    var posterPath: String?

    enum CodingKeys: String, CodingKey {
        case seasonNumber = "season_number"
        case episodeCount = "episode_count"
        case name
        case airDate = "air_date"
        case posterPath = "poster_path"
    }
}

/// TMDB's `next_episode_to_air` / `last_episode_to_air` object.
struct TMDBEpisode: Codable, Equatable {
    var episodeNumber: Int?
    var seasonNumber: Int?
    var airDate: String?
    var name: String?

    enum CodingKeys: String, CodingKey {
        case episodeNumber = "episode_number"
        case seasonNumber = "season_number"
        case airDate = "air_date"
        case name
    }

    /// `airDate` ("yyyy-MM-dd") as a local-midnight date.
    var airDateValue: Date? {
        guard let airDate, !airDate.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: airDate)
    }
}

/// TMDB season details (`/tv/{id}/season/{n}`, Nexep 2.9):
/// per-episode stills/titles/dates/runtimes for episode cards.
struct TMDBSeasonDetails: Codable, Equatable {
    var id: Int?
    var name: String?
    var seasonNumber: Int?
    var posterPath: String?
    var episodes: [TMDBEpisodeDetail]?

    enum CodingKeys: String, CodingKey {
        case id, name, episodes
        case seasonNumber = "season_number"
        case posterPath = "poster_path"
    }
}

struct TMDBEpisodeDetail: Codable, Equatable {
    var id: Int?
    var name: String?
    var overview: String?
    var airDate: String?
    var episodeNumber: Int?
    var seasonNumber: Int?
    var stillPath: String?
    var runtime: Int?
    var voteAverage: Double?
    var voteCount: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, overview, runtime
        case voteAverage = "vote_average"
        case voteCount = "vote_count"
        case airDate = "air_date"
        case episodeNumber = "episode_number"
        case seasonNumber = "season_number"
        case stillPath = "still_path"
    }

    var stillURL: URL? {
        guard let stillPath, !stillPath.isEmpty else { return nil }
        let path = stillPath.hasPrefix("/") ? stillPath : "/" + stillPath
        return URL(string: "https://image.tmdb.org/t/p/w500" + path)
    }

    var airDateValue: Date? {
        guard let airDate, !airDate.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: airDate)
    }
}

struct TMDBFindResponse: Codable {
    var tvResults: [TMDBShow]
    var movieResults: [TMDBMovie]?

    enum CodingKeys: String, CodingKey {
        case tvResults = "tv_results"
        case movieResults = "movie_results"
    }
}

struct TMDBMovie: Codable, Identifiable, Equatable {
    var id: Int
    var title: String?
    var originalTitle: String?
    var originalLanguage: String?
    var overview: String?
    var posterPath: String?
    var releaseDate: String?
    var genreIds: [Int]?
    var voteAverage: Double?
    var popularity: Double?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case originalTitle = "original_title"
        case originalLanguage = "original_language"
        case overview
        case posterPath = "poster_path"
        case releaseDate = "release_date"
        case genreIds = "genre_ids"
        case voteAverage = "vote_average"
        case popularity
    }

    var isJapaneseAnimation: Bool {
        (genreIds ?? []).contains(16) && originalLanguage == "ja"
    }

    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return originalTitle ?? "بدون عنوان"
    }

    var releaseYear: Int? {
        guard let releaseDate, releaseDate.count >= 4 else { return nil }
        return Int(releaseDate.prefix(4))
    }
}

// MARK: - TMDB watch providers («وين تشاهده», Nexep 2.7)

struct TMDBWatchProvidersResponse: Codable {
    var id: Int?
    var results: [String: TMDBWatchRegion]?
}

struct TMDBWatchRegion: Codable, Equatable {
    var link: String?
    var flatrate: [TMDBWatchProvider]?
    var rent: [TMDBWatchProvider]?
    var buy: [TMDBWatchProvider]?
    var free: [TMDBWatchProvider]?
    var ads: [TMDBWatchProvider]?

    var isEmpty: Bool {
        (flatrate ?? []).isEmpty && (rent ?? []).isEmpty
            && (buy ?? []).isEmpty && (free ?? []).isEmpty
            && (ads ?? []).isEmpty
    }
}

struct TMDBWatchProvider: Codable, Equatable, Identifiable {
    var providerId: Int
    var providerName: String
    var logoPath: String?
    var displayPriority: Int?

    var id: Int { providerId }

    enum CodingKeys: String, CodingKey {
        case providerId = "provider_id"
        case providerName = "provider_name"
        case logoPath = "logo_path"
        case displayPriority = "display_priority"
    }

    var logoURL: URL? {
        guard let logoPath, !logoPath.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w92" + logoPath)
    }
}

// MARK: - Stremio models

struct StremioLibraryItem: Decodable, Identifiable {
    var id: String
    var name: String?
    var type: String?
    var poster: String?
    var background: String?
    var logo: String?
    var removed: Bool?
    var temp: Bool?
    var state: StremioState?

    enum CodingKeys: String, CodingKey {
        case id = "_id"
        case name
        case type
        case poster
        case background
        case logo
        case removed
        case temp
        case state
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        poster = try container.decodeIfPresent(String.self, forKey: .poster)
        background = try container.decodeIfPresent(String.self, forKey: .background)
        logo = try container.decodeIfPresent(String.self, forKey: .logo)
        removed = try container.decodeIfPresent(FlexibleBool.self, forKey: .removed)?.value
        temp = try container.decodeIfPresent(FlexibleBool.self, forKey: .temp)?.value
        state = try container.decodeIfPresent(StremioState.self, forKey: .state)
    }
}

struct StremioState: Decodable {
    var lastWatched: String?
    var timeWatched: Double?
    var timeOffset: Double?
    var overallTimeWatched: Double?
    var timesWatched: Int?
    var flaggedWatched: Bool?
    var duration: Double?
    var videoId: String?
    /// Watched-episodes bitfield: "{anchorVideoId}:{anchorLength}:{base64 zlib}".
    var watched: String?
    var noNotif: Bool?

    enum CodingKeys: String, CodingKey {
        case lastWatched
        case timeWatched
        case timeOffset
        case overallTimeWatched
        case timesWatched
        case flaggedWatched
        case duration
        case videoId = "video_id"
        case watched
        case noNotif
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lastWatched = try container.decodeIfPresent(String.self, forKey: .lastWatched)
        timeWatched = try container.decodeIfPresent(Double.self, forKey: .timeWatched)
        timeOffset = try container.decodeIfPresent(Double.self, forKey: .timeOffset)
        overallTimeWatched = try container.decodeIfPresent(Double.self, forKey: .overallTimeWatched)
        timesWatched = try container.decodeIfPresent(Int.self, forKey: .timesWatched)
        flaggedWatched = try container.decodeIfPresent(FlexibleBool.self, forKey: .flaggedWatched)?.value
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        videoId = try container.decodeIfPresent(String.self, forKey: .videoId)
        watched = try container.decodeIfPresent(String.self, forKey: .watched)
        noNotif = try container.decodeIfPresent(FlexibleBool.self, forKey: .noNotif)?.value
    }

    var lastWatchedDate: Date? {
        ISO8601DateParser.parse(lastWatched)
    }
}

// MARK: - Cinemeta models

struct CinemetaResponse: Decodable {
    var meta: CinemetaMeta?
}

struct CinemetaMeta: Codable {
    var id: String?
    var name: String?
    var type: String?
    var poster: String?
    var background: String?
    var logo: String?
    var description: String?
    var genres: [String]?
    var country: [String]?
    var releaseInfo: String?
    var imdbRating: String?
    var videos: [CinemetaVideo]?
    var runtime: String?
    var year: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case type
        case poster
        case background
        case logo
        case description
        case genres
        case country
        case releaseInfo
        case imdbRating
        case videos
        case runtime
        case year
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        poster = try container.decodeIfPresent(String.self, forKey: .poster)
        background = try container.decodeIfPresent(String.self, forKey: .background)
        logo = try container.decodeIfPresent(String.self, forKey: .logo)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        genres = try container.decodeIfPresent(FlexibleStringArray.self, forKey: .genres)?.value
        country = try container.decodeIfPresent(FlexibleStringArray.self, forKey: .country)?.value
        releaseInfo = try container.decodeIfPresent(String.self, forKey: .releaseInfo)
        imdbRating = try container.decodeIfPresent(FlexibleString.self, forKey: .imdbRating)?.value
        videos = try container.decodeIfPresent([CinemetaVideo].self, forKey: .videos)
        runtime = try container.decodeIfPresent(FlexibleString.self, forKey: .runtime)?.value
        year = try container.decodeIfPresent(FlexibleString.self, forKey: .year)?.value
    }

    var releaseYear: Int? {
        guard let year else { return nil }
        return Int(year.prefix(4))
    }

    /// Episodes excluding specials (season 0).
    var regularVideos: [CinemetaVideo] {
        (videos ?? []).filter { ($0.season ?? 1) > 0 }
    }

    var isJapaneseAnimation: Bool {
        let genreList = (genres ?? []).map { $0.lowercased() }
        let countryList = (country ?? []).map { $0.lowercased() }
        return genreList.contains("animation")
            && countryList.contains(where: { $0.contains("japan") })
    }

    var isAnimation: Bool {
        (genres ?? []).contains { $0.lowercased() == "animation" }
    }
}

struct CinemetaVideo: Codable, Identifiable {
    var id: String
    var title: String?
    var name: String?
    var season: Int?
    var episode: Int?
    var number: Int?
    var released: String?
    /// Episode thumbnail / overview (Nexep 2.9, optional so old
    /// cached Cinemeta payloads still decode).
    var thumbnail: String?
    var overview: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case name
        case season
        case episode
        case number
        case released
        case thumbnail
        case overview
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(FlexibleString.self, forKey: .id)?.value ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        season = try container.decodeIfPresent(Int.self, forKey: .season)
        episode = try container.decodeIfPresent(Int.self, forKey: .episode)
        number = try container.decodeIfPresent(Int.self, forKey: .number)
        released = try container.decodeIfPresent(String.self, forKey: .released)
        thumbnail = try container.decodeIfPresent(String.self, forKey: .thumbnail)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
    }

    var episodeNumber: Int? {
        episode ?? number
    }
}


/// One line of the sync diagnostic log (Nexep 2.6): what the last
/// Stremio sync did with one item and why, in plain Arabic. Never
/// contains keys, tokens or auth data.
struct SyncDiagnosticEntry: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var date: Date
    var title: String
    var message: String
}
