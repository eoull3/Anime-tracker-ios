import Foundation

/// Outcome of pushing the local list to an external service.
/// Ids/mappings/fingerprints discovered during sync are keyed by
/// local entry id so the caller can persist them. `warnings` are
/// non-fatal problems (capped progress, ambiguous season, remote
/// progress higher than local) reported instead of silently
/// uploading a wrong number.
struct ExternalSyncOutcome {
    var updated: Int = 0
    var updatedSegments: Int = 0
    var skippedUnchanged: Int = 0
    /// Non-anime entries skipped (AniList/MAL are anime-only).
    /// All current entries are anime; this guards the prepared
    /// mediaKind structure for a future expansion.
    var skippedNonAnime: Int = 0
    var failures: [String] = []
    var warnings: [String] = []
    var anilistIds: [UUID: Int] = [:]
    var malIds: [UUID: Int] = [:]
    var seasonMappings: [UUID: [ExternalSeasonMapping]] = [:]
    var anilistFingerprints: [UUID: String] = [:]
    var malFingerprints: [UUID: String] = [:]
    /// Remote progress higher than local (Anitr 2.9).
    var conflicts: [ProgressConflict] = []
}

/// One AniList/MyAnimeList entry (one season/cour), unified.
private struct ExternalMedia {
    var id: Int
    var malId: Int?
    var titles: [String] = []
    var format: String?
    var episodes: Int?
    var year: Int?
    var sequelIds: [Int] = []
    var prequelIds: [Int] = []
    var nextAiringEpisode: Int?
}

private struct RemoteListState {
    var status: WatchStatus?
    var progress: Int
}

private enum ExternalKind {
    case anilist
    case mal

    var label: String { self == .anilist ? "AniList" : "MyAnimeList" }
}

/// Pushes the local list to AniList (GraphQL) or MyAnimeList (REST).
///
/// Multi-season handling: AniList/MAL have one entry per
/// season/cour while Anitr stores one entry with absolute episode
/// numbers, so sync resolves the sequel chain, allocates the exact
/// watched set across segments capped by each segment's episode
/// count, and uploads each segment with its own status. Ambiguous
/// matches upload nothing and are reported. Before uploading, the
/// current remote state is pulled and merged by maximum, so a
/// completed/higher remote entry is never downgraded. Unchanged
/// entries (fingerprint match) are skipped entirely.
struct ExternalSyncService {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    private func pause() async {
        try? await Task.sleep(nanoseconds: 150_000_000)
    }

    // MARK: - Public entry points

    func syncAniList(token: String, entries: [AnimeEntry]) async -> ExternalSyncOutcome {
        await sync(kind: .anilist, token: token, entries: entries)
    }

    func syncMyAnimeList(token: String, entries: [AnimeEntry]) async -> ExternalSyncOutcome {
        await sync(kind: .mal, token: token, entries: entries)
    }

    private func sync(kind: ExternalKind, token: String, entries: [AnimeEntry]) async -> ExternalSyncOutcome {
        var outcome = ExternalSyncOutcome()
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            outcome.failures.append("لم يُدخل رمز وصول \(kind.label).")
            return outcome
        }
        let scoreFormat = kind == .anilist
            ? (try? await fetchAniListScoreFormat(token: token)) ?? "POINT_10_DECIMAL"
            : "POINT_10_DECIMAL"

