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

    /// Full details for one show. If the Arabic overview is empty,
    /// the English overview/title are merged in.
    func details(apiKey: String, id: Int) async throws -> TMDBDetails {
        var details: TMDBDetails = try await fetch(
            path: "/3/tv/\(id)",
            apiKey: apiKey,
            queryItems: [URLQueryItem(name: "language", value: "ar-SA")]
        )
        let overviewEmpty = (details.overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let nameEmpty = (details.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if overviewEmpty || nameEmpty {
            if let english: TMDBDetails = try? await fetch(
                path: "/3/tv/\(id)",
                apiKey: apiKey,
                queryItems: [URLQueryItem(name: "language", value: "en-US")]
            ) {
                if overviewEmpty { details.overview = english.overview }
                if nameEmpty { details.name = english.name }
                if details.posterPath == nil { details.posterPath = english.posterPath }
                if details.nextEpisodeToAir == nil { details.nextEpisodeToAir = english.nextEpisodeToAir }
                if details.lastEpisodeToAir == nil { details.lastEpisodeToAir = english.lastEpisodeToAir }
                if details.episodeRunTime == nil { details.episodeRunTime = english.episodeRunTime }
            }
        }
        return details
    }

    /// Look up a show by its IMDb id (e.g. "tt1234567").
    /// Returns the first TV result, if any.
    func findByIMDb(apiKey: String, imdbId: String) async throws -> TMDBShow? {
        let response: TMDBFindResponse = try await fetch(
            path: "/3/find/\(imdbId)",
            apiKey: apiKey,
            queryItems: [
                URLQueryItem(name: "external_source", value: "imdb_id"),
                URLQueryItem(name: "language", value: "ar-SA")
            ]
        )
        return response.tvResults.first
    }

    // MARK: - Networking

    private func fetch<T: Decodable>(path: String, apiKey: String, queryItems: [URLQueryItem]) async throws -> T {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw TMDBError.missingKey }

        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "api_key", value: key)] + queryItems
        guard let url = components?.url else {
            throw TMDBError.network("رابط غير صالح")
        }

        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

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
