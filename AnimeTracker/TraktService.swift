import Foundation

// MARK: - Trakt comments (Anitr 2.9)
//
// Implemented from Trakt's official developer docs
// (developer.trakt.tv, checked 2026-12-11):
// - API base https://api.trakt.tv, OAuth on https://auth.trakt.tv
// - Required headers: Content-Type application/json,
//   trakt-api-version: 2, trakt-api-key: <client_id>,
//   Authorization: Bearer <access_token> when signed in.
// - Comments: GET /shows/{id}/comments/{sort},
//   /movies/{id}/comments/{sort},
//   /shows/{id}/seasons/{s}/episodes/{e}/comments/{sort}
//   (sort: newest / likes / replies / …), POST /comments,
//   POST|DELETE /comments/{id}/like. Posting/liking need OAuth.
// - ID lookup: GET /search/imdb/{id}?type=show,
//   GET /search/tmdb/{id}?type=show.
// - Rate limits (Standard apps): authenticated POST/PUT/DELETE
//   1 call/second; GET 500 calls/5 minutes (authed and unauthed
//   buckets). 429 carries Retry-After — we surface it and stop,
//   never retry-loop. Writes are throttled to >1s apart locally.
// - Comment rules: at least 5 words, English only, mark spoilers,
//   200+ words becomes a review, no app hashtags/signatures.
//
// There is no built-in client id: the user creates their own
// Trakt API app and pastes its Client ID in Settings. With PKCE
// no client secret is needed (Trakt deprecates it for sign-in).

enum TraktError: LocalizedError {
    case missingClientId
    case notSignedIn
    case notFound
    case rateLimited(retryAfter: Int?)
    case validation(String)
    case server(Int)
    case network(String)
    case decoding

    var errorDescription: String? {
        switch self {
        case .missingClientId:
            return "أضف Trakt Client ID من الإعدادات أولًا عشان تظهر التعليقات."
        case .notSignedIn:
            return "سجّل دخول Trakt من الإعدادات عشان تعلّق أو تعجب."
        case .notFound:
            return "ما لقينا هذا العمل في Trakt بمعرّفاته الحالية."
        case .rateLimited(let retryAfter):
            if let retryAfter, retryAfter > 0 {
                return "Trakt طلب التهدئة (حد المعدل). حاول بعد \(retryAfter) ثانية."
            }
            return "Trakt طلب التهدئة (حد المعدل). حاول بعد شوي."
        case .validation(let message):
            return "رفض Trakt التعليق: \(message)"
        case .server(let code):
            return "ردّ Trakt بخطأ (رمز \(code))."
        case .network(let message):
            return "تعذّر الاتصال بـ Trakt: \(message)"
        case .decoding:
            return "تعذّرت قراءة بيانات Trakt."
        }
    }
}

struct TraktComment: Codable, Identifiable, Equatable {
    struct User: Codable, Equatable {
        var username: String?
        var name: String?
    }

    var id: Int
    var comment: String
    var spoiler: Bool
    var review: Bool
    var createdAt: String?
    var likes: Int
    var replies: Int
    var user: User?

    enum CodingKeys: String, CodingKey {
        case id, comment, spoiler, review, likes, replies, user
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int.self, forKey: .id) ?? 0
        comment = try container.decodeIfPresent(String.self, forKey: .comment) ?? ""
        spoiler = try container.decodeIfPresent(Bool.self, forKey: .spoiler) ?? false
        review = try container.decodeIfPresent(Bool.self, forKey: .review) ?? false
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        likes = try container.decodeIfPresent(Int.self, forKey: .likes) ?? 0
        replies = try container.decodeIfPresent(Int.self, forKey: .replies) ?? 0
        user = try container.decodeIfPresent(User.self, forKey: .user)
    }

    var authorName: String {
        if let name = user?.name, !name.isEmpty { return name }
        return user?.username ?? "مستخدم Trakt"
    }

    var createdDate: Date? {
        ISO8601DateParser.parse(createdAt)
    }

    /// Comment text with inline [spoiler]…[/spoiler] masked.
    var maskedText: String {
        var text = comment
        while let start = text.range(of: "[spoiler]"),
              let end = text.range(of: "[/spoiler]"),
              start.lowerBound < end.lowerBound {
            text.replaceSubrange(start.lowerBound..<end.upperBound, with: "▓▓▓ حرق مخفي ▓▓▓")
        }
        return text
    }
}