        for entry in entries {
            if Task.isCancelled { break }
            guard entry.isAnime else {
                outcome.skippedNonAnime += 1
                continue
            }
            let fingerprint = Self.fingerprint(for: entry, kind: kind)
            let storedFingerprint = kind == .anilist
                ? entry.lastAniListUploadFingerprint
                : entry.lastMALUploadFingerprint
            let hasStoredId = kind == .anilist ? entry.anilistId != nil : entry.malId != nil
            if storedFingerprint == fingerprint, hasStoredId {
                outcome.skippedUnchanged += 1
                continue
            }
            do {
                let uploaded = try await syncEntry(
                    kind: kind,
                    token: token,
                    entry: entry,
                    scoreFormat: scoreFormat,
                    outcome: &outcome
                )
                if uploaded > 0 {
                    outcome.updated += 1
                    outcome.updatedSegments += uploaded
                    if kind == .anilist {
                        outcome.anilistFingerprints[entry.id] = fingerprint
                    } else {
                        outcome.malFingerprints[entry.id] = fingerprint
                    }
                }
            } catch let error as ExternalSyncError {
                outcome.failures.append("«\(entry.title)»: \(error.message)")
            } catch {
                outcome.failures.append("«\(entry.title)»: تعذّر الاتصال بـ \(kind.label).")
            }
            await pause()
        }
        return outcome
    }

    private static func fingerprint(for entry: AnimeEntry, kind: ExternalKind) -> String {
        let mappings = (entry.externalSeasonMappings ?? [])
            .map { "\($0.segmentIndex):\($0.anilistId ?? 0):\($0.malId ?? 0)" }
            .joined(separator: ",")
        return [
            entry.status.rawValue,
            entry.watchedSet.sorted().map(String.init).joined(separator: ","),
            String(entry.rating),
            String(entry.totalEpisodes),
            mappings,
            kind == .anilist ? String(entry.anilistId ?? 0) : String(entry.malId ?? 0)
        ].joined(separator: "|")
    }

    /// Syncs one entry across its season chain. Returns segments uploaded.
    private func syncEntry(
        kind: ExternalKind,
        token: String,
        entry: AnimeEntry,
        scoreFormat: String,
        outcome: inout ExternalSyncOutcome
    ) async throws -> Int {
        let chain = try await resolveChain(kind: kind, token: token, entry: entry, outcome: &outcome)
        guard !chain.isEmpty else { return 0 }

        // Persist discovered ids/mappings.
        var mappings: [ExternalSeasonMapping] = []
        for (index, media) in chain.enumerated() {
            mappings.append(ExternalSeasonMapping(
                segmentIndex: index,
                anilistId: kind == .anilist ? media.id : nil,
                malId: kind == .mal ? media.id : media.malId,
                episodeCount: media.episodes
            ))
        }
        outcome.seasonMappings[entry.id] = mappings
        if let first = chain.first {
            if kind == .anilist {
                outcome.anilistIds[entry.id] = first.id
                if let malId = first.malId { outcome.malIds[entry.id] = malId }
            } else {
                outcome.malIds[entry.id] = first.id
            }
        }

        let allocations = allocate(entry: entry, chain: chain, outcome: &outcome)
        var uploaded = 0
        var remoteProgressTotal = 0
        var sawRemoteState = false
        for allocation in allocations {
            let remote = try? await fetchRemoteState(kind: kind, token: token, mediaId: allocation.media.id)
            var progress = allocation.progress
            var status = allocation.status
            if let remote {
                sawRemoteState = true
                remoteProgressTotal += max(0, remote.progress)
                if remote.progress > progress {
                    outcome.warnings.append(
                        "«\(entry.title)» موسم \(allocation.index + 1): تقدم \(kind.label) (\(remote.progress)) أعلى من المحلي (\(progress))، أبقينا الأعلى")
                    progress = remote.progress
                }
                if let remoteStatus = remote.status,
                   Self.statusRank(remoteStatus) > Self.statusRank(status) {
                    outcome.warnings.append(
                        "«\(entry.title)» موسم \(allocation.index + 1): حالة \(kind.label) متقدمة أكثر، ما نزّلناها")
                    status = remoteStatus
                }
            }
            if allocation.cap > 0 {
                progress = min(progress, allocation.cap)
                if progress >= allocation.cap, status != .completed {
                    status = .completed
                }
            }
            let shouldUpload = progress > 0
                || (allocation.index == 0 && status == .plan)
                || remote != nil
            guard shouldUpload else { continue }
            try await upload(
                kind: kind,
                token: token,
                mediaId: allocation.media.id,
                status: status,
                progress: progress,
                rating: progress > 0 ? entry.rating : 0,
                scoreFormat: scoreFormat
            )
            uploaded += 1
            await pause()
        }
        if sawRemoteState, remoteProgressTotal > entry.watchedEpisodes {
            outcome.conflicts.append(ProgressConflict(
                entryId: entry.id,
                title: entry.title,
                service: kind.label,
                localProgress: entry.watchedEpisodes,
                remoteProgress: remoteProgressTotal))
        }
        return uploaded
    }

    private static func statusRank(_ status: WatchStatus) -> Int {
        switch status {
        case .plan: return 0
        case .paused, .dropped: return 1
        case .watching: return 2
        case .completed: return 3
        }
    }

    private struct Allocation {
        var index: Int
        var media: ExternalMedia
        var progress: Int
        var status: WatchStatus
        var cap: Int
    }

    /// Splits the exact watched set across chain segments, capped
    /// by each segment's known episode count.
    private func allocate(
        entry: AnimeEntry,
        chain: [ExternalMedia],
        outcome: inout ExternalSyncOutcome
    ) -> [Allocation] {
        var allocations: [Allocation] = []
        var offset = 0
        let watched = entry.watchedSet
        let lastProgressIndex = chain.indices.last { index in
            let start = offsetFor(chain: chain, entry: entry, upTo: index)
            let cap = segmentCap(entry: entry, chain: chain, index: index, offset: start)
            return watched.contains { $0 > start && $0 <= start + max(cap, 1) }
        }
        for (index, media) in chain.enumerated() {
            var cap = segmentCap(entry: entry, chain: chain, index: index, offset: offset)
            let rangeProgress = watched.filter { $0 > offset && (cap == 0 || $0 <= offset + cap) }.count
            if cap == 0 {
                cap = rangeProgress
                if rangeProgress > 0 {
                    outcome.warnings.append(
                        "«\(entry.title)» موسم \(index + 1): عدد حلقاته غير معروف، رفعنا \(rangeProgress) فقط")
                }
            }
            let progress = min(rangeProgress, cap)
            let status: WatchStatus
            if cap > 0, progress >= cap {
                status = .completed
            } else if progress > 0 {
                if index == lastProgressIndex,
                   entry.status == .paused || entry.status == .dropped {
                    status = entry.status
                } else {
                    status = .watching
                }
            } else if index == 0 {
                status = entry.status == .completed ? .completed : .plan
            } else {
                status = .plan
            }
            allocations.append(Allocation(index: index, media: media, progress: progress, status: status, cap: cap))
            offset += cap
        }
        if let maxWatched = watched.max(), maxWatched > offset, offset > 0 {
            outcome.warnings.append(
                "«\(entry.title)»: عندك تقدم حتى حلقة \(maxWatched) لكن مواسم \(chain.count) تغطي \(offset) فقط، رفعنا المغطى وقيّدنا الباقي")
        }
        if (entry.seasons ?? []).isEmpty, chain.count == 1,
           let episodes = chain.first?.episodes,
           entry.watchedEpisodes > episodes {
            outcome.warnings.append(
                "«\(entry.title)»: ما عندنا خريطة مواسم، قيّدنا الرفع بعدد حلقات الإدخال (\(episodes))")
        }
        return allocations
    }

    private func offsetFor(chain: [ExternalMedia], entry: AnimeEntry, upTo index: Int) -> Int {
        var offset = 0
        for i in 0..<index {
            offset += segmentCap(entry: entry, chain: chain, index: i, offset: offset)
        }
        return offset
    }

    private func segmentCap(entry: AnimeEntry, chain: [ExternalMedia], index: Int, offset: Int) -> Int {
        let media = chain[index]
        if let episodes = media.episodes, episodes > 0 { return episodes }
        if let next = media.nextAiringEpisode, next > 1 { return next - 1 }
        if let seasons = entry.seasons, index < seasons.count {
            return seasons[index].episodeCount
        }
        if entry.totalEpisodes > offset {
            return entry.totalEpisodes - offset
        }
        return 0
    }

    // MARK: - Chain resolution

    private func resolveChain(
        kind: ExternalKind,
        token: String,
        entry: AnimeEntry,
        outcome: inout ExternalSyncOutcome
    ) async throws -> [ExternalMedia] {
        var root: ExternalMedia?
        let storedId = (entry.externalSeasonMappings ?? [])
            .first { $0.segmentIndex == 0 }
            .flatMap { kind == .anilist ? $0.anilistId : $0.malId }
            ?? (kind == .anilist ? entry.anilistId : entry.malId)
        if let storedId {
            root = try? await fetchMedia(kind: kind, token: token, id: storedId)
        }
        if root == nil {
            root = try await searchRoot(kind: kind, token: token, entry: entry, outcome: &outcome)
        }
        guard var current = root else {
            outcome.failures.append("«\(entry.title)»: لم يُعثر عليه في \(kind.label) بثقة كافية، ما رفعنا شيئًا.")
            return []
        }

        if entry.isMovie {
            return [current]
        }

        // Walk prequels to the true first segment (a stored/Stremio
        // id may point at a later season).
        var guardCount = 0
        while guardCount < 10 {
            guardCount += 1
            let prequels = current.prequelIds.filter { $0 != current.id }
            guard prequels.count == 1, let prequelId = prequels.first,
                  let prequel = try? await fetchMedia(kind: kind, token: token, id: prequelId),
                  isTVLike(prequel)
            else { break }
            current = prequel
            await pause()
        }

        var chain: [ExternalMedia] = [current]
        var seen: Set<Int> = [current.id]
        let target = max(entry.totalEpisodes, entry.watchedSet.max() ?? 0)
        while chain.count < 30 {
            let covered = chain.reduce(0) { $0 + ($1.episodes ?? 0) }
            if target > 0, covered >= target { break }
            guard let last = chain.last else { break }
            var candidates: [ExternalMedia] = []
            for sequelId in last.sequelIds where !seen.contains(sequelId) {
                if let media = try? await fetchMedia(kind: kind, token: token, id: sequelId),
                   isTVLike(media) {
                    candidates.append(media)
                }
                await pause()
            }
            guard !candidates.isEmpty else { break }
            let chosen: ExternalMedia
            if candidates.count == 1 {
                chosen = candidates[0]
            } else {
                let scored = candidates
                    .map { ($0, sequelScore($0, after: last, entry: entry)) }
                    .sorted { $0.1 > $1.1 }
                if scored.count > 1, scored[0].1 - scored[1].1 < 10 {
                    outcome.warnings.append(
                        "«\(entry.title)»: أكثر من تكملة محتملة بعد الموسم \(chain.count)، وقفنا عندها وما خمّنا")
                    break
                }
                chosen = scored[0].0
            }
            chain.append(chosen)
            seen.insert(chosen.id)
        }
        return chain
    }

    private func isTVLike(_ media: ExternalMedia) -> Bool {
        guard let format = media.format?.uppercased() else { return true }
        return ["TV", "TV_SHORT", "ONA", "TV_SHORTS"].contains(format)
    }

    private func sequelScore(_ media: ExternalMedia, after previous: ExternalMedia, entry: AnimeEntry) -> Int {
        var score = 0
        if let year = media.year, let previousYear = previous.year, year >= previousYear {
            score += 20
        }
        let entryTitles = Self.normalizedTitles(for: entry)
        for title in media.titles {
            let normalized = Self.normalize(title)
            if entryTitles.contains(where: { normalized.hasPrefix($0) || $0.hasPrefix(normalized) }) {
                score += 30
            }
        }
        if media.episodes != nil { score += 10 }
        return score
    }

    // MARK: - Search with verification

    private func searchRoot(
        kind: ExternalKind,
        token: String,
        entry: AnimeEntry,
        outcome: inout ExternalSyncOutcome
    ) async throws -> ExternalMedia? {
        // English/romaji first, then original, then local title.
        var queries: [String] = []
        for candidate in [entry.englishTitle, entry.originalTitle, entry.title] {
            if let candidate {
                let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !queries.contains(trimmed) {
                    queries.append(trimmed)
                }
            }
        }
        var candidatesById: [Int: ExternalMedia] = [:]
        for query in queries {
            let results = try await search(kind: kind, token: token, query: query)
            for media in results {
                candidatesById[media.id] = media
            }
            await pause()
            // Exact title hit is enough; do not burn more queries.
            let exact = candidatesById.values.contains {
                matchScore($0, entry: entry) >= 100
            }
            if exact { break }
        }
        let scored = candidatesById.values
            .filter { entry.isMovie ? isMovieLike($0) : isTVLike($0) }
            .map { ($0, matchScore($0, entry: entry)) }
            .sorted { $0.1 > $1.1 }
        guard let best = scored.first, best.1 >= 40 else {
            return nil
        }
        if scored.count > 1, best.1 - scored[1].1 < 10 {
            outcome.warnings.append(
                "«\(entry.title)»: نتائج \(kind.label) متقاربة وما قدرنا نميّز الصح، ما رفعنا شيئًا")
            return nil
        }
        return best.0
    }

    private func isMovieLike(_ media: ExternalMedia) -> Bool {
        guard let format = media.format?.uppercased() else { return true }
        return format == "MOVIE"
    }

    private func matchScore(_ media: ExternalMedia, entry: AnimeEntry) -> Int {
        var score = 0
        let entryTitles = Self.normalizedTitles(for: entry)
        for title in media.titles {
            let normalized = Self.normalize(title)
            if entryTitles.contains(normalized) {
                score = max(score, 100)
            } else if entryTitles.contains(where: {
                normalized.contains($0) || $0.contains(normalized)
            }) {
                score = max(score, 50)
            }
        }
        if let year = media.year, let entryYear = entry.firstAirYear {
            score += year == entryYear ? 30 : -20
        }
        if entry.isMovie {
            if isMovieLike(media) { score += 20 }
        } else if isTVLike(media) {
            score += 20
        }
        let expected = entry.seasons?.first?.episodeCount ?? entry.totalEpisodes
        if let episodes = media.episodes, expected > 0 {
            if episodes == expected { score += 20 }
            else if episodes < expected, entry.totalEpisodes > episodes { score += 10 }
        }
        return score
    }

    private static func normalizedTitles(for entry: AnimeEntry) -> [String] {
        [entry.englishTitle, entry.originalTitle, entry.title]
            .compactMap { $0 }
            .map(normalize)
            .filter { !$0.isEmpty }
    }

    private static func normalize(_ title: String) -> String {
        title.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // MARK: - AniList API

    private static let anilistMediaFields = """
    id idMal title { romaji english native } synonyms format episodes
    seasonYear startDate { year } status nextAiringEpisode { episode }
    relations { edges { relationType node { id format } } }
    """

    private func search(kind: ExternalKind, token: String, query: String) async throws -> [ExternalMedia] {
        switch kind {
        case .anilist:
            let graphQLQuery = """
            query ($search: String) {
              Page(perPage: 10) {
                media(search: $search, type: ANIME, sort: SEARCH_MATCH) {
                  \(Self.anilistMediaFields)
                }
              }
            }
            """
            let data = try await graphQL(token: token, query: graphQLQuery, variables: ["search": query])
            let response = try decode(AniListPageResponse.self, from: data, service: "AniList")
            return (response.data?.page?.media ?? []).map { $0.externalMedia }
        case .mal:
            var components = URLComponents(string: "https://api.myanimelist.net/v2/anime")!
            components.queryItems = [
                URLQueryItem(name: "q", value: String(query.prefix(64))),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "fields", value: Self.malFields)
            ]
            guard let url = components.url else {
                throw ExternalSyncError.message("رابط بحث MyAnimeList غير صالح.")
            }
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let data = try await malData(for: request)
            let response = try decode(MALSearchResponse.self, from: data, service: "MyAnimeList")
            return (response.data ?? []).map { $0.node.externalMedia }
        }
    }

    private static let malFields =
        "id,title,alternative_titles,num_episodes,media_type,start_date,start_season,status,related_anime,my_list_status"

    private func fetchMedia(kind: ExternalKind, token: String, id: Int) async throws -> ExternalMedia {
        switch kind {
        case .anilist:
            let query = """
            query ($id: Int) {
              Media(id: $id, type: ANIME) { \(Self.anilistMediaFields) }
            }
            """
            let data = try await graphQL(token: token, query: query, variables: ["id": id])
            let response = try decode(AniListMediaResponse.self, from: data, service: "AniList")
            guard let media = response.data?.media else {
                throw ExternalSyncError.notFound
            }
            return media.externalMedia
        case .mal:
            let url = URL(string: "https://api.myanimelist.net/v2/anime/\(id)?fields=\(Self.malFields)")!
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let data = try await malData(for: request)
            let node = try decode(MALNode.self, from: data, service: "MyAnimeList")
            return node.externalMedia
        }
    }

    private func fetchRemoteState(kind: ExternalKind, token: String, mediaId: Int) async throws -> RemoteListState? {
        switch kind {
        case .anilist:
            let query = """
            query ($id: Int) {
              Media(id: $id, type: ANIME) {
                mediaListEntry { status progress }
              }
            }
            """
            let data = try await graphQL(token: token, query: query, variables: ["id": mediaId])
            let response = try decode(AniListListEntryResponse.self, from: data, service: "AniList")
            guard let entry = response.data?.media?.mediaListEntry else { return nil }
            return RemoteListState(
                status: Self.watchStatus(fromAniList: entry.status),
                progress: entry.progress ?? 0
            )
        case .mal:
            let url = URL(string: "https://api.myanimelist.net/v2/anime/\(mediaId)?fields=my_list_status")!
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let data = try await malData(for: request)
            let node = try decode(MALNode.self, from: data, service: "MyAnimeList")
            guard let status = node.myListStatus else { return nil }
            return RemoteListState(
                status: Self.watchStatus(fromMAL: status.status),
                progress: status.numWatchedEpisodes ?? 0
            )
        }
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

    private func fetchAniListScoreFormat(token: String) async throws -> String {
        let query = """
        query {
          Viewer { mediaListOptions { scoreFormat } }
        }
        """
        let data = try await graphQL(token: token, query: query, variables: [:])
        let response = try decode(AniListViewerResponse.self, from: data, service: "AniList")
        return response.data?.viewer?.mediaListOptions?.scoreFormat ?? "POINT_10_DECIMAL"
    }

    /// Converts a 0-10 rating to the user's AniList score format.
    static func convertedScore(rating: Double, format: String) -> Double {
        let clamped = min(10, max(0, rating))
        switch format {
        case "POINT_100":
            return (clamped * 10).rounded()
        case "POINT_10":
            return clamped.rounded()
        case "POINT_5_STAR":
            return (clamped / 2).rounded()
        case "POINT_3":
            if clamped < 4 { return 1 }
            if clamped < 7.5 { return 2 }
            return 3
        default: // POINT_10_DECIMAL
            return clamped
        }
    }

    private func upload(
        kind: ExternalKind,
        token: String,
        mediaId: Int,
        status: WatchStatus,
        progress: Int,
        rating: Double,
        scoreFormat: String
    ) async throws {
        switch kind {
        case .anilist:
            var variables: [String: Any] = [
                "mediaId": mediaId,
                "status": Self.anilistStatus(status),
                "progress": progress
            ]
            let query: String
            if rating > 0 {
                variables["score"] = Self.convertedScore(rating: rating, format: scoreFormat)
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
        case .mal:
            let url = URL(string: "https://api.myanimelist.net/v2/anime/\(mediaId)/my_list_status")!
            var request = URLRequest(url: url)
            request.httpMethod = "PATCH"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            var fields = [
                URLQueryItem(name: "status", value: Self.malStatus(status)),
                URLQueryItem(name: "num_watched_episodes", value: String(progress))
            ]
            if rating > 0 {
                let score = max(1, min(10, Int(rating.rounded())))
                fields.append(URLQueryItem(name: "score", value: String(score)))
            }
            var components = URLComponents()
            components.queryItems = fields
            request.httpBody = components.percentEncodedQuery.map { Data($0.utf8) }
            _ = try await malData(for: request)
        }
    }

    private static func anilistStatus(_ status: WatchStatus) -> String {
        switch status {
        case .watching: return "CURRENT"
        case .completed: return "COMPLETED"
        case .plan: return "PLANNING"
        case .paused: return "PAUSED"
        case .dropped: return "DROPPED"
        }
    }

    private static func malStatus(_ status: WatchStatus) -> String {
        switch status {
        case .watching: return "watching"
        case .completed: return "completed"
        case .plan: return "plan_to_watch"
        case .paused: return "on_hold"
        case .dropped: return "dropped"
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, service: String) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ExternalSyncError.message("تعذّرت قراءة رد \(service).")
        }
    }

    /// POSTs GraphQL to AniList with 429 retry (Retry-After aware).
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

        for attempt in 0..<3 {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw ExternalSyncError.message("تعذّر الاتصال بـ AniList.")
            }
            let http = response as? HTTPURLResponse
            let statusCode = http?.statusCode ?? 0
            if statusCode == 429, attempt < 2 {
                await sleepForRetry(http: http, attempt: attempt)
                continue
            }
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
        throw ExternalSyncError.message("تجاوزنا حد طلبات AniList مؤقتًا، حاول لاحقًا.")
    }

    /// Runs a MAL request with 429 retry (Retry-After aware).
    private func malData(for request: URLRequest) async throws -> Data {
        for attempt in 0..<3 {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw ExternalSyncError.message("تعذّر الاتصال بـ MyAnimeList.")
            }
            let http = response as? HTTPURLResponse
            let statusCode = http?.statusCode ?? 0
            if statusCode == 429, attempt < 2 {
                await sleepForRetry(http: http, attempt: attempt)
                continue
            }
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
        throw ExternalSyncError.message("تجاوزنا حد طلبات MyAnimeList مؤقتًا، حاول لاحقًا.")
    }

    private func sleepForRetry(http: HTTPURLResponse?, attempt: Int) async {
        var seconds = Double(attempt + 1)
        if let retryAfter = http?.value(forHTTPHeaderField: "Retry-After"),
           let value = Double(retryAfter) {
            seconds = min(max(value, 0.5), 10)
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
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

private struct AniListMediaNode: Decodable {
    struct Title: Decodable {
        var romaji: String?
        var english: String?
        var native: String?
    }
    struct StartDate: Decodable {
        var year: Int?
    }
    struct NextAiring: Decodable {
        var episode: Int?
    }
    struct Relations: Decodable {
        struct Edge: Decodable {
            struct Node: Decodable {
                var id: Int
                var format: String?
            }
            var relationType: String?
            var node: Node?
        }
        var edges: [Edge]?
    }

    var id: Int
    var idMal: Int?
    var title: Title?
    var synonyms: [String]?
    var format: String?
    var episodes: Int?
    var seasonYear: Int?
    var startDate: StartDate?
    var nextAiringEpisode: NextAiring?
    var relations: Relations?

    var externalMedia: ExternalMedia {
        var titles: [String] = []
        for value in [title?.romaji, title?.english, title?.native] {
            if let value, !value.isEmpty { titles.append(value) }
        }
        titles.append(contentsOf: synonyms ?? [])
        var sequels: [Int] = []
        var prequels: [Int] = []
        for edge in relations?.edges ?? [] {
            guard let node = edge.node else { continue }
            if edge.relationType == "SEQUEL" { sequels.append(node.id) }
            if edge.relationType == "PREQUEL" { prequels.append(node.id) }
        }
        return ExternalMedia(
            id: id,
            malId: idMal,
            titles: titles,
            format: format,
            episodes: episodes,
            year: seasonYear ?? startDate?.year,
            sequelIds: sequels,
            prequelIds: prequels,
            nextAiringEpisode: nextAiringEpisode?.episode
        )
    }
}

private struct AniListPageResponse: Decodable {
    struct Payload: Decodable {
        struct Page: Decodable {
            var media: [AniListMediaNode]?
        }
        var page: Page?

        enum CodingKeys: String, CodingKey {
            case page = "Page"
        }
    }
    var data: Payload?
}

private struct AniListMediaResponse: Decodable {
    struct Payload: Decodable {
        var media: AniListMediaNode?

        enum CodingKeys: String, CodingKey {
            case media = "Media"
        }
    }
    var data: Payload?
}

private struct AniListListEntryResponse: Decodable {
    struct Payload: Decodable {
        struct Media: Decodable {
            struct ListEntry: Decodable {
                var status: String?
                var progress: Int?
            }
            var mediaListEntry: ListEntry?
        }
        var media: Media?

        enum CodingKeys: String, CodingKey {
            case media = "Media"
        }
    }
    var data: Payload?
}

private struct AniListViewerResponse: Decodable {
    struct Payload: Decodable {
        struct Viewer: Decodable {
            struct Options: Decodable {
                var scoreFormat: String?
            }
            var mediaListOptions: Options?
        }
        var viewer: Viewer?

        enum CodingKeys: String, CodingKey {
            case viewer = "Viewer"
        }
    }
    var data: Payload?
}

private struct MALNode: Decodable {
    struct AlternativeTitles: Decodable {
        var en: String?
        var ja: String?
        var synonyms: [String]?
    }
    struct StartSeason: Decodable {
        var year: Int?
        var season: String?
    }
    struct Related: Decodable {
        struct Node: Decodable {
            var id: Int
            var title: String?
        }
        var node: Node
        var relationType: String?

        enum CodingKeys: String, CodingKey {
            case node
            case relationType = "relation_type"
        }
    }
    struct ListStatus: Decodable {
        var status: String?
        var numWatchedEpisodes: Int?

        enum CodingKeys: String, CodingKey {
            case status
            case numWatchedEpisodes = "num_watched_episodes"
        }
    }

    var id: Int
    var title: String?
    var alternativeTitles: AlternativeTitles?
    var numEpisodes: Int?
    var mediaType: String?
    var startDate: String?
    var startSeason: StartSeason?
    var relatedAnime: [Related]?
    var myListStatus: ListStatus?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case alternativeTitles = "alternative_titles"
        case numEpisodes = "num_episodes"
        case mediaType = "media_type"
        case startDate = "start_date"
        case startSeason = "start_season"
        case relatedAnime = "related_anime"
        case myListStatus = "my_list_status"
    }

    var externalMedia: ExternalMedia {
        var titles: [String] = []
        for value in [title, alternativeTitles?.en, alternativeTitles?.ja] {
            if let value, !value.isEmpty { titles.append(value) }
        }
        titles.append(contentsOf: alternativeTitles?.synonyms ?? [])
        var sequels: [Int] = []
        var prequels: [Int] = []
        for related in relatedAnime ?? [] {
            if related.relationType == "sequel" { sequels.append(related.node.id) }
            if related.relationType == "prequel" { prequels.append(related.node.id) }
        }
        let year = startSeason?.year
            ?? startDate.flatMap { Int($0.prefix(4)) }
        return ExternalMedia(
            id: id,
            malId: id,
            titles: titles,
            format: mediaType?.uppercased(),
            episodes: (numEpisodes ?? 0) > 0 ? numEpisodes : nil,
            year: year,
            sequelIds: sequels,
            prequelIds: prequels,
            nextAiringEpisode: nil
        )
    }
}

private struct MALSearchResponse: Decodable {
    struct Item: Decodable {
        var node: MALNode
    }
    var data: [Item]?
}

private struct MALErrorResponse: Decodable {
    var message: String?
    var error: String?
}
