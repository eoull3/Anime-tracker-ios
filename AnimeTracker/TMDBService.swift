import Foundation

enum TMDBError: LocalizedError {
    case missingKey
    case invalidKey
    case network(String)
    case server(Int)
    case decoding

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return "أضف مفتاح TMDB API من الإعدادات أولًا."
        case .invalidKey:
            return "مفتاح TMDB غير صالح. تأكد من نسخه كاملًا من حسابك في TMDB."
        case .network(let message):
            return "تعذّر الاتصال بـ TMDB: \(message)"
        case .server(let code):
            return "ردّ TMDB بخطأ (رمز \(code)). حاول مرة أخرى لاحقًا."
        case .decoding:
            return "تعذّرت قراءة بيانات TMDB."
        }
    }
}

/// Thin async client for the TMDB v3 API using the user's own API key.
/// The key is sent as the `api_key` query parameter and never logged.
struct TMDBService {
    private let baseURL = URL(string: "https://api.themoviedb.org")!
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Genre names (Arabic)

    static let genreNames: [Int: String] = [
        16: "أنميشن",
        18: "دراما",
        35: "كوميديا",
        10759: "أكشن ومغامرة",
        10762: "أطفال",
        10763: "أخبار",
        10764: "واقعي",
        10765: "خيال علمي وفانتازيا",
        10766: "مسلسل يومي",
        10767: "حواري",
        10768: "حرب وسياسة",
        80: "جريمة",
        99: "وثائقي",
        9648: "غموض",
        37: "غربي",
        28: "أكشن",
        12: "مغامرة",
        14: "فانتازيا",
        27: "رعب",
        10749: "رومانسي",
        878: "خيال علمي",
        53: "إثارة",
        10752: "حرب"
    ]

    static func genreNames(for ids: [Int]?) -> [String] {
        (ids ?? []).compactMap { genreNames[$0] }
    }

    /// Prefer the Arabic genre names; fall back to TMDB's own names
    /// for ids we do not have a translation for.
    static func genreNames(for genres: [TMDBGenre]?) -> [String] {
        (genres ?? []).map { genreNames[$0.id] ?? $0.name }
    }

    // MARK: - Endpoints

    /// Popular Japanese animation, most popular first.
    /// Falls back to English results if Arabic returns nothing.
    /// (Series/movies expansion is deferred beyond 3.1; only the
    /// optional `mediaKind` structure was prepared in Models.)
    func discoverAnime(apiKey: String, page: Int = 1) async throws -> TMDBListResponse {
        let arabic = try await discover(apiKey: apiKey, page: page, language: "ar-SA")
        if !arabic.results.isEmpty {
            return arabic
        }
        return try await discover(apiKey: apiKey, page: page, language: "en-US")
    }

    private func discover(apiKey: String, page: Int, language: String) async throws -> TMDBListResponse {
        try await fetch(
            path: "/3/discover/tv",
            apiKey: apiKey,
            queryItems: [
                URLQueryItem(name: "with_genres", value: "16"),
                URLQueryItem(name: "with_original_language", value: "ja"),
                URLQueryItem(name: "sort_by", value: "popularity.desc"),
                URLQueryItem(name: "language", value: language),
                URLQueryItem(name: "include_adult", value: "false"),
                URLQueryItem(name: "page", value: String(max(1, page)))
            ]
        )
    }

    /// Search TV shows, keeping only Japanese animation.
    /// Falls back to English if the Arabic search finds no anime.
    func searchAnime(apiKey: String, query: String, page: Int = 1) async throws -> TMDBListResponse {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return TMDBListResponse(page: 1, results: [], totalPages: 1, totalResults: 0)
        }

