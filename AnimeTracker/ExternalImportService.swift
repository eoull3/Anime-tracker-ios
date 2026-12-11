import Foundation

/// One anime imported from AniList/MyAnimeList (or recommended by
/// AniList), normalized to Anitr's shapes. `sequelExternalIds` /
/// `prequelExternalIds` are ids in the same service the item came
/// from (AniList ids for AniList items, MAL ids for MAL items), so
/// the caller can stitch seasons/cours together.
struct ImportedAnime: Identifiable, Equatable {
    var anilistId: Int?
    var malId: Int?
    var title: String
    var originalTitle: String
    var englishTitle: String?
    var posterURLString: String?
    var overview: String
    var genres: [String]
    var totalEpisodes: Int
    var progress: Int
    var status: WatchStatus
    var rating: Double // 0...10, 0 = unrated
    var year: Int?
    var mediaKind: String? // "series" or "movie"
    var sequelExternalIds: [Int] // ids in same service
    var prequelExternalIds: [Int]

    var id: String {
        if let anilistId { return "anilist-\(anilistId)" }
        if let malId { return "mal-\(malId)" }
        return "title-\(title.lowercased())"
    }
}

/// Result of importing a whole external list. Partial imports keep
/// the items fetched so far and report the problem in `failures`
/// (Arabic, user-facing) instead of throwing.
struct ExternalImportOutcome {
    var items: [ImportedAnime] = []
    var failures: [String] = []
}

/// Imports the user's AniList/MyAnimeList anime lists and AniList
/// recommendations. Read-only: nothing is uploaded. All public
/// entry points swallow errors into `failures` (or an empty array
/// for recommendations) so callers never handle thrown errors.
struct ExternalImportService {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    private func pause() async {
        try? await Task.sleep(nanoseconds: 150_000_000)
    }

    // MARK: - AniList list

