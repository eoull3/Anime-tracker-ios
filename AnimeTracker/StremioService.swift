import Compression
import Foundation

enum StremioError: LocalizedError {
    case network(String)
    case server(String)
    case decoding
    /// The stored authKey is no longer valid; the user must reconnect.
    case reconnectNeeded

    var errorDescription: String? {
        switch self {
        case .network(let message):
            return "تعذّر الاتصال بـ Stremio: \(message)"
        case .server(let message):
            return "ردّ Stremio بخطأ: \(message)"
        case .decoding:
            return "تعذّرت قراءة بيانات Stremio."
        case .reconnectNeeded:
            return "انتهت جلسة Stremio. أعد الربط من الإعدادات."
        }
    }
}

/// Result of creating a Stremio link-login code.
struct StremioLink {
    var code: String
    var link: URL?
}

/// Client for Stremio link login, the library datastore and Cinemeta.
/// The authKey is only ever sent to Stremio's own API and never logged.
struct StremioService {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Link login

    /// Creates a link code the user approves in their Stremio account.
    func createLink() async throws -> StremioLink {
        let url = URL(string: "https://link.stremio.com/api/v2/create?type=Create")!
        let data = try await get(url)
        let response: LinkCreateResponse
        do {
            response = try JSONDecoder().decode(LinkCreateResponse.self, from: data)
        } catch {
            throw StremioError.decoding
        }
        if let error = response.error {
            throw StremioError.server(error.message ?? "رمز \(error.code ?? 0)")
        }
        guard let code = response.code, !code.isEmpty else {
            throw StremioError.decoding
        }
        let link = response.link.flatMap { URL(string: $0) }
            ?? URL(string: "https://link.stremio.com/#\(code)")
        return StremioLink(code: code, link: link)
    }

    /// Polls a link code. Returns the authKey once approved,
    /// or nil while the user has not approved yet (error code 101).
    func pollLink(code: String) async throws -> String? {
        var components = URLComponents(string: "https://link.stremio.com/api/v2/read")!
        components.queryItems = [
            URLQueryItem(name: "type", value: "Read"),
            URLQueryItem(name: "code", value: code)
        ]
        guard let url = components.url else {
            throw StremioError.network("رابط غير صالح")
        }
        let data = try await get(url)
        let response: LinkReadResponse
        do {
            response = try JSONDecoder().decode(LinkReadResponse.self, from: data)
        } catch {
            throw StremioError.decoding
        }
        if let authKey = response.authKey, !authKey.isEmpty {
            return authKey
        }
        if let error = response.error {
            if error.code == 101 {
                return nil // still waiting for approval
            }
            throw StremioError.server(error.message ?? "رمز \(error.code ?? 0)")
        }
        return nil
    }

    // MARK: - Library

    /// Fetches every library item for the account behind `authKey`.
    func fetchLibrary(authKey: String) async throws -> [StremioLibraryItem] {
        let url = URL(string: "https://api.strem.io/api/datastoreGet")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let body: [String: Any] = [
            "authKey": authKey,
            "collection": "libraryItem",
            "all": true,
            "ids": [String]()
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw StremioError.network(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw StremioError.reconnectNeeded
            }
            throw StremioError.server("رمز \(http.statusCode)")
        }

        let decoded: LibraryResponse
        do {
            decoded = try JSONDecoder().decode(LibraryResponse.self, from: data)
        } catch {
            throw StremioError.decoding
        }
        if let error = decoded.error {
            let message = (error.message ?? "").lowercased()
            if message.contains("session") || message.contains("auth") || message.contains("login") {
                throw StremioError.reconnectNeeded
            }
            throw StremioError.server(error.message ?? "رمز \(error.code ?? 0)")
        }
        return decoded.result ?? []
    }

    // MARK: - Cinemeta

