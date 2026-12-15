import Foundation

/// «معلومات العمل» (Nexep 2.8): release date, work status,
/// seasons/episodes, studio + producers, main characters with
/// Japanese voice actors, and director/original creator.
///
/// Sources, merged:
/// - AniList public GraphQL (no token): studios (main = animation
///   studio, others = producers), characters by role with
///   Japanese voice actors, staff (director / original creator).
/// - TMDB (user key, when present): production companies with
///   logos, first air/release date, status, season/episode
///   counts, created_by, and credits as a characters fallback.
/// Results are cached (memory + disk, 7 days) in MetadataCache.
/// Identity always comes from the entry's stored ids, so a manual
/// match correction is respected; title search on AniList is only
/// a last resort when the entry has no AniList/MAL id at all.
struct WorkInfo: Codable, Equatable {
    struct Company: Codable, Equatable, Identifiable {
        var name: String
        var logoURL: String?
        var id: String { name }
    }

    struct Character: Codable, Equatable, Identifiable {
        var name: String
        var role: String?
        var imageURL: String?
        var voiceActorName: String?
        var voiceActorImageURL: String?
        var id: String { name + "|" + (role ?? "") }
    }

    struct StaffMember: Codable, Equatable, Identifiable {
        var name: String
        var role: String
        var id: String { name + "|" + role }
    }

    var firstAirDate: String?
    /// Arabic work status: «مستمر» / «منتهي» / «قادم» …
    var workStatus: String?
    var seasonCount: Int?
    var episodeCount: Int?
    var studios: [Company] = []
    var producers: [Company] = []
    var characters: [Character] = []
    var staff: [StaffMember] = []
    /// Human-readable source note, e.g. "AniList + TMDB".
    var sourceNote: String?
    /// AniList coverImage.color (4.6): tints the work page and
    /// its continue button with the poster's own colour.
    var coverColorHex: String? = nil
    /// True when a source identity conflicted with the entry's
    /// known facts and was rejected (Nexep 3.0): the UI shows
    /// «غير مؤكد» instead of another work's facts.
    var identityUncertain: Bool? = nil

    var isEmpty: Bool {
        firstAirDate == nil && workStatus == nil
            && seasonCount == nil && episodeCount == nil
            && studios.isEmpty && producers.isEmpty
            && characters.isEmpty && staff.isEmpty
    }
}

