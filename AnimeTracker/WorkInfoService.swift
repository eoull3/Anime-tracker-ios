import Foundation

/// «معلومات العمل» (Anitr 2.8): release date, work status,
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

        if let aniList = await fetchAniList(for: entry) {
            mergeAniList(aniList, into: &info)
            sources.append("AniList")
        }

        let key = tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty, let tmdbId = entry.tmdbId {
            let details: TMDBDetails?
            if entry.isMovie {
                details = try? await tmdbService.movieDetails(apiKey: key, id: tmdbId)
            } else {
                details = try? await tmdbService.details(apiKey: key, id: tmdbId)
            }
            if let details {
                mergeTMDB(details, into: &info)
                sources.append("TMDB")
            }
            if info.characters.isEmpty || info.staff.isEmpty,
               let credits = try? await tmdbService.credits(
                   apiKey: key, id: tmdbId, isMovie: entry.isMovie) {
                mergeTMDBCredits(credits, into: &info)
                if !sources.contains("TMDB") { sources.append("TMDB") }
            }
        }

        // Entry-local facts as a floor so the section still says
        // something useful with no network data at all.
        if info.episodeCount == nil, entry.totalEpisodes > 0 {
            info.episodeCount = entry.totalEpisodes
        }
        if info.seasonCount == nil, let seasons = entry.seasons, !seasons.isEmpty {
            info.seasonCount = seasons.count
        }
        if info.firstAirDate == nil, let year = entry.firstAirYear {
            info.firstAirDate = String(year)
        }

        guard !info.isEmpty else {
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

    private static func cacheKey(for entry: AnimeEntry) -> String {
        var parts: [String] = ["workinfo"]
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
        struct DataBox: Decodable { var Media: Media? }
        struct Media: Decodable {
            var status: String?
            var episodes: Int?
            var startDate: FuzzyDate?
            var studios: StudioConnection?
            var characters: CharacterConnection?
            var staff: StaffConnection?
        }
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

    private func fetchAniList(for entry: AnimeEntry) async -> AniListResponse.Media? {
        let fields = """
        status episodes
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
        let query: String
        var variables: [String: Any] = [:]
        if let anilistId = entry.anilistId {
            query = "query ($id: Int) { Media(id: $id, type: ANIME) { \(fields) } }"
            variables["id"] = anilistId
        } else if let malId = entry.malId {
            query = "query ($id: Int) { Media(idMal: $id, type: ANIME) { \(fields) } }"
            variables["id"] = malId
        } else {
            // Last resort only: no stored ids. Prefer the English /
            // original title; the Arabic display title rarely matches.
            let searchTitle = [entry.englishTitle, entry.originalTitle, entry.title]
                .compactMap { $0 }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            guard let searchTitle else { return nil }
            query = "query ($search: String) { Media(search: $search, type: ANIME) { \(fields) } }"
            variables["search"] = searchTitle
        }

        guard let url = URL(string: "https://graphql.anilist.co") else { return nil }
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
              let decoded = try? JSONDecoder().decode(AniListResponse.self, from: data)
        else {
            return nil
        }
        return decoded.data?.Media
    }

    private func mergeAniList(_ media: AniListResponse.Media, into info: inout WorkInfo) {
        if let start = media.startDate, let year = start.year {
            var text = String(year)
            if let month = start.month {
                text += String(format: "-%02d", month)
                if let day = start.day {
                    text += String(format: "-%02d", day)
                }
            }
            info.firstAirDate = text
        }
        info.workStatus = Self.arabicWorkStatus(media.status) ?? info.workStatus
        if let episodes = media.episodes, episodes > 0 {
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
