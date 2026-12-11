import Foundation

/// Outcome of pushing the local list to an external service.
/// `anilistIds` / `malIds` carry ids discovered by title search,
/// keyed by the local entry id, so the caller can persist them.
struct ExternalSyncOutcome {
    var updated: Int
    var failures: [String]
    var anilistIds: [UUID: Int]
    var malIds: [UUID: Int]

    init(
        updated: Int = 0,
        failures: [String] = [],
        anilistIds: [UUID: Int] = [:],
        malIds: [UUID: Int] = [:]
    ) {
        self.updated = updated
        self.failures = failures
        self.anilistIds = anilistIds
        self.malIds = malIds
    }
}

/// Pushes the local list to AniList (GraphQL) or MyAnimeList (REST)
/// using a user-supplied access token. The token is only ever sent to
/// the service it belongs to and is never logged. A failure for one
/// entry is collected in `failures` (in Arabic, naming the anime) and
/// never stops the rest of the list.
struct ExternalSyncService {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Small pause between requests to stay clear of rate limits
    /// (AniList and MyAnimeList both throttle bursts).
    private func pause() async {
        try? await Task.sleep(nanoseconds: 400_000_000)
    }

    private func searchTitle(for entry: AnimeEntry) -> String {
        let original = entry.originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return original.isEmpty ? entry.title : original
    }

    // MARK: - AniList

    func syncAniList(token: String, entries: [AnimeEntry]) async -> ExternalSyncOutcome {
        var outcome = ExternalSyncOutcome()
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            outcome.failures.append("لم يُدخل رمز وصول AniList.")
            return outcome
        }