struct WorkInfoService {
    private let session: URLSession
    private let tmdbService = TMDBService()

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Loads (or returns cached) work info for one entry.
    /// `tmdbApiKey` may be empty; AniList public data still loads.
    func load(for entry: AnimeEntry, tmdbApiKey: String) async -> WorkInfo? {
        let cacheKey = Self.cacheKey(for: entry)
        if let cached = await MetadataCache.shared.data(forKey: cacheKey) {
            if cached.isEmpty { return nil }
            if let decoded = try? JSONDecoder().decode(WorkInfo.self, from: cached) {
                return decoded
            }
        }

        var info = WorkInfo()
        var sources: [String] = []
        var uncertain = false

        // TMDB first (stored id): its date/counts are the anchor
        // AniList candidates are validated against. A TMDB result
        // whose episode count is wildly off the entry total is a
        // different work and is not merged (Nexep 3.0).
        var tmdbDetails: TMDBDetails?
        let key = tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty, let tmdbId = entry.tmdbId {
            let details: TMDBDetails?
            if entry.isMovie {
                details = try? await tmdbService.movieDetails(apiKey: key, id: tmdbId)
            } else {
                details = try? await tmdbService.details(apiKey: key, id: tmdbId)
            }
            if let details {
                if Self.tmdbConflicts(details, with: entry) {
                    uncertain = true
                } else {
                    tmdbDetails = details
                    mergeTMDB(details, into: &info)
                    sources.append("TMDB")
                }
            }
            if tmdbDetails != nil,
               info.characters.isEmpty || info.staff.isEmpty,
               let credits = try? await tmdbService.credits(
                   apiKey: key, id: tmdbId, isMovie: entry.isMovie) {
                mergeTMDBCredits(credits, into: &info)
            }
        }

        // AniList is anime-only (mediaKind prepared in 3.1).
        let aniList: (media: AniListResponse.Media?, uncertain: Bool) = entry.isAnime
            ? await fetchAniListValidated(for: entry)
            : (media: nil, uncertain: false)
        if aniList.uncertain { uncertain = true }
        if let media = aniList.media {
            mergeAniList(media, into: &info)
            sources.append("AniList")
        }

        // Trusted totals win over any single-season source count:
        // AniList counts one season/cour (or, when mismatched, a
        // 6-episode OVA), never the aggregated entry total.
        if entry.totalEpisodes > 0 {
            info.episodeCount = entry.totalEpisodes
        } else if let episodes = tmdbDetails?.numberOfEpisodes, episodes > 0 {
            info.episodeCount = episodes
        }
        if let seasons = entry.seasons, !seasons.isEmpty {
            info.seasonCount = seasons.count
        } else if let seasons = tmdbDetails?.numberOfSeasons, seasons > 0 {
            info.seasonCount = seasons
        }
        if info.firstAirDate == nil, let year = entry.firstAirYear {
            info.firstAirDate = String(year)
        }
        if uncertain {
            info.identityUncertain = true
        }

        guard !info.isEmpty || uncertain else {
            await MetadataCache.shared.storeMissing(
                forKey: cacheKey, ttl: 24 * 60 * 60)
            return nil
        }
        info.sourceNote = sources.isEmpty ? nil : sources.joined(separator: " + ")
        if let encoded = try? JSONEncoder().encode(info) {
            await MetadataCache.shared.store(
                encoded, forKey: cacheKey, ttl: 7 * 24 * 60 * 60)
        }
        return info
    }

    /// TMDB identity conflict: episode count off by more than
    /// 3x from a known entry total (e.g. 6 vs 214) means the
    /// stored id points at a different work (an old OVA).
    private static func tmdbConflicts(
        _ details: TMDBDetails, with entry: AnimeEntry
    ) -> Bool {
        guard !entry.isMovie, entry.totalEpisodes >= 24,
              let episodes = details.numberOfEpisodes, episodes > 0
        else { return false }
        return episodes * 3 < entry.totalEpisodes
            || episodes > entry.totalEpisodes * 3
    }

    private static func cacheKey(for entry: AnimeEntry) -> String {
        var parts: [String] = ["workinfo4"]
        if let anilistId = entry.anilistId { parts.append("al\(anilistId)") }
        if let malId = entry.malId { parts.append("mal\(malId)") }
        if let tmdbId = entry.tmdbId { parts.append("tmdb\(tmdbId)") }
        if parts.count == 1 {
            parts.append(entry.id.uuidString)
        }
        return parts.joined(separator: ":")
    }

    // MARK: - AniList (public GraphQL, no token)

    private struct AniListResponse: Decodable {
        struct DataBox: Decodable { var Media: Media?; var Page: PageBox? }
        struct Media: Decodable {
            var id: Int?
            var format: String?
            var popularity: Int?
            var title: TitleBox?
            var status: String?
            var episodes: Int?
            var startDate: FuzzyDate?
            var studios: StudioConnection?
            var characters: CharacterConnection?
            var staff: StaffConnection?
            var coverImage: CoverBox?
        }
        struct CoverBox: Decodable { var color: String? }
        struct TitleBox: Decodable {
            var english: String?
            var romaji: String?
            var native: String?
        }
        struct PageBox: Decodable { var media: [Media]? }
        struct FuzzyDate: Decodable {
            var year: Int?
            var month: Int?
            var day: Int?
        }
        struct StudioConnection: Decodable {
            var edges: [StudioEdge]?
        }
        struct StudioEdge: Decodable {
            var isMain: Bool?
            var node: StudioNode?
        }
        struct StudioNode: Decodable { var name: String? }
        struct CharacterConnection: Decodable {
            var edges: [CharacterEdge]?
        }
        struct CharacterEdge: Decodable {
            var role: String?
            var node: CharacterNode?
            var voiceActors: [VoiceActor]?
        }
        struct CharacterNode: Decodable {
            var name: NameBox?
            var image: ImageBox?
        }
        struct VoiceActor: Decodable {
            var name: NameBox?
            var image: ImageBox?
        }
        struct NameBox: Decodable { var full: String? }
        struct ImageBox: Decodable { var large: String? }
        struct StaffConnection: Decodable {
            var edges: [StaffEdge]?
        }
        struct StaffEdge: Decodable {
            var role: String?
            var node: StaffNode?
        }
        struct StaffNode: Decodable { var name: NameBox? }

