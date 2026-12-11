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

// MARK: - Library entry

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
    // MARK: Anitr 2.0 fields (all optional for backward-compatible JSON)
    var anilistId: Int?
    var malId: Int?
    var nextEpisodeNumber: Int?
    var nextEpisodeAirDate: Date?
    var lastEpisodeNumber: Int?
    var lastEpisodeAirDate: Date?
    var episodeRuntimeMinutes: Int?
    var reminderSnoozedUntil: Date?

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
        reminderSnoozedUntil: Date? = nil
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
    var isFinished: Bool {
        status == .completed
            || (totalEpisodes > 0 && watchedEpisodes >= totalEpisodes)
    }

    /// The next episode to watch (watched + 1), or nil once finished.
    var nextEpisodeToWatch: Int? {
        isFinished ? nil : watchedEpisodes + 1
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
    var isStale: Bool {
        guard status == .watching, lastWatched != nil,
              let lastActivityDate else { return false }
        return Date().timeIntervalSince(lastActivityDate) >= 14 * 24 * 60 * 60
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

    init(
        id: UUID = UUID(),
        entryId: UUID,
        episode: Int,
        date: Date = Date(),
        source: WatchSource = .manual,
        durationMinutes: Int? = nil
    ) {
        self.id = id
        self.entryId = entryId
        self.episode = episode
        self.date = date
        self.source = source
        self.durationMinutes = durationMinutes
    }
}

/// A shareable export of the whole list.
struct SharedListExport: Codable {
    var version: Int
    var exportedAt: Date
    var entries: [AnimeEntry]

    init(version: Int = 1, exportedAt: Date = Date(), entries: [AnimeEntry]) {
        self.version = version
        self.exportedAt = exportedAt
        self.entries = entries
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

struct TMDBShow: Decodable, Identifiable, Equatable {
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
    }

    var displayTitle: String {
        if let name, !name.isEmpty { return name }
        return originalName ?? "بدون عنوان"
    }

    var year: String? {
        guard let firstAirDate, firstAirDate.count >= 4 else { return nil }
        return String(firstAirDate.prefix(4))
    }

    var posterURL: URL? {
        guard let posterPath, !posterPath.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w500" + posterPath)
    }
}

struct TMDBGenre: Decodable, Equatable {
    var id: Int
    var name: String
}

struct TMDBDetails: Decodable, Identifiable, Equatable {
    var id: Int
    var name: String?
    var originalName: String?
    var originalLanguage: String?
    var overview: String?
    var posterPath: String?
    var firstAirDate: String?
    var genres: [TMDBGenre]?
    var numberOfEpisodes: Int?
    var numberOfSeasons: Int?
    var voteAverage: Double?
    var status: String?
    var nextEpisodeToAir: TMDBEpisode?
    var lastEpisodeToAir: TMDBEpisode?
    var episodeRunTime: [Int]?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case originalName = "original_name"
        case originalLanguage = "original_language"
        case overview
        case posterPath = "poster_path"
        case firstAirDate = "first_air_date"
        case genres
        case numberOfEpisodes = "number_of_episodes"
        case numberOfSeasons = "number_of_seasons"
        case voteAverage = "vote_average"
        case status
        case nextEpisodeToAir = "next_episode_to_air"
        case lastEpisodeToAir = "last_episode_to_air"
        case episodeRunTime = "episode_run_time"
    }

    var displayTitle: String {
        if let name, !name.isEmpty { return name }
        return originalName ?? "بدون عنوان"
    }
}

/// TMDB's `next_episode_to_air` / `last_episode_to_air` object.
struct TMDBEpisode: Decodable, Equatable {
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

struct TMDBFindResponse: Decodable {
    var tvResults: [TMDBShow]

    enum CodingKeys: String, CodingKey {
        case tvResults = "tv_results"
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

struct CinemetaMeta: Decodable {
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
}

struct CinemetaVideo: Decodable, Identifiable {
    var id: String
    var title: String?
    var name: String?
    var season: Int?
    var episode: Int?
    var number: Int?
    var released: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case name
        case season
        case episode
        case number
        case released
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
    }

    var episodeNumber: Int? {
        episode ?? number
    }
}