    /// Metadata (genres, country, episode list) from Cinemeta for a
    /// series or movie IMDb id. Cached memory + disk (7 days;
    /// "not found" 1 day) so repeat syncs skip the request entirely.
    /// Returns nil when Cinemeta has no entry for the id.
    func fetchCinemeta(imdbId: String, type: String = "series") async throws -> CinemetaMeta? {
        let kind = type == "movie" ? "movie" : "series"
        let cacheKey = "cinemeta:\(kind):\(imdbId)"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey) {
            if cached.isEmpty {
                return nil
            }
            if let decoded = try? JSONDecoder().decode(CinemetaMeta.self, from: cached) {
                return decoded
            }
        }
        let url = URL(string: "https://v3-cinemeta.strem.io/meta/\(kind)/\(imdbId).json")!
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw StremioError.network(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 {
                await MetadataCache.shared.storeMissing(forKey: cacheKey, ttl: 24 * 60 * 60)
                return nil
            }
            guard (200..<300).contains(http.statusCode) else {
                throw StremioError.server("رمز \(http.statusCode)")
            }
        }
        let meta = try? JSONDecoder().decode(CinemetaResponse.self, from: data).meta
        if let meta, let encoded = try? JSONEncoder().encode(meta) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 7 * 24 * 60 * 60)
        } else if meta == nil {
            await MetadataCache.shared.storeMissing(forKey: cacheKey, ttl: 24 * 60 * 60)
        }
        return meta
    }

    // MARK: - Video id parsing

    /// Parsed form of a Stremio `video_id`.
    ///
    /// Known shapes (logical tests):
    /// - `tt1234567:2:5`   -> imdb, season 2, episode 5
    /// - `kitsu:1234:5`    -> kitsu id 1234, episode 5 (NO season;
    ///   the old parser read season 1234, episode 5)
    /// - `mal:1234:5`      -> mal id 1234, episode 5
    /// - `anilist:1234:5`  -> anilist id 1234, episode 5
    /// - `provider:1234:2:5` -> other provider, season 2, episode 5
    /// - `tt1234567`, `kitsu:1234`, `mal:1234` -> movie / whole item
    enum ParsedVideoId: Equatable {
        case episode(provider: String, itemId: String, season: Int?, episode: Int)
        case movie(provider: String, itemId: String)
    }

    static func parseVideoId(_ videoId: String?) -> ParsedVideoId? {
        guard let videoId, !videoId.isEmpty else { return nil }
        let parts = videoId.split(separator: ":").map(String.init)
        guard let first = parts.first, !first.isEmpty else { return nil }

        // IMDb ids start with "tt" followed by digits.
        let isIMDb = first.hasPrefix("tt")
            && first.dropFirst(2).allSatisfy { $0.isNumber }
            && first.count > 2
        if isIMDb {
            if parts.count == 1 {
                return .movie(provider: "imdb", itemId: first)
            }
            if parts.count == 3,
               let season = Int(parts[1]),
               let episode = Int(parts[2]),
               episode > 0 {
                return .episode(provider: "imdb", itemId: first, season: season, episode: episode)
            }
            return nil
        }

        let provider = first.lowercased()
        guard parts.count >= 2, !parts[1].isEmpty else { return nil }
        if parts.count == 2 {
            return .movie(provider: provider, itemId: parts[1])
        }
        if parts.count == 3 {
            // kitsu/mal/anilist (and similar anime addons):
            // provider:itemId:episode — there is no season part.
            guard let episode = Int(parts[2]), episode > 0 else { return nil }
            return .episode(provider: provider, itemId: parts[1], season: nil, episode: episode)
        }
        if parts.count == 4 {
            guard let season = Int(parts[2]),
                  let episode = Int(parts[3]),
                  episode > 0 else { return nil }
            return .episode(provider: provider, itemId: parts[1], season: season, episode: episode)
        }
        return nil
    }

    /// Providers whose ids are anime-specific by construction.
    static func isAnimeProvider(_ provider: String) -> Bool {
        ["kitsu", "mal", "anilist"].contains(provider.lowercased())
    }

    // MARK: - Watched progress (exact episode set)

    /// Exact set of watched absolute episode numbers from a Stremio
    /// state. Sources, unioned:
    /// - `flaggedWatched`: every known episode (movie: {1}).
    /// - The watched bitfield, mapped through the Cinemeta video
    ///   list with the anchor offset (see `bitfieldEpisodeSet`), so
    ///   watching {1,2,5} stays {1,2,5}, not "3 episodes".
    /// - The current `video_id`, only when it passes the watch
    ///   threshold rule (flagged, already in the bitfield, playback
    ///   >= `threshold`, or no playback ratio available for
    ///   compatibility). Only that one
    ///   episode is added — jumping to episode 5 does not invent
    ///   episodes 1-4.
    /// - Parameter threshold: playback fraction (0.5...1.0, default
    ///   0.85) at which the current episode counts as watched.
    ///   User-configurable since Nexep 2.4; clamped here so a bad
    ///   setting can never count a merely-opened episode.
    static func watchedEpisodeSet(
        state: StremioState?,
        totalEpisodes: Int,
        videos: [CinemetaVideo],
        seasons: [SeasonInfo] = [],
        isMovie: Bool = false,
        threshold: Double = 0.85
    ) -> Set<Int> {
        let threshold = min(1.0, max(0.5, threshold))
        guard let state else { return [] }
        if state.flaggedWatched == true {
            if isMovie { return [1] }
            // Eye-marked whole series: every known episode counts,
            // even when TMDB total is unknown but Cinemeta lists
            // the videos (Nexep 2.6).
            let regularCount = sortedVideos(videos).filter { ($0.season ?? 1) > 0 }.count
            let known = max(totalEpisodes, regularCount)
            if known > 0 { return Set(1...known) }
        }

        var result = bitfieldEpisodeSet(state.watched, videos: videos, seasons: seasons)

        if let parsed = parseVideoId(state.videoId) {
            switch parsed {
            case .movie:
                if isMovie, currentEpisodeCounts(
                    state: state, alreadyWatched: result.contains(1), threshold: threshold
                ) {
                    result.insert(1)
                }
            case .episode(_, _, let season, let episode):
                if let absolute = absoluteEpisode(
                    season: season,
                    episode: episode,
                    videos: videos,
                    seasons: seasons
                ), currentEpisodeCounts(
                    state: state, alreadyWatched: result.contains(absolute), threshold: threshold
                ) {
                    result.insert(absolute)
                }
            }
        }

        result = result.filter { $0 > 0 }
        // Cap by the larger of TMDB total and the Cinemeta list:
        // when season splits differ (e.g. JoJo parts), TMDB's
        // total alone could silently drop watched episodes.
        let regularCount = sortedVideos(videos).filter { ($0.season ?? 1) > 0 }.count
        let cap = max(totalEpisodes, regularCount)
        if cap > 0 {
            result = result.filter { $0 <= cap }
        }
        return result
    }

    /// Count form kept for callers that only need a number.
    static func watchedCount(
        state: StremioState?,
        totalEpisodes: Int,
        videos: [CinemetaVideo],
        threshold: Double = 0.85
    ) -> Int {
        watchedEpisodeSet(
            state: state, totalEpisodes: totalEpisodes, videos: videos, threshold: threshold
        ).count
    }

    /// The watch-threshold rule for the current episode: opening
    /// an episode must not count it. Counts when flagged, already
    /// bitfield-watched, playback reached `threshold` (default
    /// 85%), or no ratio is available.
    private static func currentEpisodeCounts(
        state: StremioState,
        alreadyWatched: Bool,
        threshold: Double = 0.85
    ) -> Bool {
        if state.flaggedWatched == true || alreadyWatched {
            return true
        }
        guard let duration = state.duration, duration > 0,
              let timeOffset = state.timeOffset else {
            return true
        }
        // A present-but-zero offset means merely opened: not watched.
        return timeOffset / duration >= min(1.0, max(0.5, threshold))
    }

    /// Absolute (series-wide) episode number for a season/episode
    /// pair, using TMDB season sizes when available, else the
    /// Cinemeta list, else season 1 / no-season positions only.
    static func absoluteEpisode(
        season: Int?,
        episode: Int,
        videos: [CinemetaVideo],
        seasons: [SeasonInfo]
    ) -> Int? {
        guard episode > 0 else { return nil }
        guard let season else {
            // kitsu/mal/anilist episode numbers are already absolute
            // within their (per-season) entry; for a single-entry
            // local model they are the best absolute estimate.
            return episode
        }
        if season == 0 {
            return nil // special; not part of regular numbering
        }
        // Stremio numbers episodes by its Cinemeta list, so when
        // that list contains this exact season/episode its position
        // among regular videos is the absolute number. TMDB season
        // splits can differ (JoJo parts), and preferring TMDB here
        // mapped watched episodes to wrong numbers (Nexep 2.6).
        let regularVideos = sortedVideos(videos).filter { ($0.season ?? 1) > 0 }
        if let index = regularVideos.firstIndex(where: {
            ($0.season ?? 1) == season && ($0.episodeNumber ?? 0) == episode
        }) {
            return index + 1
        }
        if !seasons.isEmpty {
            var offset = 0
            for info in seasons.sorted(by: { $0.seasonNumber < $1.seasonNumber }) {
                if info.seasonNumber == season {
                    return offset + episode
                }
                if info.seasonNumber > 0, info.seasonNumber < season {
                    offset += info.episodeCount
                }
            }
            return offset + episode
        }
        let regular = sortedVideos(videos).filter { ($0.season ?? 1) > 0 }
        if !regular.isEmpty {
            let earlier = regular.filter { ($0.season ?? 1) < season }.count
            let inSeason = regular.filter {
                ($0.season ?? 1) == season && ($0.episodeNumber ?? 0) <= episode
            }.count
            if earlier + inSeason > 0 {
                return earlier + inSeason
            }
        }
        return season == 1 ? episode : nil
    }

    /// Videos in Stremio's bitfield order: season, then episode,
    /// then release date. Videos without series info (season nil
    /// from Cinemeta specials) sort first, matching stremio-core.
    static func sortedVideos(_ videos: [CinemetaVideo]) -> [CinemetaVideo] {
        videos.sorted {
            let leftSeason = $0.season ?? -1
            let rightSeason = $1.season ?? -1
            if leftSeason != rightSeason { return leftSeason < rightSeason }
            let leftEpisode = $0.episodeNumber ?? 0
            let rightEpisode = $1.episodeNumber ?? 0
            if leftEpisode != rightEpisode { return leftEpisode < rightEpisode }
            return ($0.released ?? "") < ($1.released ?? "")
        }
    }

    /// Decodes the watched bitfield
    /// `"{anchorVideoId}:{anchorLength}:{base64 zlib}"` into the
    /// exact watched episode set.
    ///
    /// The anchor video id itself contains colons, so only the last
    /// two components are length and payload. Example:
    /// `tt2934286:1:5:5:<payload>` -> anchor `tt2934286:1:5`,
    /// anchorLength 5 (the video list had 5 entries when written,
    /// and the anchor was the last of them).
    ///
    /// Bit i (byte i/8, bit i%8, LSB first) corresponds to position
    /// i in the sorted video list at write time. If the list has
    /// since grown/shrunk, stremio-core re-anchors: the anchor's
    /// current index `a` gives `offset = anchorLength - a - 1`, and
    /// current position i reads old bit `i + offset`.
    ///
    /// Specials (season 0) occupy bit positions but map to no
    /// absolute episode, so they never shift regular numbering.
    /// Without a video list (kitsu/mal/anilist), bit i is episode
    /// i+1 of that entry.
    static func bitfieldEpisodeSet(
        _ watched: String?,
        videos: [CinemetaVideo],
        seasons: [SeasonInfo] = []
    ) -> Set<Int> {
        guard let bits = decodeBitfield(watched) else { return [] }
        let ordered = sortedVideos(videos)

        guard !ordered.isEmpty else {
            var result: Set<Int> = []
            for index in 0..<bits.anchorLength where bits.isSet(index) {
                result.insert(index + 1)
            }
            return result
        }

        var offset = 0
        if let anchorIndex = ordered.firstIndex(where: { $0.id == bits.anchorVideoId }) {
            offset = bits.anchorLength - anchorIndex - 1
        }

        var result: Set<Int> = []
        for (index, video) in ordered.enumerated() {
            let bitIndex = index + offset
            guard bitIndex >= 0, bits.isSet(bitIndex) else { continue }
            let season = video.season ?? 1
            guard season > 0, let episode = video.episodeNumber, episode > 0 else {
                continue
            }
            if let absolute = absoluteEpisode(
                season: season,
                episode: episode,
                videos: videos,
                seasons: seasons
            ) {
                result.insert(absolute)
            }
        }
        return result
    }

    struct DecodedBitfield {
        var anchorVideoId: String
        var anchorLength: Int
        var bytes: [UInt8]

        func isSet(_ index: Int) -> Bool {
            guard index >= 0 else { return false }
            let byteIndex = index / 8
            guard byteIndex < bytes.count else { return false }
            return bytes[byteIndex] & (1 << UInt8(index % 8)) != 0
        }
    }

    static func decodeBitfield(_ watched: String?) -> DecodedBitfield? {
        guard let watched, !watched.isEmpty else { return nil }
        let parts = watched.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 3,
              let anchorLength = Int(parts[parts.count - 2]),
              anchorLength > 0,
              let compressed = Data(base64Encoded: String(parts[parts.count - 1])),
              let decompressed = zlibDecompress(compressed)
        else {
            return nil
        }
        let anchor = parts.dropLast(2).joined(separator: ":")
        return DecodedBitfield(
            anchorVideoId: anchor,
            anchorLength: anchorLength,
            bytes: [UInt8](decompressed)
        )
    }

    /// Count of set bits in the watched bitfield (legacy helper).
    static func watchedBitCount(_ watched: String?) -> Int? {
        guard let bits = decodeBitfield(watched) else { return nil }
        var count = 0
        for index in 0..<bits.anchorLength where bits.isSet(index) {
            count += 1
        }
        return count
    }

    /// Cumulative count implied by a video_id, kept for callers
    /// that need a position rather than a set. Now provider-aware:
    /// `kitsu:1234:5` is episode 5, not season 1234.
    static func cumulativeCount(videoId: String?, videos: [CinemetaVideo]) -> Int? {
        guard let parsed = parseVideoId(videoId) else { return nil }
        switch parsed {
        case .movie:
            return 1
        case .episode(_, _, let season, let episode):
            return absoluteEpisode(season: season, episode: episode, videos: videos, seasons: [])
        }
    }

    /// Zlib decompression with a bounded output buffer (1 MB).
    /// Apple's COMPRESSION_ZLIB expects raw DEFLATE, so a zlib-wrapped
    /// payload is retried without its 2-byte header.
    static func zlibDecompress(_ data: Data) -> Data? {
        if let result = rawDecompress(data) {
            return result
        }
        if data.count > 2 {
            return rawDecompress(data.dropFirst(2))
        }
        return nil
    }

    private static func rawDecompress(_ data: Data) -> Data? {
        let capacity = 1_048_576 // 1 MB bound
        var destination = [UInt8](repeating: 0, count: capacity)
        let written: Int = data.withUnsafeBytes { sourceBuffer in
            guard let source = sourceBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return 0
            }
            return compression_decode_buffer(
                &destination, capacity,
                source, data.count,
                nil, COMPRESSION_ZLIB
            )
        }
        guard written > 0 else { return nil }
        return Data(destination.prefix(written))
    }

    // MARK: - Networking helper

    private func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw StremioError.network(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw StremioError.server("رمز \(http.statusCode)")
        }
        return data
    }
}