        let arabic = try await search(apiKey: apiKey, query: trimmed, page: page, language: "ar-SA")
        if !arabic.results.isEmpty {
            return arabic
        }
        return try await search(apiKey: apiKey, query: trimmed, page: page, language: "en-US")
    }

    private func search(apiKey: String, query: String, page: Int, language: String) async throws -> TMDBListResponse {
        let response: TMDBListResponse = try await fetch(
            path: "/3/search/tv",
            apiKey: apiKey,
            queryItems: [
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "language", value: language),
                URLQueryItem(name: "include_adult", value: "false"),
                URLQueryItem(name: "page", value: String(max(1, page)))
            ]
        )
        var filtered = response
        filtered.results = response.results.filter { show in
            (show.genreIds ?? []).contains(16) && show.originalLanguage == "ja"
        }
        return filtered
    }

    /// Full details for one show, including the season breakdown.
    /// Cached (memory + disk, 3-day TTL) because sync and
    /// next-episode refresh ask for the same shows repeatedly.
    /// The English name is always merged in for AniList/MAL
    /// matching, and an empty Arabic overview falls back to English.
    func details(apiKey: String, id: Int) async throws -> TMDBDetails {
        let cacheKey = "tmdb:details:\(id)"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode(TMDBDetails.self, from: cached) {
            return decoded
        }
        var details: TMDBDetails = try await fetch(
            path: "/3/tv/\(id)",
            apiKey: apiKey,
            queryItems: [URLQueryItem(name: "language", value: "ar-SA")]
        )
        // Always merge the English name (Anitr 2.8): the ar-SA
        // name falls back to Japanese when no Arabic name exists,
        // and English is the default display title.
        let needsEnglish = details.englishName == nil
        if needsEnglish,
           let english: TMDBDetails = try? await fetch(
            path: "/3/tv/\(id)",
            apiKey: apiKey,
            queryItems: [URLQueryItem(name: "language", value: "en-US")]
        ) {
            details.englishName = english.title ?? english.name
            if (details.overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                details.overview = english.overview
            }
            if (details.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                details.name = english.name
            }
            if details.posterPath == nil { details.posterPath = english.posterPath }
            if details.nextEpisodeToAir == nil { details.nextEpisodeToAir = english.nextEpisodeToAir }
            if details.lastEpisodeToAir == nil { details.lastEpisodeToAir = english.lastEpisodeToAir }
            if details.episodeRunTime == nil { details.episodeRunTime = english.episodeRunTime }
            if details.seasons == nil { details.seasons = english.seasons }
        }
        if let encoded = try? JSONEncoder().encode(details) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 3 * 24 * 60 * 60)
        }
        return details
    }

    /// Look up a show or movie by its IMDb id (e.g. "tt1234567").
    /// Cached for 7 days; "not found" is cached for 1 day.
    func findByIMDb(apiKey: String, imdbId: String) async throws -> TMDBFindResponse {
        let cacheKey = "tmdb:find:\(imdbId)"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey) {
            if cached.isEmpty {
                return TMDBFindResponse(tvResults: [], movieResults: [])
            }
            if let decoded = try? JSONDecoder().decode(TMDBFindResponse.self, from: cached) {
                return decoded
            }
        }
        let response: TMDBFindResponse = try await fetch(
            path: "/3/find/\(imdbId)",
            apiKey: apiKey,
            queryItems: [
                URLQueryItem(name: "external_source", value: "imdb_id"),
                URLQueryItem(name: "language", value: "ar-SA")
            ]
        )
        if response.tvResults.isEmpty && (response.movieResults ?? []).isEmpty {
            await MetadataCache.shared.storeMissing(forKey: cacheKey, ttl: 24 * 60 * 60)
        } else if let encoded = try? JSONEncoder().encode(response) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 7 * 24 * 60 * 60)
        }
        return response
    }

    /// Movie details (runtime/genres) for anime films, cached.
    func movieDetails(apiKey: String, id: Int) async throws -> TMDBDetails {
        let cacheKey = "tmdb:movie:\(id)"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode(TMDBDetails.self, from: cached) {
            return decoded
        }
        var details: TMDBDetails = try await fetch(
            path: "/3/movie/\(id)",
            apiKey: apiKey,
            queryItems: [URLQueryItem(name: "language", value: "ar-SA")]
        )
        let needsEnglish = details.englishName == nil
        if needsEnglish,
           let english: TMDBDetails = try? await fetch(
            path: "/3/movie/\(id)",
            apiKey: apiKey,
            queryItems: [URLQueryItem(name: "language", value: "en-US")]
        ) {
            details.englishName = english.title ?? english.name
            if (details.overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                details.overview = english.overview
            }
        }
        if let encoded = try? JSONEncoder().encode(details) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 7 * 24 * 60 * 60)
        }
        return details
    }


    /// TMDB recommendations for one TV show, falling back to
    /// similar shows when recommendations are empty. Only Japanese
    /// animation is kept. Cached for 3 days.
    func recommendations(apiKey: String, id: Int) async throws -> [TMDBShow] {
        let cacheKey = "tmdb:recommendations:\(id)"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode([TMDBShow].self, from: cached) {
            return decoded
        }
        var results: [TMDBShow] = []
        for endpoint in ["recommendations", "similar"] {
            let response: TMDBListResponse = try await fetch(
                path: "/3/tv/\(id)/\(endpoint)",
                apiKey: apiKey,
                queryItems: [
                    URLQueryItem(name: "language", value: "ar-SA"),
                    URLQueryItem(name: "page", value: "1")
                ]
            )
            results = response.results.filter { show in
                (show.genreIds ?? []).contains(16)
                    && (show.originalLanguage == nil || show.originalLanguage == "ja")
            }
            if !results.isEmpty { break }
        }
        if let encoded = try? JSONEncoder().encode(results) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 3 * 24 * 60 * 60)
        }
        return results
    }

    /// Watch providers («وين تشاهده») for one region, cached
    /// 3 days per title+region. Returns nil when TMDB has no
    /// provider data for that region.
    func watchProviders(
        apiKey: String,
        id: Int,
        isMovie: Bool,
        region: String
    ) async throws -> TMDBWatchRegion? {
        let kind = isMovie ? "movie" : "tv"
        let cacheKey = "tmdb:providers:\(kind):\(id):\(region)"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey) {
            if cached.isEmpty { return nil }
            if let decoded = try? JSONDecoder().decode(TMDBWatchRegion.self, from: cached) {
                return decoded
            }
        }
        let response: TMDBWatchProvidersResponse = try await fetch(
            path: "/3/\(kind)/\(id)/watch/providers",
            apiKey: apiKey,
            queryItems: []
        )
        let regionData = response.results?[region]
        if let regionData, !regionData.isEmpty {
            if let encoded = try? JSONEncoder().encode(regionData) {
                await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 3 * 24 * 60 * 60)
            }
            return regionData
        }
        await MetadataCache.shared.storeMissing(forKey: cacheKey, ttl: 24 * 60 * 60)
        return nil
    }

    /// Cast/crew credits («الشخصيات» fallback, Anitr 2.8),
    /// cached 7 days per title.
    func credits(apiKey: String, id: Int, isMovie: Bool) async throws -> TMDBCredits {
        let kind = isMovie ? "movie" : "tv"
        let cacheKey = "tmdb:credits:\(kind):\(id)"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode(TMDBCredits.self, from: cached) {
            return decoded
        }
        let response: TMDBCredits = try await fetch(
            path: "/3/\(kind)/\(id)/credits",
            apiKey: apiKey,
            queryItems: [URLQueryItem(name: "language", value: "en-US")]
        )
        if let encoded = try? JSONEncoder().encode(response) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 7 * 24 * 60 * 60)
        }
        return response
    }

    /// IMDb id for a TMDB title via external_ids (Anitr 2.8),
    /// used to open Stremio directly when the entry has none.
    func imdbId(apiKey: String, id: Int, isMovie: Bool) async throws -> String? {
        struct ExternalIds: Decodable {
            var imdbId: String?
            enum CodingKeys: String, CodingKey { case imdbId = "imdb_id" }
        }
        let kind = isMovie ? "movie" : "tv"
        let response: ExternalIds = try await fetch(
            path: "/3/\(kind)/\(id)/external_ids",
            apiKey: apiKey,
            queryItems: []
        )
        let value = response.imdbId?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    /// Season details with per-episode stills/titles (Anitr 2.9
    /// episode cards), cached 3 days per show+season. English
    /// episode titles/overviews, matching the default title
    /// language; Arabic episode metadata is usually absent.
    func seasonDetails(
        apiKey: String, id: Int, season: Int, language: String = "en-US"
    ) async throws -> TMDBSeasonDetails {
        let cacheKey = "tmdb:season:\(id):\(season):\(language)"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode(TMDBSeasonDetails.self, from: cached) {
            return decoded
        }
        let details: TMDBSeasonDetails = try await fetch(
            path: "/3/tv/\(id)/season/\(season)",
            apiKey: apiKey,
            queryItems: [URLQueryItem(name: "language", value: language)]
        )
        if let encoded = try? JSONEncoder().encode(details) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 3 * 24 * 60 * 60)
        }
        return details
    }

    // MARK: - Networking

    private func fetch<T: Decodable>(path: String, apiKey: String, queryItems: [URLQueryItem]) async throws -> T {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TMDBError.missingKey }

        // A long token with dots is a v4 Read Access Token: send it
        // as Authorization Bearer. A short key is the v3 api_key.
        let isBearerToken = key.count > 40 || key.contains(".")
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.queryItems = isBearerToken
            ? queryItems
            : [URLQueryItem(name: "api_key", value: key)] + queryItems
        guard let url = components?.url else {
            throw TMDBError.network("رابط غير صالح")
        }

        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if isBearerToken {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw TMDBError.network(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw TMDBError.invalidKey
            }
            guard (200..<300).contains(http.statusCode) else {
                throw TMDBError.server(http.statusCode)
            }
        }

        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw TMDBError.decoding
        }
    }
}