        for (index, entry) in entries.enumerated() {
            if Task.isCancelled { break }
            if index > 0 { await pause() }
            do {
                var mediaId = entry.anilistId
                if mediaId == nil {
                    mediaId = try await searchAniList(token: token, title: searchTitle(for: entry))
                    guard let found = mediaId else {
                        outcome.failures.append("«\(entry.title)»: لم يُعثر عليه في AniList.")
                        continue
                    }
                    outcome.anilistIds[entry.id] = found
                    await pause()
                }
                guard let mediaId else { continue }
                try await saveAniListEntry(token: token, mediaId: mediaId, entry: entry)
                outcome.updated += 1
            } catch let error as ExternalSyncError {
                outcome.failures.append("«\(entry.title)»: \(error.message)")
            } catch {
                outcome.failures.append("«\(entry.title)»: تعذّر الاتصال بـ AniList.")
            }
        }
        return outcome
    }

    private func anilistStatus(_ status: WatchStatus) -> String {
        switch status {
        case .watching: return "CURRENT"
        case .completed: return "COMPLETED"
        case .plan: return "PLANNING"
        case .paused: return "PAUSED"
        case .dropped: return "DROPPED"
        }
    }

    /// Returns the AniList media id for a title, or nil when AniList
    /// has no match (GraphQL answers 404 with an errors payload).
    private func searchAniList(token: String, title: String) async throws -> Int? {
        let query = """
        query ($search: String) {
          Media(search: $search, type: ANIME) { id }
        }
        """
        do {
            let data = try await graphQL(
                token: token,
                query: query,
                variables: ["search": title]
            )
            let response = try JSONDecoder().decode(AniListSearchResponse.self, from: data)
            return response.data?.media?.id
        } catch ExternalSyncError.notFound {
            return nil
        } catch let error as ExternalSyncError {
            throw error
        } catch {
            throw ExternalSyncError.message("تعذّرت قراءة رد AniList.")
        }
    }

    private func saveAniListEntry(token: String, mediaId: Int, entry: AnimeEntry) async throws {
        var variables: [String: Any] = [
            "mediaId": mediaId,
            "status": anilistStatus(entry.status),
            "progress": entry.watchedEpisodes
        ]
        // Only send a score when the user actually rated the entry, so
        // an unrated entry never overwrites a score set on AniList.
        let query: String
        if entry.rating > 0 {
            variables["score"] = min(10, max(0, entry.rating))
            query = """
            mutation ($mediaId: Int, $status: MediaListStatus, $progress: Int, $score: Float) {
              SaveMediaListEntry(mediaId: $mediaId, status: $status, progress: $progress, score: $score) {
                id status progress score
              }
            }
            """
        } else {
            query = """
            mutation ($mediaId: Int, $status: MediaListStatus, $progress: Int) {
              SaveMediaListEntry(mediaId: $mediaId, status: $status, progress: $progress) {
                id status progress score
              }
            }
            """
        }
        _ = try await graphQL(token: token, query: query, variables: variables)
    }

    /// POSTs a GraphQL operation to AniList. Throws `ExternalSyncError`
    /// with an Arabic message on HTTP or GraphQL errors; a 404 becomes
    /// `.notFound` so title search can treat it as "no match".
    private func graphQL(token: String, query: String, variables: [String: Any]) async throws -> Data {
        let url = URL(string: "https://graphql.anilist.co")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "query": query,
            "variables": variables
        ])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ExternalSyncError.message("تعذّر الاتصال بـ AniList.")
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let graphQLError = (try? JSONDecoder().decode(GraphQLErrorResponse.self, from: data))?
            .errors?.first?.message

        if statusCode == 404 {
            throw ExternalSyncError.notFound
        }
        if statusCode == 401 || statusCode == 403 {
            throw ExternalSyncError.message("رمز وصول AniList غير صالح أو منتهٍ.")
        }
        if statusCode == 429 {
            throw ExternalSyncError.message("تجاوزنا حد طلبات AniList مؤقتًا، حاول لاحقًا.")
        }
        guard (200..<300).contains(statusCode) else {
            if let graphQLError, !graphQLError.isEmpty {
                throw ExternalSyncError.message("ردّ AniList بخطأ: \(graphQLError)")
            }
            throw ExternalSyncError.message("ردّ AniList بخطأ (رمز \(statusCode)).")
        }
        if let graphQLError, !graphQLError.isEmpty {
            throw ExternalSyncError.message("ردّ AniList بخطأ: \(graphQLError)")
        }
        return data
    }

    // MARK: - MyAnimeList

    func syncMyAnimeList(token: String, entries: [AnimeEntry]) async -> ExternalSyncOutcome {
        var outcome = ExternalSyncOutcome()
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            outcome.failures.append("لم يُدخل رمز وصول MyAnimeList.")
            return outcome
        }

        for (index, entry) in entries.enumerated() {
            if Task.isCancelled { break }
            if index > 0 { await pause() }
            do {
                var animeId = entry.malId
                if animeId == nil {
                    animeId = try await searchMyAnimeList(token: token, title: searchTitle(for: entry))
                    guard let found = animeId else {
                        outcome.failures.append("«\(entry.title)»: لم يُعثر عليه في MyAnimeList.")
                        continue
                    }
                    outcome.malIds[entry.id] = found
                    await pause()
                }
                guard let animeId else { continue }
                try await updateMyAnimeListStatus(token: token, animeId: animeId, entry: entry)
                outcome.updated += 1
            } catch let error as ExternalSyncError {
                outcome.failures.append("«\(entry.title)»: \(error.message)")
            } catch {
                outcome.failures.append("«\(entry.title)»: تعذّر الاتصال بـ MyAnimeList.")
            }
        }
        return outcome
    }

    private func malStatus(_ status: WatchStatus) -> String {
        switch status {
        case .watching: return "watching"
        case .completed: return "completed"
        case .plan: return "plan_to_watch"
        case .paused: return "on_hold"
        case .dropped: return "dropped"
        }
    }

    /// Returns the first MyAnimeList id matching a title, or nil.
    private func searchMyAnimeList(token: String, title: String) async throws -> Int? {
        var components = URLComponents(string: "https://api.myanimelist.net/v2/anime")!
        components.queryItems = [
            URLQueryItem(name: "q", value: title),
            URLQueryItem(name: "limit", value: "5"),
            URLQueryItem(name: "fields", value: "id,title")
        ]
        guard let url = components.url else {
            throw ExternalSyncError.message("رابط بحث MyAnimeList غير صالح.")
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let data = try await malData(for: request)
        do {
            let response = try JSONDecoder().decode(MALSearchResponse.self, from: data)
            return response.data?.first?.node.id
        } catch {
            throw ExternalSyncError.message("تعذّرت قراءة رد MyAnimeList.")
        }
    }

    private func updateMyAnimeListStatus(token: String, animeId: Int, entry: AnimeEntry) async throws {
        let url = URL(string: "https://api.myanimelist.net/v2/anime/\(animeId)/my_list_status")!
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        var fields = [
            URLQueryItem(name: "status", value: malStatus(entry.status)),
            URLQueryItem(name: "num_watched_episodes", value: String(entry.watchedEpisodes))
        ]
        // Only send a score when rated, so an unrated entry never
        // overwrites a score set on MyAnimeList.
        if entry.rating > 0 {
            let score = max(1, min(10, Int(entry.rating.rounded())))
            fields.append(URLQueryItem(name: "score", value: String(score)))
        }
        var components = URLComponents()
        components.queryItems = fields
        request.httpBody = components.percentEncodedQuery.map { Data($0.utf8) }

        _ = try await malData(for: request)
    }

    /// Runs a MyAnimeList request, mapping HTTP errors to Arabic
    /// `ExternalSyncError` messages (including MAL's own message).
    private func malData(for request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ExternalSyncError.message("تعذّر الاتصال بـ MyAnimeList.")
        }
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(statusCode) else {
            if statusCode == 401 || statusCode == 403 {
                throw ExternalSyncError.message("رمز وصول MyAnimeList غير صالح أو منتهٍ.")
            }
            if statusCode == 429 {
                throw ExternalSyncError.message("تجاوزنا حد طلبات MyAnimeList مؤقتًا، حاول لاحقًا.")
            }
            let serverMessage = (try? JSONDecoder().decode(MALErrorResponse.self, from: data))?.message
            if let serverMessage, !serverMessage.isEmpty {
                throw ExternalSyncError.message("ردّ MyAnimeList بخطأ: \(serverMessage)")
            }
            throw ExternalSyncError.message("ردّ MyAnimeList بخطأ (رمز \(statusCode)).")
        }
        return data
    }
}

// MARK: - Errors and response shapes

private enum ExternalSyncError: Error {
    case message(String)
    case notFound

    var message: String {
        switch self {
        case .message(let text): return text
        case .notFound: return "لم يُعثر عليه."
        }
    }
}

private struct GraphQLErrorResponse: Decodable {
    struct GraphQLError: Decodable {
        var message: String?
    }
    var errors: [GraphQLError]?
}

private struct AniListSearchResponse: Decodable {
    struct Payload: Decodable {
        struct Media: Decodable {
            var id: Int
        }
        var media: Media?

        enum CodingKeys: String, CodingKey {
            case media = "Media"
        }
    }
    var data: Payload?
}

private struct MALSearchResponse: Decodable {
    struct Item: Decodable {
        struct Node: Decodable {
            var id: Int
            var title: String?
        }
        var node: Node
    }
    var data: [Item]?
}

private struct MALErrorResponse: Decodable {
    var message: String?
    var error: String?
}
