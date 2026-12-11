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

    /// Series metadata (genres, country, episode list) from Cinemeta.
    /// Returns nil when Cinemeta has no entry for the IMDb id.
    func fetchCinemeta(imdbId: String) async throws -> CinemetaMeta? {
        let url = URL(string: "https://v3-cinemeta.strem.io/meta/series/\(imdbId).json")!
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
                return nil
            }
            guard (200..<300).contains(http.statusCode) else {
                throw StremioError.server("رمز \(http.statusCode)")
            }
        }
        do {
            return try JSONDecoder().decode(CinemetaResponse.self, from: data).meta
        } catch {
            return nil
        }
    }

    // MARK: - Watched progress

    /// Best estimate of watched episodes from a Stremio state:
    /// flaggedWatched, the watched bitfield, and the last video_id,
    /// taking the largest sensible value, capped by `total` when known.
    ///
    /// Smart 85% rule for the *current* episode (the one in `video_id`):
    /// merely opening an episode must not count it as watched. The
    /// current episode counts only when the item is flaggedWatched, the
    /// watched bitfield already includes it, or playback reached at
    /// least 85% (`timeOffset / duration >= 0.85`, when both are known
    /// and positive). Concretely:
    /// - The bitfield candidate is used as-is (Stremio only sets a bit
    ///   for episodes it considers watched).
    /// - The video_id candidate is the cumulative count up to and
    ///   including the current episode, except when a playback ratio is
    ///   available and below 85% — then only the episodes *before* the
    ///   current one count (cumulative - 1).
    /// - When no ratio is available (duration/timeOffset missing or
    ///   zero), the video_id candidate counts as before, for
    ///   compatibility with states that carry no playback position.
    /// - flaggedWatched with a known total returns the total.
    ///
    /// This never lowers stored progress on its own: the caller takes
    /// `max(existing, watchedCount(...))` when merging.
    static func watchedCount(state: StremioState?, totalEpisodes: Int, videos: [CinemetaVideo]) -> Int {
        guard let state else { return 0 }
        if state.flaggedWatched == true, totalEpisodes > 0 {
            return totalEpisodes
        }

        var candidates: [Int] = []
        if let bitCount = watchedBitCount(state.watched) {
            candidates.append(bitCount)
        }
        if let cumulative = cumulativeCount(videoId: state.videoId, videos: videos) {
            candidates.append(currentEpisodeCount(
                cumulative: cumulative,
                state: state
            ))
        }

        var watched = candidates.max() ?? 0
        if totalEpisodes > 0 {
            watched = min(watched, totalEpisodes)
        }
        return max(0, watched)
    }

    /// Applies the 85% rule to the cumulative count implied by the
    /// current `video_id` (see `watchedCount`).
    private static func currentEpisodeCount(cumulative: Int, state: StremioState) -> Int {
        if state.flaggedWatched == true {
            return cumulative
        }
        guard let duration = state.duration, duration > 0,
              let timeOffset = state.timeOffset, timeOffset > 0 else {
            // No usable playback ratio: keep the previous behaviour.
            return cumulative
        }
        return timeOffset / duration >= 0.85
            ? cumulative
            : max(0, cumulative - 1)
    }

    /// Decodes the watched bitfield "{anchorVideoId}:{anchorLength}:{base64 zlib}"
    /// and counts the set bits. The anchor video id itself contains colons,
    /// so only the last two components are length and payload.
    static func watchedBitCount(_ watched: String?) -> Int? {
        guard let watched, !watched.isEmpty else { return nil }
        let parts = watched.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }

        let payload = String(parts[parts.count - 1])
        let anchorLength = Int(parts[parts.count - 2])

        guard let compressed = Data(base64Encoded: payload) else { return nil }
        guard let decompressed = zlibDecompress(compressed) else { return nil }

        var count = decompressed.reduce(0) { $0 + $1.nonzeroBitCount }
        if let anchorLength, anchorLength > 0 {
            count = min(count, anchorLength)
        }
        return count
    }

    /// Cumulative episode count implied by a video_id like
    /// "tt1234567:2:5" (season 2, episode 5), using the Cinemeta
    /// episode list when available.
    static func cumulativeCount(videoId: String?, videos: [CinemetaVideo]) -> Int? {
        guard let videoId, !videoId.isEmpty else { return nil }

        let regular = videos
            .filter { ($0.season ?? 1) > 0 }
            .sorted {
                let leftSeason = $0.season ?? 1
                let rightSeason = $1.season ?? 1
                if leftSeason != rightSeason { return leftSeason < rightSeason }
                return ($0.episodeNumber ?? 0) < ($1.episodeNumber ?? 0)
            }

        if let index = regular.firstIndex(where: { $0.id == videoId }) {
            return index + 1
        }

        let parts = videoId.split(separator: ":")
        guard parts.count >= 3,
              let season = Int(parts[parts.count - 2]),
              let episode = Int(parts[parts.count - 1]),
              season > 0, episode > 0 else {
            return nil
        }

        if !regular.isEmpty {
            let earlierSeasons = regular.filter { ($0.season ?? 1) < season }.count
            let inSeason = regular.filter {
                ($0.season ?? 1) == season && ($0.episodeNumber ?? 0) <= episode
            }.count
            if earlierSeasons + inSeason > 0 {
                return earlierSeasons + inSeason
            }
        }
        // Without an episode list we can only trust a first-season position.
        return season == 1 ? episode : nil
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