enum TraktCommentSort: String, CaseIterable, Identifiable {
    case newest
    case likes

    var id: String { rawValue }
    var label: String {
        switch self {
        case .newest: return "الأحدث"
        case .likes: return "الأكثر إعجابًا"
        }
    }
}

/// Serializes Trakt writes to respect the 1 call/second
/// authenticated write limit.
actor TraktWriteThrottle {
    static let shared = TraktWriteThrottle()
    private var lastWrite: Date?

    func waitTurn() async {
        if let lastWrite {
            let elapsed = Date().timeIntervalSince(lastWrite)
            if elapsed < 1.1 {
                let remaining = UInt64((1.1 - elapsed) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: remaining)
            }
        }
        lastWrite = Date()
    }
}

struct TraktService {
    let clientId: String
    var accessToken: String?
    private let session: URLSession

    init(clientId: String, accessToken: String? = nil, session: URLSession = .shared) {
        self.clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accessToken = accessToken
        self.session = session
    }

    // MARK: - ID resolution

    /// Trakt numeric id for an entry, via IMDb then TMDB lookup.
    /// Cached 30 days (ids are stable); misses cached 1 day.
    func traktId(for entry: AnimeEntry) async throws -> Int {
        guard !clientId.isEmpty else { throw TraktError.missingClientId }
        let cacheKey = "trakt:id:\(entry.isMovie ? "movie" : "show"):"
            + "\(entry.imdbId ?? "-"):\(entry.tmdbId.map(String.init) ?? "-")"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey) {
            if cached.isEmpty { throw TraktError.notFound }
            if let value = Int(String(decoding: cached, as: UTF8.self)) {
                return value
            }
        }
        let type = entry.isMovie ? "movie" : "show"
        var lookups: [String] = []
        if let imdbId = entry.imdbId, imdbId.hasPrefix("tt") {
            lookups.append("/search/imdb/\(imdbId)?type=\(type)")
        }
        if let tmdbId = entry.tmdbId {
            lookups.append("/search/tmdb/\(tmdbId)?type=\(type)")
        }
        guard !lookups.isEmpty else { throw TraktError.notFound }