// MARK: - Flexible response shapes

private struct StremioAPIError: Decodable {
    var code: Int?
    var message: String?

    enum CodingKeys: String, CodingKey {
        case code
        case message
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let int = try? container.decodeIfPresent(Int.self, forKey: .code) {
            code = int
        } else if let string = try? container.decodeIfPresent(String.self, forKey: .code) {
            code = Int(string)
        }
        message = try container.decodeIfPresent(String.self, forKey: .message)
    }
}

/// { result: { code, link, qrcode } } — also tolerates the fields
/// appearing at the top level.
private struct LinkCreateResponse: Decodable {
    var code: String?
    var link: String?
    var error: StremioAPIError?

    private struct ResultPayload: Decodable {
        var code: FlexibleString?
        var link: String?
        var qrcode: String?
    }

    enum CodingKeys: String, CodingKey {
        case result
        case code
        case link
        case error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        error = try container.decodeIfPresent(StremioAPIError.self, forKey: .error)
        if let result = try container.decodeIfPresent(ResultPayload.self, forKey: .result) {
            code = result.code?.value
            link = result.link
        } else {
            code = try container.decodeIfPresent(FlexibleString.self, forKey: .code)?.value
            link = try container.decodeIfPresent(String.self, forKey: .link)
        }
    }
}

/// { result: { authKey, ... } } once approved; { error: { code: 101 } }
/// while pending. Also tolerates authKey at the top level.
private struct LinkReadResponse: Decodable {
    var authKey: String?
    var error: StremioAPIError?

    private struct ResultPayload: Decodable {
        var authKey: String?
    }

    enum CodingKeys: String, CodingKey {
        case result
        case authKey
        case error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        error = try container.decodeIfPresent(StremioAPIError.self, forKey: .error)
        if let result = try container.decodeIfPresent(ResultPayload.self, forKey: .result) {
            authKey = result.authKey
        }
        if authKey == nil {
            authKey = try container.decodeIfPresent(String.self, forKey: .authKey)
        }
    }
}

/// { result: [items] } or { error: { code, message } }.
private struct LibraryResponse: Decodable {
    var result: [StremioLibraryItem]?
    var error: StremioAPIError?
}