        var data: DataBox?
    }

    /// AniList identity resolution (Nexep 3.0). The old code took
    /// the single `Media(search:)` hit, which for JoJo was the
    /// 1993 6-episode OVA instead of the 214-episode series.
    /// Now: a stored id is validated against the entry's known
    /// total/seasons/year; on conflict (or with no stored id) up
    /// to 10 search candidates are scored by title, episode
    /// count, season counts, year and format, hard mismatches
    /// are rejected, and no candidate means «غير مؤكد» rather
    /// than another work's facts.
    private func fetchAniListValidated(
        for entry: AnimeEntry
    ) async -> (media: AniListResponse.Media?, uncertain: Bool) {
        let fields = """
        id format popularity title { english romaji native }
        status episodes
        coverImage { color }
        startDate { year month day }
        studios { edges { isMain node { name } } }
        characters(sort: ROLE, perPage: 25) {
          edges {
            role
            node { name { full } image { large } }
            voiceActors(language: JAPANESE) { name { full } image { large } }
          }
        }
        staff(sort: RELEVANCE, perPage: 15) {
          edges { role node { name { full } } }
        }
        """
        var uncertain = false

        // 1) Stored identity first, but validated.
        if entry.anilistId != nil || entry.malId != nil {
            let query: String
            var variables: [String: Any] = [:]
            if let anilistId = entry.anilistId {
                query = "query ($id: Int) { Media(id: $id, type: ANIME) { \(fields) } }"
                variables["id"] = anilistId
            } else if let malId = entry.malId {
                query = "query ($id: Int) { Media(idMal: $id, type: ANIME) { \(fields) } }"
                variables["id"] = malId
            } else {
                query = ""
            }
            if let media = await aniListRequest(
                query: query, variables: variables)?.data?.Media {
                if Self.isEligible(media, for: entry) {
                    return (media, false)
                }
                uncertain = true
            }
        }

        // 2) Search candidates, scored. Try the English title
        // first, then the original; merge and dedupe by id.
        var searchTitles: [String] = []
        for candidate in [entry.englishTitle, entry.title, entry.originalTitle] {
            guard let candidate else { continue }
            let trimmed = candidate.trimmingCharacters(
                in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !searchTitles.contains(trimmed) {
                searchTitles.append(trimmed)
            }
        }
        var candidates: [AniListResponse.Media] = []
        var seenIds: Set<Int> = []
        for title in searchTitles.prefix(2) {
            let query = """
            query ($search: String) {
              Page(page: 1, perPage: 10) {
                media(search: $search, type: ANIME, sort: SEARCH_MATCH) {
                  \(fields)
                }
              }
            }
            """
            let page = await aniListRequest(
                query: query, variables: ["search": title])?.data?.Page
            for media in page?.media ?? [] {
                if let id = media.id {
                    if seenIds.contains(id) { continue }
                    seenIds.insert(id)
                }
                candidates.append(media)
            }
            if candidates.contains(where: { Self.isEligible($0, for: entry) }) {
                break
            }
        }
        let eligible = candidates.filter { Self.isEligible($0, for: entry) }
        guard let best = eligible.max(by: {
            Self.score($0, for: entry) < Self.score($1, for: entry)
        }) else {
            return (nil, uncertain || !candidates.isEmpty)
        }
        return (best, uncertain)
    }

    private func aniListRequest(
        query: String, variables: [String: Any]
    ) async -> AniListResponse? {
        guard !query.isEmpty,
              let url = URL(string: "https://graphql.anilist.co")
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let body: [String: Any] = ["query": query, "variables": variables]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard request.httpBody != nil else { return nil }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(
                  AniListResponse.self, from: data)
        else { return nil }
        return decoded
    }

    /// Hard rejection: an OVA/special for a multi-season series,
    /// or an episode count far from the entry total that matches
    /// no known season and whose year is far from the work's.
    private static func isEligible(
        _ media: AniListResponse.Media, for entry: AnimeEntry
    ) -> Bool {
        let format = media.format ?? ""
        if !entry.isMovie,
           ["OVA", "SPECIAL", "MUSIC"].contains(format),
           entry.totalEpisodes >= 24 || (entry.seasons?.count ?? 0) >= 2 {
            return false
        }
        if entry.isMovie, format == "TV" {
            return false
        }
        guard !entry.isMovie, entry.totalEpisodes >= 24,
              let episodes = media.episodes, episodes > 0
        else { return true }
        if episodes * 4 >= entry.totalEpisodes {
            return true
        }
        // A single season/cour of an aggregated entry is fine
        // when it matches a known season or segment count.
        let seasonCounts = (entry.seasons ?? []).map(\.episodeCount)
            + (entry.externalSeasonMappings ?? []).compactMap(\.episodeCount)
        if seasonCounts.contains(where: { abs($0 - episodes) <= 2 }) {
            return true
        }
        // Far fewer episodes than the total and a far-off year:
        // a different work (1993 OVA, 6 eps, vs 2012 series).
        let knownYears = [entry.firstAirYear]
            .compactMap { $0 }
            + (entry.seasons ?? []).compactMap(\.airYear)
        if let year = media.startDate?.year, !knownYears.isEmpty,
           knownYears.allSatisfy({ abs($0 - year) > 2 }) {
            return false
        }
        return knownYears.isEmpty
    }

    private static func score(
        _ media: AniListResponse.Media, for entry: AnimeEntry
    ) -> Int {
        var score = 0
        func normalized(_ value: String?) -> String {
            (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        }
        let english = normalized(media.title?.english)
        let romaji = normalized(media.title?.romaji)
        let native = normalized(media.title?.native)
        let wantedEnglish = normalized(entry.englishTitle)
        let wantedTitle = normalized(entry.title)
        let wantedOriginal = normalized(entry.originalTitle)
        if !english.isEmpty, english == wantedEnglish || english == wantedTitle {
            score += 50
        } else if !english.isEmpty, !wantedEnglish.isEmpty,
                  english.contains(wantedEnglish)
                    || wantedEnglish.contains(english) {
            score += 20
        }
        if !romaji.isEmpty, romaji == wantedTitle || romaji == wantedEnglish {
            score += 30
        }
        if !native.isEmpty, native == wantedOriginal {
            score += 25
        }
        if let episodes = media.episodes, episodes > 0,
           entry.totalEpisodes > 0 {
            if episodes == entry.totalEpisodes {
                score += 40
            } else if (entry.seasons ?? []).contains(
                where: { abs($0.episodeCount - episodes) <= 2 }) {
                score += 35
            } else {
                let ratio = Double(min(episodes, entry.totalEpisodes))
                    / Double(max(episodes, entry.totalEpisodes))
                score += Int(ratio * 20)
            }
        }
        if let year = media.startDate?.year,
           let known = entry.firstAirYear
               ?? (entry.seasons ?? []).compactMap(\.airYear).min() {
            let diff = abs(year - known)
            if diff == 0 { score += 30 }
            else if diff == 1 { score += 20 }
            else if diff <= 2 { score += 10 }
            else if diff > 5 { score -= 40 }
        }
        switch media.format ?? "" {
        case "TV", "TV_SHORT":
            score += entry.isMovie ? -20 : 20
        case "MOVIE":
            score += entry.isMovie ? 20 : -10
        case "OVA", "SPECIAL", "MUSIC":
            score -= 30
        default:
            break
        }
        if let popularity = media.popularity {
            score += min(15, popularity / 10000)
        }
        return score
    }

    private func mergeAniList(_ media: AniListResponse.Media, into info: inout WorkInfo) {
        if let color = media.coverImage?.color, !color.isEmpty {
            info.coverColorHex = color
        }
        if let start = media.startDate, let year = start.year {
            var text = String(year)
            if let month = start.month {
                text += String(format: "-%02d", month)
                if let day = start.day {
                    text += String(format: "-%02d", day)
                }
            }
            // TMDB's stored-id date wins; AniList fills gaps.
            if info.firstAirDate == nil {
                info.firstAirDate = text
            }
        }
        if info.workStatus == nil {
            info.workStatus = Self.arabicWorkStatus(media.status)
        }
        // Provisional only: load() overrides with the trusted
        // entry/TMDB total, since AniList counts one season.
        if info.episodeCount == nil,
           let episodes = media.episodes, episodes > 0 {
            info.episodeCount = episodes
        }
        for edge in media.studios?.edges ?? [] {
            guard let name = edge.node?.name, !name.isEmpty else { continue }
            let company = WorkInfo.Company(name: name, logoURL: nil)
            if edge.isMain == true {
                if !info.studios.contains(where: { $0.name == name }) {
                    info.studios.append(company)
                }
            } else if !info.producers.contains(where: { $0.name == name }) {
                info.producers.append(company)
            }
        }
        for edge in media.characters?.edges ?? [] {
            guard let name = edge.node?.name?.full, !name.isEmpty else { continue }
            let actor = edge.voiceActors?.first
            info.characters.append(WorkInfo.Character(
                name: name,
                role: Self.arabicCharacterRole(edge.role),
                imageURL: edge.node?.image?.large,
                voiceActorName: actor?.name?.full,
                voiceActorImageURL: actor?.image?.large
            ))
        }
        for edge in media.staff?.edges ?? [] {
            guard let name = edge.node?.name?.full, !name.isEmpty,
                  let role = edge.role,
                  let arabicRole = Self.arabicStaffRole(role)
            else { continue }
            let member = WorkInfo.StaffMember(name: name, role: arabicRole)
            if !info.staff.contains(member) {
                info.staff.append(member)
            }
        }
    }

    // MARK: - TMDB merge

    private func mergeTMDB(_ details: TMDBDetails, into info: inout WorkInfo) {
        if info.firstAirDate == nil {
            info.firstAirDate = details.firstAirDate ?? details.releaseDate
        }
        if info.workStatus == nil {
            info.workStatus = Self.arabicTMDBStatus(details.status)
        }
        if info.seasonCount == nil, let seasons = details.numberOfSeasons, seasons > 0 {
            info.seasonCount = seasons
        }
        if info.episodeCount == nil, let episodes = details.numberOfEpisodes, episodes > 0 {
            info.episodeCount = episodes
        }
        for company in details.productionCompanies ?? [] {
            guard let name = company.name, !name.isEmpty else { continue }
            var logoURL: String?
            if let logoPath = company.logoPath, !logoPath.isEmpty {
                logoURL = "https://image.tmdb.org/t/p/w185" + logoPath
            }
            // A company AniList already named as the animation
            // studio stays a studio (gaining its logo); the rest
            // are producers.
            if let index = info.studios.firstIndex(where: { $0.name == name }) {
                if info.studios[index].logoURL == nil {
                    info.studios[index].logoURL = logoURL
                }
            } else if let index = info.producers.firstIndex(where: { $0.name == name }) {
                if info.producers[index].logoURL == nil {
                    info.producers[index].logoURL = logoURL
                }
            } else {
                info.producers.append(
                    WorkInfo.Company(name: name, logoURL: logoURL))
            }
        }
        for creator in details.createdBy ?? [] {
            guard let name = creator.name, !name.isEmpty else { continue }
            let member = WorkInfo.StaffMember(name: name, role: "صانع العمل")
            if !info.staff.contains(member) {
                info.staff.append(member)
            }
        }
    }

    private func mergeTMDBCredits(_ credits: TMDBCredits, into info: inout WorkInfo) {
        if info.characters.isEmpty {
            let cast = (credits.cast ?? [])
                .sorted { ($0.order ?? 999) < ($1.order ?? 999) }
                .prefix(25)
            for member in cast {
                guard let character = member.character, !character.isEmpty else { continue }
                var imageURL: String?
                if let profilePath = member.profilePath, !profilePath.isEmpty {
                    imageURL = "https://image.tmdb.org/t/p/w185" + profilePath
                }
                info.characters.append(WorkInfo.Character(
                    name: character,
                    role: nil,
                    imageURL: imageURL,
                    voiceActorName: member.name,
                    voiceActorImageURL: nil
                ))
            }
        }
        if info.staff.isEmpty {
            for member in credits.crew ?? [] {
                guard let name = member.name, !name.isEmpty,
                      let job = member.job,
                      let arabicRole = Self.arabicCrewJob(job)
                else { continue }
                let staff = WorkInfo.StaffMember(name: name, role: arabicRole)
                if !info.staff.contains(staff) {
                    info.staff.append(staff)
                }
            }
        }
    }

    // MARK: - Arabic labels

    private static func arabicWorkStatus(_ status: String?) -> String? {
        switch status {
        case "RELEASING": return "مستمر"
        case "FINISHED": return "منتهي"
        case "NOT_YET_RELEASED": return "قادم"
        case "CANCELLED": return "ملغي"
        case "HIATUS": return "متوقف مؤقتًا"
        default: return nil
        }
    }

    private static func arabicTMDBStatus(_ status: String?) -> String? {
        switch status {
        case "Returning Series", "In Production": return "مستمر"
        case "Ended": return "منتهي"
        case "Canceled": return "ملغي"
        case "Planned", "Pilot": return "قادم"
        case "Released": return "منتهي"
        default: return nil
        }
    }

    private static func arabicCharacterRole(_ role: String?) -> String? {
        switch role {
        case "MAIN": return "رئيسي"
        case "SUPPORTING": return "مساند"
        case "BACKGROUND": return "ثانوي"
        default: return nil
        }
    }

    /// Only the staff roles the user asked about (director /
    /// original creator) plus close equivalents, to keep the
    /// section short. AniList role strings vary, hence contains.
    private static func arabicStaffRole(_ role: String) -> String? {
        let lower = role.lowercased()
        if lower.contains("original creator") || lower.contains("original story")
            || lower == "creator" {
            return "المؤلف الأصلي"
        }
        if lower.contains("director") && !lower.contains("animation")
            && !lower.contains("art") && !lower.contains("sound")
            && !lower.contains("episode") {
            return "المخرج"
        }
        if lower.contains("series composition") {
            return "تأليف السلسلة"
        }
        if lower.contains("character design") {
            return "تصميم الشخصيات"
        }
        if lower.contains("music") {
            return "الموسيقى"
        }
        return nil
    }

    private static func arabicCrewJob(_ job: String) -> String? {
        switch job {
        case "Director", "Series Director": return "المخرج"
        case "Original Story", "Comic Book", "Novel", "Creator", "Writer":
            return "المؤلف الأصلي"
        case "Original Music Composer", "Music": return "الموسيقى"
        case "Character Designer": return "تصميم الشخصيات"
        default: return nil
        }
    }
}