        for path in lookups {
            let results: [LookupResult] = try await get(path: path)
            for result in results {
                let ids = entry.isMovie ? result.movie?.ids : result.show?.ids
                if let trakt = ids?.trakt {
                    await MetadataCache.shared.store(
                        Data(String(trakt).utf8),
                        forKey: cacheKey,
                        ttl: 30 * 24 * 60 * 60)
                    return trakt
                }
            }
        }
        await MetadataCache.shared.storeMissing(forKey: cacheKey, ttl: 24 * 60 * 60)
        throw TraktError.notFound
    }

    private struct LookupResult: Decodable {
        struct Item: Decodable {
            struct Ids: Decodable { var trakt: Int? }
            var ids: Ids?
        }
        var type: String?
        var show: Item?
        var movie: Item?
    }

    // MARK: - Comments

    /// Top-level comments for a work (season/episode nil) or one
    /// episode. Cached 30 minutes per target+sort; posting a
    /// comment invalidates by using a fresh fetch afterwards.
    func comments(
        for entry: AnimeEntry,
        sort: TraktCommentSort,
        season: Int? = nil,
        episode: Int? = nil,
        forceRefresh: Bool = false
    ) async throws -> [TraktComment] {
        let traktId = try await traktId(for: entry)
        let path: String
        if let season, let episode, !entry.isMovie {
            path = "/shows/\(traktId)/seasons/\(season)/episodes/\(episode)/comments/\(sort.rawValue)"
        } else if entry.isMovie {
            path = "/movies/\(traktId)/comments/\(sort.rawValue)"
        } else {
            path = "/shows/\(traktId)/comments/\(sort.rawValue)"
        }
        let cacheKey = "trakt:comments:\(path)"
        if !forceRefresh,
           let cached = await MetadataCache.shared.data(forKey: cacheKey),
           let decoded = try? JSONDecoder().decode([TraktComment].self, from: cached) {
            return decoded
        }
        let comments: [TraktComment] = try await get(
            path: path + "?page=1&limit=30")
        if let encoded = try? JSONEncoder().encode(comments) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 30 * 60)
        }
        return comments
    }

    /// Posts a comment on a work or one episode. OAuth required.
    /// Episode comments resolve the Trakt episode id first via
    /// the episode summary endpoint, then post by ids.
    @discardableResult
    func postComment(
        for entry: AnimeEntry,
        text: String,
        spoiler: Bool,
        season: Int? = nil,
        episode: Int? = nil
    ) async throws -> TraktComment {
        guard accessToken != nil else { throw TraktError.notSignedIn }
        let traktId = try await traktId(for: entry)
        var body: [String: Any] = [
            "comment": text,
            "spoiler": spoiler
        ]
        if let season, let episode, !entry.isMovie {
            let episodeId = try await traktEpisodeId(
                showId: traktId, season: season, episode: episode)
            body["episode"] = ["ids": ["trakt": episodeId]]
        } else if entry.isMovie {
            body["movie"] = ["ids": ["trakt": traktId]]
        } else {
            body["show"] = ["ids": ["trakt": traktId]]
        }
        await TraktWriteThrottle.shared.waitTurn()
        let created: TraktComment = try await send(
            method: "POST", path: "/comments", body: body)
        return created
    }

    private func traktEpisodeId(showId: Int, season: Int, episode: Int) async throws -> Int {
        struct EpisodeSummary: Decodable {
            struct Ids: Decodable { var trakt: Int? }
            var ids: Ids?
        }
        let summary: EpisodeSummary = try await get(
            path: "/shows/\(showId)/seasons/\(season)/episodes/\(episode)")
        guard let trakt = summary.ids?.trakt else { throw TraktError.notFound }
        return trakt
    }

    func setLiked(commentId: Int, liked: Bool) async throws {
        guard accessToken != nil else { throw TraktError.notSignedIn }
        await TraktWriteThrottle.shared.waitTurn()
        let _: EmptyResponse = try await send(
            method: liked ? "POST" : "DELETE",
            path: "/comments/\(commentId)/like",
            body: nil)
    }

    private struct EmptyResponse: Decodable {}

    // MARK: - Networking

    private func get<T: Decodable>(path: String) async throws -> T {
        try await send(method: "GET", path: path, body: nil)
    }

    private func send<T: Decodable>(
        method: String,
        path: String,
        body: [String: Any]?
    ) async throws -> T {
        guard !clientId.isEmpty else { throw TraktError.missingClientId }
        guard let url = URL(string: "https://api.trakt.tv" + path) else {
            throw TraktError.network("رابط غير صالح")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(clientId, forHTTPHeaderField: "trakt-api-key")
        request.setValue("Anitr/2.9", forHTTPHeaderField: "User-Agent")
        if let accessToken, !accessToken.isEmpty {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw TraktError.network(error.localizedDescription)
        }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        switch status {
        case 200..<300:
            if data.isEmpty, T.self == EmptyResponse.self {
                return EmptyResponse() as! T
            }
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                if T.self == EmptyResponse.self {
                    return EmptyResponse() as! T
                }
                throw TraktError.decoding
            }
        case 401:
            throw TraktError.notSignedIn
        case 404:
            throw TraktError.notFound
        case 422:
            throw TraktError.validation(Self.validationMessage(from: data))
        case 429:
            let retry = http?.value(forHTTPHeaderField: "Retry-After")
                .flatMap(Int.init)
            throw TraktError.rateLimited(retryAfter: retry)
        default:
            throw TraktError.server(status)
        }
    }

    private static func validationMessage(from data: Data) -> String {
        // Trakt returns an array of validation strings on 422.
        if let messages = try? JSONDecoder().decode([String].self, from: data),
           !messages.isEmpty {
            return messages.joined(separator: "؛ ")
        }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["error", "message"] {
                if let value = object[key] as? String, !value.isEmpty {
                    return value
                }
            }
        }
        return "تحقق أن التعليق ٥ كلمات على الأقل وبالإنجليزية."
    }
}