    func fetchAniListList(token: String) async -> ExternalImportOutcome {
        var outcome = ExternalImportOutcome()
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            outcome.failures.append("رمز وصول AniList غير موجود.")
            return outcome
        }
        do {
            let viewerData = try await graphQL(
                token: token,
                query: "query { Viewer { id } }",
                variables: [:]
            )
            let viewer = try decode(ImportAniListViewerResponse.self, from: viewerData, service: "AniList")
            guard let userId = viewer.data?.viewer?.id else {
                outcome.failures.append("تعذّر تحديد حساب AniList.")
                return outcome
            }

            let query = """
            query ($userId: Int) {
              MediaListCollection(userId: $userId, type: ANIME) {
                lists {
                  entries {
                    status
                    progress
                    score(format: POINT_10_DECIMAL)
                    media { \(Self.anilistMediaFields) }
                  }
                }
              }
            }
            """
            let data = try await graphQL(token: token, query: query, variables: ["userId": userId])
            let response = try decode(ImportAniListCollectionResponse.self, from: data, service: "AniList")
            guard let lists = response.data?.mediaListCollection?.lists else {
                outcome.failures.append("تعذّرت قراءة قائمة AniList.")
                return outcome
            }

            // Custom lists repeat entries already present in the
            // status lists; keep the first occurrence of each media.
            var seen: Set<Int> = []
            for list in lists {
                for entry in list.entries ?? [] {
                    guard let media = entry.media, let mediaId = media.id,
                          !seen.contains(mediaId) else { continue }
                    seen.insert(mediaId)
                    guard let item = Self.importedAnime(
                        from: media,
                        status: Self.watchStatus(fromAniList: entry.status) ?? .plan,
                        progress: entry.progress ?? 0,
                        rating: entry.score ?? 0
                    ) else { continue }
                    outcome.items.append(item)
                }
            }
        } catch let error as ExternalImportError {
            outcome.failures.append(error.message)
        } catch {
            outcome.failures.append("تعذّر استيراد قائمة AniList.")
        }
        return outcome
    }

    // MARK: - MyAnimeList list

    func fetchMyAnimeListList(token: String) async -> ExternalImportOutcome {
        var outcome = ExternalImportOutcome()
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            outcome.failures.append("رمز وصول MyAnimeList غير موجود.")
            return outcome
        }
        guard var nextURL = URL(string: "https://api.myanimelist.net/v2/users/@me/animelist"
            + "?fields=list_status,num_episodes,main_picture,alternative_titles,media_type,"
            + "start_season,genres,synopsis,related_anime&limit=1000") else {
            outcome.failures.append("رابط قائمة MyAnimeList غير صالح.")
            return outcome
        }

        var seen: Set<Int> = []
        var page = 0
        while true {
            if Task.isCancelled { break }
            page += 1
            do {
                var request = URLRequest(url: nextURL)
                request.timeoutInterval = 30
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                let data = try await malData(for: request)
                let response = try decode(ImportMALListResponse.self, from: data, service: "MyAnimeList")

                for item in response.data ?? [] {
                    guard let node = item.node, let nodeId = node.id,
                          !seen.contains(nodeId) else { continue }
                    seen.insert(nodeId)
                    guard let imported = Self.importedAnime(from: node, listStatus: item.listStatus)
                    else { continue }
                    outcome.items.append(imported)
                }

                guard let next = Self.nonEmpty(response.paging?.next) else { break }
                guard page < 20 else {
                    outcome.failures.append("توقّف استيراد MyAnimeList عند حد الأمان (20 صفحة)، فقد تكون القائمة ناقصة.")
                    break
                }
                // The bearer token must only ever go back to MAL.
                guard let url = URL(string: next),
                      url.scheme == "https",
                      url.host == "api.myanimelist.net" else {
                    outcome.failures.append("رابط الصفحة التالية من MyAnimeList غير صالح، فقد تكون القائمة ناقصة.")
                    break
                }
                nextURL = url
                await pause()
            } catch let error as ExternalImportError {
                outcome.failures.append(error.message)
                break
            } catch {
                outcome.failures.append("تعذّر استيراد قائمة MyAnimeList.")
                break
            }
        }
        return outcome
    }

    // MARK: - AniList recommendations

    func fetchAniListRecommendations(token: String, seedAniListIds: [Int]) async -> [ImportedAnime] {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return [] }

        var seeds: [Int] = []
        var seedSet: Set<Int> = []
        for id in seedAniListIds where id > 0 && !seedSet.contains(id) {
            seedSet.insert(id)
            seeds.append(id)
            if seeds.count == 5 { break }
        }
        guard !seeds.isEmpty else { return [] }

        let query = """
        query ($id: Int) {
          Media(id: $id) {
            recommendations(sort: RATING_DESC, perPage: 10) {
              nodes {
                mediaRecommendation { \(Self.anilistMediaFields) }
              }
            }
          }
        }
        """

        var results: [ImportedAnime] = []
        var seen = seedSet
        for (index, seedId) in seeds.enumerated() {
            if Task.isCancelled { break }
            if index > 0 { await pause() }
            // A failing seed is skipped; other seeds still count.
            guard let data = try? await graphQL(token: token, query: query, variables: ["id": seedId]),
                  let response = try? decode(ImportAniListRecommendationsResponse.self, from: data, service: "AniList")
            else { continue }
            let nodes = response.data?.media?.recommendations?.nodes ?? []
            for node in nodes {
                guard let media = node.mediaRecommendation, let mediaId = media.id,
                      !seen.contains(mediaId) else { continue }
                seen.insert(mediaId)
                guard let item = Self.importedAnime(from: media, status: .plan, progress: 0, rating: 0)
                else { continue }
                results.append(item)
            }
        }
        return results
    }

    // MARK: - Conversion

    private static let anilistMediaFields = """
    id idMal title { romaji english native } coverImage { large }
    description(asHtml: false) genres format episodes seasonYear
    relations { edges { relationType node { id } } }
    """

    private static func importedAnime(
        from media: ImportAniListMedia,
        status: WatchStatus,
        progress: Int,
        rating: Double
    ) -> ImportedAnime? {
        guard let mediaId = media.id else { return nil }
        let romaji = nonEmpty(media.title?.romaji)
        let english = nonEmpty(media.title?.english)
        let native = nonEmpty(media.title?.native)
        let title = romaji ?? english ?? native ?? "بدون عنوان"

        var sequels: [Int] = []
        var prequels: [Int] = []
        for edge in media.relations?.edges ?? [] {
            guard let nodeId = edge.node?.id, nodeId != mediaId else { continue }
            if edge.relationType == "SEQUEL" { sequels.append(nodeId) }
            if edge.relationType == "PREQUEL" { prequels.append(nodeId) }
        }

        return ImportedAnime(
            anilistId: mediaId,
            malId: media.idMal,
            title: title,
            originalTitle: native ?? romaji ?? title,
            englishTitle: english,
            posterURLString: nonEmpty(media.coverImage?.large),
            overview: plainText(fromHTML: media.description),
            genres: (media.genres ?? []).compactMap { nonEmpty($0) },
            totalEpisodes: max(0, media.episodes ?? 0),
            progress: max(0, progress),
            status: status,
            rating: clampedRating(rating),
            year: media.seasonYear,
            mediaKind: mediaKind(fromAniListFormat: media.format),
            sequelExternalIds: deduplicated(sequels),
            prequelExternalIds: deduplicated(prequels)
        )
    }

    private static func importedAnime(
        from node: ImportMALNode,
        listStatus: ImportMALListStatus?
    ) -> ImportedAnime? {
        guard let nodeId = node.id else { return nil }
        let mainTitle = nonEmpty(node.title)
        let english = nonEmpty(node.alternativeTitles?.en)
        let japanese = nonEmpty(node.alternativeTitles?.ja)
        let title = mainTitle ?? english ?? japanese ?? "بدون عنوان"

        var sequels: [Int] = []
        var prequels: [Int] = []
        for related in node.relatedAnime ?? [] {
            guard let relatedId = related.node?.id, relatedId != nodeId else { continue }
            if related.relationType == "sequel" { sequels.append(relatedId) }
            if related.relationType == "prequel" { prequels.append(relatedId) }
        }

        return ImportedAnime(
            anilistId: nil,
            malId: nodeId,
            title: title,
            originalTitle: japanese ?? mainTitle ?? title,
            englishTitle: english,
            posterURLString: nonEmpty(node.mainPicture?.large) ?? nonEmpty(node.mainPicture?.medium),
            overview: plainText(fromHTML: node.synopsis),
            genres: (node.genres ?? []).compactMap { nonEmpty($0.name) },
            totalEpisodes: max(0, node.numEpisodes ?? 0),
            progress: max(0, listStatus?.numEpisodesWatched ?? 0),
            status: watchStatus(fromMAL: listStatus?.status) ?? .plan,
            rating: clampedRating(listStatus?.score ?? 0),
            year: node.startSeason?.year,
            mediaKind: mediaKind(fromMALType: node.mediaType),
            sequelExternalIds: deduplicated(sequels),
            prequelExternalIds: deduplicated(prequels)
        )
    }

    private static func watchStatus(fromAniList raw: String?) -> WatchStatus? {
        switch raw {
        case "CURRENT", "REPEATING": return .watching
        case "COMPLETED": return .completed
        case "PLANNING": return .plan
        case "PAUSED": return .paused
        case "DROPPED": return .dropped
        default: return nil
        }
    }

    private static func watchStatus(fromMAL raw: String?) -> WatchStatus? {
        switch raw {
        case "watching": return .watching
        case "completed": return .completed
        case "plan_to_watch": return .plan
        case "on_hold": return .paused
        case "dropped": return .dropped
        default: return nil
        }
    }

    private static func mediaKind(fromAniListFormat format: String?) -> String? {
        guard let format = nonEmpty(format) else { return nil }
        return format == "MOVIE" ? "movie" : "series"
    }

    private static func mediaKind(fromMALType mediaType: String?) -> String? {
        guard let mediaType = nonEmpty(mediaType) else { return nil }
        return mediaType.lowercased() == "movie" ? "movie" : "series"
    }

    private static func clampedRating(_ rating: Double) -> Double {
        guard rating.isFinite else { return 0 }
        return min(10, max(0, rating))
    }

    private static func deduplicated(_ ids: [Int]) -> [Int] {
        var seen: Set<Int> = []
        return ids.filter { seen.insert($0).inserted }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Strips HTML tags/entities AniList leaves in descriptions even
    /// with `asHtml: false`, keeping line breaks from `<br>`.
    private static func plainText(fromHTML raw: String?) -> String {
        guard var text = raw, !text.isEmpty else { return "" }
        text = replacing(pattern: "<br\\s*/?>", in: text, with: "\n")
        text = replacing(pattern: "<[^>]+>", in: text, with: "")
        text = decodingNumericEntities(in: text)
        text = text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ") }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    private static func replacing(pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        return regex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: replacement
        )
    }

    private static func decodingNumericEntities(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);") else {
            return text
        }
        var result = text
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result),
                  let valueRange = Range(match.range(at: 1), in: result) else { continue }
            let digits = String(result[valueRange])
            let value: UInt32?
            if digits.hasPrefix("x") || digits.hasPrefix("X") {
                value = UInt32(digits.dropFirst(), radix: 16)
            } else {
                value = UInt32(digits)
            }
            guard let value, let scalar = UnicodeScalar(value) else { continue }
            result.replaceSubrange(fullRange, with: String(scalar))
        }
        return result
    }

    // MARK: - Networking (same style as ExternalSyncService)

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, service: String) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ExternalImportError.message("تعذّرت قراءة رد \(service).")
        }
    }

    /// POSTs GraphQL to AniList with 429 retry (Retry-After aware).
    private func graphQL(token: String, query: String, variables: [String: Any]) async throws -> Data {
        guard let url = URL(string: "https://graphql.anilist.co") else {
            throw ExternalImportError.message("رابط AniList غير صالح.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "query": query,
                "variables": variables
            ])
        } catch {
            throw ExternalImportError.message("تعذّر تجهيز طلب AniList.")
        }

        for attempt in 0..<3 {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw ExternalImportError.message("تعذّر الاتصال بـ AniList.")
            }
            let http = response as? HTTPURLResponse
            let statusCode = http?.statusCode ?? 0
            if statusCode == 429, attempt < 2 {
                await sleepForRetry(http: http, attempt: attempt)
                continue
            }
            let graphQLError = (try? JSONDecoder().decode(ImportGraphQLErrorResponse.self, from: data))?
                .errors?.first?.message
            if statusCode == 401 || statusCode == 403 {
                throw ExternalImportError.message("رمز وصول AniList غير صالح أو منتهٍ.")
            }
            if statusCode == 429 {
                throw ExternalImportError.message("تجاوزنا حد طلبات AniList مؤقتًا، حاول لاحقًا.")
            }
            guard (200..<300).contains(statusCode) else {
                if let graphQLError, !graphQLError.isEmpty {
                    throw ExternalImportError.message("ردّ AniList بخطأ: \(graphQLError)")
                }
                throw ExternalImportError.message("ردّ AniList بخطأ (رمز \(statusCode)).")
            }
            if let graphQLError, !graphQLError.isEmpty {
                throw ExternalImportError.message("ردّ AniList بخطأ: \(graphQLError)")
            }
            return data
        }
        throw ExternalImportError.message("تجاوزنا حد طلبات AniList مؤقتًا، حاول لاحقًا.")
    }

    /// Runs a MAL request with 429 retry (Retry-After aware).
    private func malData(for request: URLRequest) async throws -> Data {
        for attempt in 0..<3 {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw ExternalImportError.message("تعذّر الاتصال بـ MyAnimeList.")
            }
            let http = response as? HTTPURLResponse
            let statusCode = http?.statusCode ?? 0
            if statusCode == 429, attempt < 2 {
                await sleepForRetry(http: http, attempt: attempt)
                continue
            }
            guard (200..<300).contains(statusCode) else {
                if statusCode == 401 || statusCode == 403 {
                    throw ExternalImportError.message("رمز وصول MyAnimeList غير صالح أو منتهٍ.")
                }
                if statusCode == 429 {
                    throw ExternalImportError.message("تجاوزنا حد طلبات MyAnimeList مؤقتًا، حاول لاحقًا.")
                }
                let serverMessage = (try? JSONDecoder().decode(ImportMALErrorResponse.self, from: data))?.message
                if let serverMessage, !serverMessage.isEmpty {
                    throw ExternalImportError.message("ردّ MyAnimeList بخطأ: \(serverMessage)")
                }
                throw ExternalImportError.message("ردّ MyAnimeList بخطأ (رمز \(statusCode)).")
            }
            return data
        }
        throw ExternalImportError.message("تجاوزنا حد طلبات MyAnimeList مؤقتًا، حاول لاحقًا.")
    }

    private func sleepForRetry(http: HTTPURLResponse?, attempt: Int) async {
        var seconds = Double(attempt + 1)
        if let retryAfter = http?.value(forHTTPHeaderField: "Retry-After"),
           let value = Double(retryAfter), value.isFinite {
            seconds = min(max(value, 0.5), 10)
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

// MARK: - Errors and response shapes

private enum ExternalImportError: Error {
    case message(String)

    var message: String {
        switch self {
        case .message(let text): return text
        }
    }
}

private struct ImportGraphQLErrorResponse: Decodable {
    struct GraphQLError: Decodable {
        var message: String?
    }
    var errors: [GraphQLError]?
}

private struct ImportAniListMedia: Decodable {
    struct Title: Decodable {
        var romaji: String?
        var english: String?
        var native: String?
    }
    struct CoverImage: Decodable {
        var large: String?
    }
    struct Relations: Decodable {
        struct Edge: Decodable {
            struct Node: Decodable {
                var id: Int?
            }
            var relationType: String?
            var node: Node?
        }
        var edges: [Edge]?
    }

    var id: Int?
    var idMal: Int?
    var title: Title?
    var coverImage: CoverImage?
    var description: String?
    var genres: [String]?
    var format: String?
    var episodes: Int?
    var seasonYear: Int?
    var relations: Relations?
}

private struct ImportAniListViewerResponse: Decodable {
    struct Payload: Decodable {
        struct Viewer: Decodable {
            var id: Int?
        }
        var viewer: Viewer?

        enum CodingKeys: String, CodingKey {
            case viewer = "Viewer"
        }
    }
    var data: Payload?
}

private struct ImportAniListCollectionResponse: Decodable {
    struct Payload: Decodable {
        struct Collection: Decodable {
            struct List: Decodable {
                struct Entry: Decodable {
                    var status: String?
                    var progress: Int?
                    var score: Double?
                    var media: ImportAniListMedia?
                }
                var entries: [Entry]?
            }
            var lists: [List]?
        }
        var mediaListCollection: Collection?

        enum CodingKeys: String, CodingKey {
            case mediaListCollection = "MediaListCollection"
        }
    }
    var data: Payload?
}

private struct ImportAniListRecommendationsResponse: Decodable {
    struct Payload: Decodable {
        struct Media: Decodable {
            struct Recommendations: Decodable {
                struct Node: Decodable {
                    var mediaRecommendation: ImportAniListMedia?
                }
                var nodes: [Node]?
            }
            var recommendations: Recommendations?
        }
        var media: Media?

        enum CodingKeys: String, CodingKey {
            case media = "Media"
        }
    }
    var data: Payload?
}

private struct ImportMALListStatus: Decodable {
    var status: String?
    var score: Double?
    var numEpisodesWatched: Int?

    enum CodingKeys: String, CodingKey {
        case status
        case score
        case numEpisodesWatched = "num_episodes_watched"
    }
}

private struct ImportMALNode: Decodable {
    struct MainPicture: Decodable {
        var medium: String?
        var large: String?
    }
    struct AlternativeTitles: Decodable {
        var en: String?
        var ja: String?
    }
    struct StartSeason: Decodable {
        var year: Int?
    }
    struct Genre: Decodable {
        var name: String?
    }
    struct Related: Decodable {
        struct Node: Decodable {
            var id: Int?
        }
        var node: Node?
        var relationType: String?

        enum CodingKeys: String, CodingKey {
            case node
            case relationType = "relation_type"
        }
    }

    var id: Int?
    var title: String?
    var mainPicture: MainPicture?
    var alternativeTitles: AlternativeTitles?
    var numEpisodes: Int?
    var mediaType: String?
    var startSeason: StartSeason?
    var genres: [Genre]?
    var synopsis: String?
    var relatedAnime: [Related]?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case mainPicture = "main_picture"
        case alternativeTitles = "alternative_titles"
        case numEpisodes = "num_episodes"
        case mediaType = "media_type"
        case startSeason = "start_season"
        case genres
        case synopsis
        case relatedAnime = "related_anime"
    }
}

private struct ImportMALListResponse: Decodable {
    struct Item: Decodable {
        var node: ImportMALNode?
        var listStatus: ImportMALListStatus?

        enum CodingKeys: String, CodingKey {
            case node
            case listStatus = "list_status"
        }
    }
    struct Paging: Decodable {
        var next: String?
    }
    var data: [Item]?
    var paging: Paging?
}

private struct ImportMALErrorResponse: Decodable {
    var message: String?
    var error: String?
}
