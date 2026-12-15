import SwiftUI
import PhotosUI
import EventKit
import CoreSpotlight
import UniformTypeIdentifiers

// MARK: - Claude feature ideas (Nexep 4.6)
//
// Ten ideas Ghazoul approved on 2026-12-15, implemented in the
// 4.5 night-violet design language. Free keyless services only:
// Jikan (filler/recap flags), AniList public GraphQL (relations
// timeline + voice-actor radar), trace.moe (screenshot search,
// image is sent to that external service only after the user
// picks it and confirms), AnimeThemes (OP/ED catalogue; files
// are WebM/OGG which AVPlayer cannot decode, so playback opens
// the hosted file link instead of pretending to play in-app).
// EventKit calendar add is explicit-button only. Spotlight and
// Home Screen quick actions need no entitlement, so they are
// safe with free SideStore signing.

// MARK: - Filler guide (Jikan)

struct EpisodeFlags: Codable, Equatable {
    var filler: [Int] = []
    var recap: [Int] = []
}

enum FillerService {
    /// Filler/recap absolute episode numbers for a MAL id.
    /// Nil when the work has no MAL id or Jikan has no data —
    /// the UI then shows no badges rather than wrong ones.
    static func load(malId: Int?) async -> EpisodeFlags? {
        guard let malId, malId > 0 else { return nil }
        let cacheKey = "jikan-filler-\(malId)"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey) {
            if cached.isEmpty { return nil }
            if let decoded = try? JSONDecoder().decode(EpisodeFlags.self, from: cached) {
                return decoded
            }
        }
        var flags = EpisodeFlags()
        var page = 1
        var hasNext = true
        while hasNext, page <= 20 {
            guard let url = URL(string:
                "https://api.jikan.moe/v4/anime/\(malId)/episodes?page=\(page)"),
                  let (data, response) = try? await URLSession.shared.data(from: url),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(JikanPage.self, from: data)
            else { break }
            for episode in decoded.data {
                if episode.filler == true { flags.filler.append(episode.malId) }
                if episode.recap == true { flags.recap.append(episode.malId) }
            }
            hasNext = decoded.pagination?.hasNextPage == true
            page += 1
            if hasNext {
                // Jikan anonymous limit is 3 req/sec.
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
        guard !flags.filler.isEmpty || !flags.recap.isEmpty else {
            await MetadataCache.shared.storeMissing(forKey: cacheKey, ttl: 24 * 60 * 60)
            return nil
        }
        if let encoded = try? JSONEncoder().encode(flags) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 14 * 24 * 60 * 60)
        }
        return flags
    }

    private struct JikanPage: Decodable {
        struct Episode: Decodable {
            var malId: Int
            var filler: Bool?
            var recap: Bool?
            enum CodingKeys: String, CodingKey {
                case malId = "mal_id"
                case filler, recap
            }
        }
        struct Pagination: Decodable {
            var hasNextPage: Bool?
            enum CodingKeys: String, CodingKey {
                case hasNextPage = "has_next_page"
            }
        }
        var data: [Episode]
        var pagination: Pagination?
    }
}

// MARK: - AniList relations timeline + voice radar

struct RelatedWork: Identifiable, Equatable, Codable {
    var anilistId: Int
    var malId: Int?
    var title: String
    var format: String?
    var episodes: Int?
    var year: Int?
    var relation: String
    var coverURL: String?
    var id: Int { anilistId }

    var formatLabel: String {
        switch format {
        case "TV": return "موسم"
        case "TV_SHORT": return "مسلسل قصير"
        case "MOVIE": return "فيلم"
        case "OVA": return "أوفا"
        case "ONA": return "أونا"
        case "SPECIAL": return "حلقة خاصة"
        default: return format ?? "عمل"
        }
    }

    var relationLabel: String {
        switch relation {
        case "PREQUEL": return "قبل هذا العمل"
        case "SEQUEL": return "تكملة"
        case "SIDE_STORY": return "قصة جانبية"
        case "PARENT": return "العمل الأصلي"
        case "SPIN_OFF": return "عمل فرعي"
        case "ALTERNATIVE": return "نسخة بديلة"
        case "SUMMARY": return "ملخص"
        case "CHARACTER": return "شخصيات مشتركة"
        case "OTHER": return "مرتبط"
        default: return "مرتبط"
        }
    }
}

enum AniListClaudeService {
    private static func request(query: String, variables: [String: Any]) async -> Data? {
        guard let url = URL(string: "https://graphql.anilist.co") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try? JSONSerialization.data(
            withJSONObject: ["query": query, "variables": variables])
        guard req.httpBody != nil,
              let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else { return nil }
        return data
    }

    /// Series timeline from AniList relations, oldest first.
    /// Includes the current work itself (relation "الحالي").
    static func relations(for entry: AnimeEntry) async -> [RelatedWork] {
        guard entry.anilistId != nil || entry.malId != nil else { return [] }
        let cacheKey = "anilist-relations-\(entry.anilistId ?? 0)-\(entry.malId ?? 0)"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey),
           !cached.isEmpty,
           let decoded = try? JSONDecoder().decode([RelatedWork].self, from: cached) {
            return decoded
        }
        let fields = """
        id idMal format episodes
        title { english romaji }
        startDate { year month day }
        coverImage { large }
        relations {
          edges {
            relationType
            node {
              id idMal format episodes type
              title { english romaji }
              startDate { year month day }
              coverImage { large }
            }
          }
        }
        """
        let query: String
        var variables: [String: Any] = [:]
        if let anilistId = entry.anilistId {
            query = "query ($id: Int) { Media(id: $id, type: ANIME) { \(fields) } }"
            variables["id"] = anilistId
        } else {
            query = "query ($id: Int) { Media(idMal: $id, type: ANIME) { \(fields) } }"
            variables["id"] = entry.malId ?? 0
        }
        guard let data = await request(query: query, variables: variables),
              let decoded = try? JSONDecoder().decode(RelationsResponse.self, from: data),
              let media = decoded.data?.Media
        else { return [] }

        var works: [RelatedWork] = []
        var seen: Set<Int> = []
        func append(_ node: RelationsResponse.Node, relation: String) {
            guard let id = node.id, !seen.contains(id) else { return }
            seen.insert(id)
            let title = node.title?.english ?? node.title?.romaji ?? "بدون عنوان"
            works.append(RelatedWork(
                anilistId: id, malId: node.idMal, title: title,
                format: node.format, episodes: node.episodes,
                year: node.startDate?.year, relation: relation,
                coverURL: node.coverImage?.large))
        }
        append(media.asNode, relation: "CURRENT")
        for edge in media.relations?.edges ?? [] {
            guard let node = edge.node, node.type == nil || node.type == "ANIME"
            else { continue }
            append(node, relation: edge.relationType ?? "OTHER")
        }
        works.sort {
            ($0.year ?? 9999, $0.title) < ($1.year ?? 9999, $1.title)
        }
        if works.count > 1, let encoded = try? JSONEncoder().encode(works) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 7 * 24 * 60 * 60)
        }
        return works.count > 1 ? works : []
    }

    private struct RelationsResponse: Decodable {
        struct DataBox: Decodable { var Media: Media? }
        struct TitleBox: Decodable { var english: String?; var romaji: String? }
        struct DateBox: Decodable { var year: Int?; var month: Int?; var day: Int? }
        struct CoverBox: Decodable { var large: String? }
        struct Node: Decodable {
            var id: Int?
            var idMal: Int?
            var format: String?
            var episodes: Int?
            var type: String?
            var title: TitleBox?
            var startDate: DateBox?
            var coverImage: CoverBox?
        }
        struct Edge: Decodable {
            var relationType: String?
            var node: Node?
        }
        struct RelationBox: Decodable { var edges: [Edge]? }
        struct Media: Decodable {
            var id: Int?
            var idMal: Int?
            var format: String?
            var episodes: Int?
            var title: TitleBox?
            var startDate: DateBox?
            var coverImage: CoverBox?
            var relations: RelationBox?
            var asNode: Node {
                Node(id: id, idMal: idMal, format: format, episodes: episodes,
                     type: "ANIME", title: title, startDate: startDate,
                     coverImage: coverImage)
            }
        }
        var data: DataBox?
    }

    /// Voice-actor radar: roles of this work's Japanese VAs in
    /// other works already in the user's list (watched > 0).
    static func voiceRadar(
        voiceActors: [String], library: [AnimeEntry], excluding entry: AnimeEntry
    ) async -> [(actor: String, roles: [String])] {
        let watched = library.filter {
            $0.id != entry.id && ($0.watchedEpisodes > 0 || $0.status == .completed)
        }
        guard !watched.isEmpty else { return [] }
        var results: [(actor: String, roles: [String])] = []
        for actor in voiceActors.prefix(8) {
            let query = """
            query ($search: String) {
              Staff(search: $search) {
                characters(sort: FAVOURITES_DESC, perPage: 25) {
                  edges {
                    node { name { full } }
                    media {
                      id idMal
                      title { english romaji }
                    }
                  }
                }
              }
            }
            """
            guard let data = await request(
                query: query, variables: ["search": actor]),
                  let decoded = try? JSONDecoder().decode(StaffResponse.self, from: data)
            else { continue }
            var roles: [String] = []
            for edge in decoded.data?.Staff?.characters?.edges ?? [] {
                for media in edge.media ?? [] {
                    let match = watched.first { lib in
                        (media.id != nil && lib.anilistId == media.id)
                            || (media.idMal != nil && lib.malId == media.idMal)
                    }
                    guard let match else { continue }
                    let character = edge.node?.name?.full ?? "شخصية"
                    let line = "\(character) في \(match.preferredTitle(language: "english"))"
                    if !roles.contains(line) { roles.append(line) }
                }
            }
            if !roles.isEmpty {
                results.append((actor: actor, roles: roles))
            }
        }
        return results
    }

    private struct StaffResponse: Decodable {
        struct DataBox: Decodable { var Staff: Staff? }
        struct Staff: Decodable { var characters: CharacterBox? }
        struct CharacterBox: Decodable { var edges: [Edge]? }
        struct Edge: Decodable {
            var node: CharacterNode?
            var media: [MediaNode]?
        }
        struct CharacterNode: Decodable { var name: NameBox? }
        struct NameBox: Decodable { var full: String? }
        struct MediaNode: Decodable {
            var id: Int?
            var idMal: Int?
            var title: TitleBox?
        }
        struct TitleBox: Decodable { var english: String?; var romaji: String? }
        var data: DataBox?
    }
}

// MARK: - AnimeThemes library

struct ThemeSong: Identifiable, Equatable, Codable {
    var animeTitle: String
    var kind: String        // OP / ED
    var sequence: Int?
    var songTitle: String?
    var artists: String?
    var link: String        // hosted WebM/OGG file
    var id: String { link }
    var label: String {
        let seq = sequence.map { " \($0)" } ?? ""
        return "\(kind)\(seq)\(songTitle.map { " — \($0)" } ?? "")"
    }
}

enum AnimeThemesService {
    /// OP/ED catalogue for a work, searched by English title.
    /// Tolerant JSON walk: the API nests anime → animethemes →
    /// song/artists + animethemeentries → videos (link).
    static func themes(for entry: AnimeEntry) async -> [ThemeSong] {
        let title = entry.englishTitle ?? entry.title
        let cacheKey = "animethemes-\(entry.anilistId ?? entry.malId ?? 0)-\(title.lowercased())"
        if let cached = await MetadataCache.shared.data(forKey: cacheKey) {
            if cached.isEmpty { return [] }
            if let decoded = try? JSONDecoder().decode([ThemeSong].self, from: cached) {
                return decoded
            }
        }
        var components = URLComponents(string: "https://api.animethemes.moe/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: title),
            URLQueryItem(
                name: "include[anime]",
                value: "animethemes.song.artists,animethemes.animethemeentries.videos.audio")
        ]
        guard let url = components?.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }

        let search = root["search"] as? [String: Any]
        let animeList = (search?["anime"] as? [[String: Any]]) ?? []
        // Prefer an exact-ish title match; otherwise first result.
        let chosen = animeList.first {
            (($0["name"] as? String) ?? "").lowercased() == title.lowercased()
        } ?? animeList.first
        guard let anime = chosen else {
            await MetadataCache.shared.storeMissing(forKey: cacheKey, ttl: 24 * 60 * 60)
            return []
        }
        let animeName = (anime["name"] as? String) ?? title
        var songs: [ThemeSong] = []
        for theme in (anime["animethemes"] as? [[String: Any]]) ?? [] {
            let kind = (theme["type"] as? String) ?? "OP"
            let sequence = theme["sequence"] as? Int
            let song = theme["song"] as? [String: Any]
            let songTitle = song?["title"] as? String
            let artists = ((song?["artists"] as? [[String: Any]]) ?? [])
                .compactMap { $0["name"] as? String }
                .joined(separator: "، ")
            var link: String?
            for themeEntry in (theme["animethemeentries"] as? [[String: Any]]) ?? [] {
                for video in (themeEntry["videos"] as? [[String: Any]]) ?? [] {
                    if let audio = video["audio"] as? [String: Any],
                       let audioLink = audio["link"] as? String {
                        link = audioLink
                        break
                    }
                    if link == nil, let videoLink = video["link"] as? String {
                        link = videoLink
                    }
                }
                if link != nil { break }
            }
            guard let link else { continue }
            songs.append(ThemeSong(
                animeTitle: animeName, kind: kind, sequence: sequence,
                songTitle: songTitle,
                artists: artists.isEmpty ? nil : artists, link: link))
        }
        songs.sort { ($0.kind, $0.sequence ?? 0) < ($1.kind, $1.sequence ?? 0) }
        if songs.isEmpty {
            await MetadataCache.shared.storeMissing(forKey: cacheKey, ttl: 24 * 60 * 60)
        } else if let encoded = try? JSONEncoder().encode(songs) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 14 * 24 * 60 * 60)
        }
        return songs
    }
}

/// Local favourite themes (UserDefaults, survives updates).
enum ThemeFavorites {
    private static let key = "nexep.favoriteThemes"
    static func all() -> [ThemeSong] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([ThemeSong].self, from: data)
        else { return [] }
        return decoded
    }
    static func toggle(_ song: ThemeSong) -> [ThemeSong] {
        var list = all()
        if let index = list.firstIndex(where: { $0.link == song.link }) {
            list.remove(at: index)
        } else {
            list.append(song)
        }
        if let encoded = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(encoded, forKey: key)
        }
        return list
    }
}

// MARK: - trace.moe screenshot search

struct TraceResult: Identifiable, Equatable {
    var anilistId: Int?
    var title: String
    var episode: String?
    var fromSeconds: Double
    var similarity: Double
    var imageURL: String?
    var isAdult: Bool
    var id: String { "\(anilistId ?? 0)-\(episode ?? "")-\(Int(fromSeconds))" }
    var timeLabel: String {
        let total = Int(fromSeconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

enum TraceMoeService {
    /// Sends the picked screenshot to api.trace.moe. Called only
    /// after the user picks an image and confirms in the UI.
    static func search(imageData: Data) async -> [TraceResult] {
        guard let url = URL(string:
            "https://api.trace.moe/search?anilistInfo&cutBorders") else { return [] }
        let boundary = "nexep-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(
            "multipart/form-data; boundary=\(boundary)",
            forHTTPHeaderField: "Content-Type")
        var body = Data()
        body.append(Data(
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"screenshot.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(imageData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        req.httpBody = body
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(TraceResponse.self, from: data)
        else { return [] }
        var seen: Set<String> = []
        return (decoded.result ?? []).compactMap { item in
            let title = item.anilist?.title?.english
                ?? item.anilist?.title?.romaji ?? "بدون عنوان"
            let result = TraceResult(
                anilistId: item.anilist?.id, title: title,
                episode: item.episodeLabel, fromSeconds: item.from ?? 0,
                similarity: item.similarity ?? 0, imageURL: item.image,
                isAdult: item.anilist?.isAdult ?? false)
            guard !seen.contains(result.id) else { return nil }
            seen.insert(result.id)
            return result
        }
    }

    private struct TraceResponse: Decodable {
        struct Item: Decodable {
            struct AniList: Decodable {
                struct Title: Decodable {
                    var english: String?
                    var romaji: String?
                }
                var id: Int?
                var title: Title?
                var isAdult: Bool?
            }
            var anilist: AniList?
            var episode: FlexibleEpisode?
            var from: Double?
            var similarity: Double?
            var image: String?
            var episodeLabel: String? { episode?.label }
        }
        struct FlexibleEpisode: Decodable {
            var label: String?
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let number = try? container.decode(Int.self) {
                    label = String(number)
                } else if let text = try? container.decode(String.self) {
                    label = text
                } else {
                    label = nil
                }
            }
        }
        var result: [Item]?
    }
}

// MARK: - Overview section (catch-up, timeline, themes, radar, calendar)

struct ClaudeOverviewSection: View {
    let entry: AnimeEntry
    let workInfo: WorkInfo?
    var onShowEpisodes: () -> Void = {}

    @EnvironmentObject private var store: Store
    @State private var relations: [RelatedWork] = []
    @State private var themes: [ThemeSong] = []
    @State private var favoriteThemes: [ThemeSong] = ThemeFavorites.all()
    @State private var radar: [(actor: String, roles: [String])] = []
    @State private var radarLoading = false
    @State private var radarLoaded = false
    @State private var targetDate = Date().addingTimeInterval(30 * 24 * 60 * 60)
    @State private var calendarMessage: String?
    @State private var previewWork: RelatedWork?

    private var liveEntry: AnimeEntry { store.entry(id: entry.id) ?? entry }

    var body: some View {
        Section("أدوات ذكية") {
            recapButton
            catchUpRow
            calendarRow
            if !relations.isEmpty { timelineRows }
            if !themes.isEmpty { themeRows }
            radarRows
        }
        .task {
            if let air = liveEntry.nextEpisodeAirDate, air > Date() {
                targetDate = air
            }
            relations = await AniListClaudeService.relations(for: liveEntry)
            themes = await AnimeThemesService.themes(for: liveEntry)
        }
        .sheet(item: $previewWork) { work in
            NavigationStack {
                EntryDetailView(entry: AnimeEntry(
                    title: work.title,
                    originalTitle: work.title,
                    totalEpisodes: work.episodes ?? 0,
                    status: .plan,
                    anilistId: work.anilistId,
                    malId: work.malId,
                    mediaKind: MediaKind.anime.rawValue,
                    isFilmFormat: work.format == "MOVIE",
                    firstAirYear: work.year), isPreview: true)
                .environmentObject(store)
            }
        }
    }

    // «وين وقفت؟» entry point into the existing «ما فاتني» recap.
    @ViewBuilder
    private var recapButton: some View {
        let away = liveEntry.status == .paused
            || (liveEntry.daysSinceLastWatched ?? 0) >= 14
        if away, liveEntry.watchedEpisodes > 0, !liveEntry.isFinished {
            Button { onShowEpisodes() } label: {
                Label("وين وقفت؟ — ملخص آخر ما شاهدته بدون حرق",
                      systemImage: "clock.arrow.circlepath")
            }
        }
    }

    // Catch-up calculator from real remaining episodes.
    @ViewBuilder
    private var catchUpRow: some View {
        let remaining = max(0, liveEntry.totalEpisodes - liveEntry.watchedEpisodes)
        if remaining > 0, !liveEntry.isMovie {
            VStack(alignment: .leading, spacing: 8) {
                Label("حاسبة اللحاق", systemImage: "hare.fill")
                    .font(.headline)
                DatePicker("أخلص قبل", selection: $targetDate,
                           in: Date()..., displayedComponents: .date)
                let days = max(1, Calendar.current.dateComponents(
                    [.day], from: Calendar.current.startOfDay(for: Date()),
                    to: Calendar.current.startOfDay(for: targetDate)).day ?? 1)
                let perDay = Int(ceil(Double(remaining) / Double(days)))
                Text("باقي لك \(remaining) حلقة. عشان تخلص خلال \(days) يوم تحتاج \(perDay) حلقة باليوم.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    // Explicit EventKit add — never silent/automatic.
    @ViewBuilder
    private var calendarRow: some View {
        let upcoming = (liveEntry.upcomingEpisodes ?? [])
            .filter { $0.airDate > Date() }
            .sorted { $0.airDate < $1.airDate }
        if !upcoming.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    Task {
                        calendarMessage = await CalendarService.addEpisodes(
                            entry: liveEntry, upcoming: upcoming)
                    }
                } label: {
                    Label("أضف مواعيد الحلقات الجاية لتقويم الآيفون (\(upcoming.count))",
                          systemImage: "calendar.badge.plus")
                }
                if let calendarMessage {
                    Text(calendarMessage)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private var timelineRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("ترتيب المشاهدة", systemImage: "timeline.selection")
                .font(.headline)
            ForEach(relations) { work in
                let isCurrent = work.relation == "CURRENT"
                let inLibrary = store.entries.first {
                    $0.anilistId == work.anilistId
                        || (work.malId != nil && $0.malId == work.malId)
                }
                Button {
                    if !isCurrent { previewWork = work }
                } label: {
                    HStack(spacing: 10) {
                        AsyncImage(url: work.coverURL.flatMap { URL(string: $0) }) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            default:
                                Color.accentColor.opacity(0.18)
                            }
                        }
                        .frame(width: 36, height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(work.title)
                                .font(.subheadline.weight(isCurrent ? .bold : .regular))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Text("\(work.formatLabel)\(work.year.map { " • \($0)" } ?? "")\(work.episodes.map { " • \($0) حلقة" } ?? "")")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        if isCurrent {
                            Text("أنت هنا")
                                .font(.caption.bold())
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(NexepTheme.violet, in: Capsule())
                                .foregroundColor(.white)
                        } else if let inLibrary {
                            Text(inLibrary.status.label)
                                .font(.caption.bold())
                                .foregroundColor(.green)
                        } else {
                            Text(work.relationLabel)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isCurrent)
            }
        }
        .padding(.vertical, 4)
    }

    private var themeRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("مكتبة الشارات", systemImage: "music.note.list")
                .font(.headline)
            ForEach(themes) { song in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.label)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let artists = song.artists {
                            Text(artists)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Button {
                        favoriteThemes = ThemeFavorites.toggle(song)
                    } label: {
                        Image(systemName: favoriteThemes.contains { $0.link == song.link }
                            ? "heart.fill" : "heart")
                            .foregroundColor(.pink)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("مفضلة الشارة")
                    if let url = URL(string: song.link) {
                        Link(destination: url) {
                            Image(systemName: "play.circle.fill")
                                .font(.title3)
                                .foregroundColor(NexepTheme.violet)
                        }
                        .accessibilityLabel("تشغيل الشارة")
                    }
                }
            }
            Text("التشغيل يفتح ملف الشارة من AnimeThemes (WebM/OGG ما يشتغل داخل مشغّل iOS).")
                .font(.caption2)
                .foregroundColor(.secondary)
            if !favoriteThemes.isEmpty {
                Text("شاراتك المفضلة: \(favoriteThemes.count)")
                    .font(.caption.bold())
                ForEach(favoriteThemes) { song in
                    if let url = URL(string: song.link) {
                        Link(destination: url) {
                            Label("\(song.animeTitle) — \(song.label)",
                                  systemImage: "heart.fill")
                                .font(.caption)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var radarRows: some View {
        let actors = Array(Set((workInfo?.characters ?? [])
            .compactMap(\.voiceActorName))).sorted()
        if !actors.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if !radarLoaded {
                    Button {
                        radarLoading = true
                        Task {
                            radar = await AniListClaudeService.voiceRadar(
                                voiceActors: actors,
                                library: store.entries,
                                excluding: liveEntry)
                            radarLoading = false
                            radarLoaded = true
                        }
                    } label: {
                        if radarLoading {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("ندور أصواتًا سمعتها قبل…")
                            }
                        } else {
                            Label("رادار المؤدين — وين سمعت هالأصوات قبل؟",
                                  systemImage: "waveform")
                        }
                    }
                    .disabled(radarLoading)
                } else if radar.isEmpty {
                    Label("رادار المؤدين: ما لقينا أدوارًا لهم بأعمال شفتها.",
                          systemImage: "waveform")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    Label("رادار المؤدين", systemImage: "waveform")
                        .font(.headline)
                    ForEach(radar, id: \.actor) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.actor)
                                .font(.subheadline.weight(.semibold))
                            ForEach(item.roles, id: \.self) { role in
                                Text("• \(role)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

// MARK: - Calendar (EventKit, explicit only)

enum CalendarService {
    static func addEpisodes(entry: AnimeEntry, upcoming: [UpcomingEpisode]) async -> String {
        let store = EKEventStore()
        let granted: Bool
        if #available(iOS 17.0, *) {
            granted = (try? await store.requestFullAccessToEvents()) ?? false
        } else {
            granted = await withCheckedContinuation { continuation in
                store.requestAccess(to: .event) { ok, _ in
                    continuation.resume(returning: ok)
                }
            }
        }
        guard granted else {
            return "ما أعطيت إذن التقويم، فما أضفنا شي. تقدر تفعّله من إعدادات الآيفون."
        }
        guard let calendar = store.defaultCalendarForNewEvents else {
            return "ما لقينا تقويمًا افتراضيًا للإضافة."
        }
        var added = 0
        var skipped = 0
        for episode in upcoming {
            let title = "\(entry.preferredTitle(language: "english")) — الحلقة \(episode.episode)"
            let predicate = store.predicateForEvents(
                withStart: episode.airDate.addingTimeInterval(-3600),
                end: episode.airDate.addingTimeInterval(3600),
                calendars: [calendar])
            if store.events(matching: predicate).contains(where: { $0.title == title }) {
                skipped += 1
                continue
            }
            let event = EKEvent(eventStore: store)
            event.title = title
            event.startDate = episode.airDate
            event.endDate = episode.airDate.addingTimeInterval(
                TimeInterval((entry.episodeRuntimeMinutes ?? 24) * 60))
            event.calendar = calendar
            event.notes = "موعد حلقة من Nexep"
            if (try? store.save(event, span: .thisEvent)) != nil {
                added += 1
            }
        }
        if added == 0, skipped > 0 {
            return "المواعيد موجودة بتقويمك أصلًا (\(skipped))."
        }
        return "أضفنا \(added) موعد لتقويمك\(skipped > 0 ? "، وتخطينا \(skipped) موجود أصلًا" : "")."
    }
}

// MARK: - Season rating curve

struct SeasonCurveView: View {
    let entry: AnimeEntry
    let catalog: EpisodeCatalog
    @EnvironmentObject private var store: Store

    private var liveEntry: AnimeEntry { store.entry(id: entry.id) ?? entry }

    private var points: [(episode: Int, mine: Double?, general: Double?)] {
        catalog.episodes
            .filter { $0.absolute != nil }
            .sorted { ($0.absolute ?? 0) < ($1.absolute ?? 0) }
            .map { episode in
                let absolute = episode.absolute ?? 0
                return (episode: absolute,
                        mine: liveEntry.episodeRatings?[String(absolute)],
                        general: episode.tmdbRating.flatMap { $0 > 0 ? $0 : nil })
            }
    }

    var body: some View {
        let rated = points.filter { $0.mine != nil }
        let general = points.filter { $0.general != nil }
        if !rated.isEmpty || general.count >= 2 {
            VStack(alignment: .leading, spacing: 8) {
                Label("منحنى الموسم", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.headline)
                Canvas { context, size in
                    func line(_ values: [(Int, Double)], color: Color) {
                        guard values.count >= 2,
                              let minEp = points.first?.episode,
                              let maxEp = points.last?.episode, maxEp > minEp
                        else { return }
                        var path = Path()
                        for (index, point) in values.enumerated() {
                            let x = size.width * CGFloat(point.0 - minEp) / CGFloat(maxEp - minEp)
                            let y = size.height * (1 - CGFloat(min(10, max(0, point.1))) / 10)
                            if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                            else { path.addLine(to: CGPoint(x: x, y: y)) }
                        }
                        context.stroke(path, with: .color(color), lineWidth: 2.5)
                    }
                    line(general.compactMap { p in p.general.map { (p.episode, $0) } },
                         color: .secondary)
                    line(rated.compactMap { p in p.mine.map { (p.episode, $0) } },
                         color: NexepTheme.violet)
                }
                .frame(height: 110)
                .background(Color.secondary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 14))
                HStack(spacing: 14) {
                    Label("تقييمك (\(rated.count))", systemImage: "line.diagonal")
                        .foregroundColor(NexepTheme.violet)
                    if general.count >= 2 {
                        Label("تقييم TMDB العام", systemImage: "line.diagonal")
                            .foregroundColor(.secondary)
                    }
                }
                .font(.caption.bold())
                if rated.isEmpty {
                    Text("قيّم حلقاتك من صفحة الحلقة وبيظهر منحنى تقييمك هنا.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// One-tap episode rating (5 stars = 10) for the episode sheet.
struct EpisodeRatingControl: View {
    let entry: AnimeEntry
    let absolute: Int
    @EnvironmentObject private var store: Store

    private var current: Double {
        (store.entry(id: entry.id) ?? entry).episodeRatings?[String(absolute)] ?? 0
    }

    var body: some View {
        HStack(spacing: 6) {
            Text("تقييمك للحلقة")
                .font(.subheadline.weight(.semibold))
            Spacer()
            ForEach(1...5, id: \.self) { star in
                Button {
                    let value = Double(star * 2)
                    store.setEpisodeRating(
                        entry, episode: absolute,
                        rating: current == value ? 0 : value)
                } label: {
                    Image(systemName: current >= Double(star * 2)
                        ? "star.fill" : "star")
                        .foregroundColor(.yellow)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("تقييم \(star * 2) من 10")
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - «وش هالأنمي؟» trace.moe search

struct TraceSearchView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var photoItem: PhotosPickerItem?
    @State private var imageData: Data?
    @State private var searching = false
    @State private var results: [TraceResult] = []
    @State private var searched = false
    @State private var previewResult: TraceResult?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label("وش هالأنمي؟", systemImage: "camera.viewfinder")
                        .font(.title2.bold())
                    Text("اختر لقطة شاشة من أنمي وندور لك العمل والحلقة والدقيقة. تنبيه: الصورة اللي تختارها تُرسل لخدمة trace.moe الخارجية للبحث، فلا تختار صورة خاصة.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label(imageData == nil ? "اختر لقطة من الصور" : "غيّر اللقطة",
                              systemImage: "photo.on.rectangle")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(NexepTheme.violet, in: RoundedRectangle(cornerRadius: 16))
                            .foregroundColor(.white)
                    }
                    if let imageData, let uiImage = UIImage(data: imageData) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                        Button {
                            searching = true
                            searched = false
                            Task {
                                results = await TraceMoeService.search(imageData: imageData)
                                searching = false
                                searched = true
                            }
                        } label: {
                            if searching {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("ندور…")
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                            } else {
                                Label("ابحث بهاللقطة", systemImage: "magnifyingglass")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(NexepTheme.deepViolet)
                        .disabled(searching)
                    }
                    if searched, results.isEmpty {
                        Text("ما لقينا تطابقًا واضحًا. جرّب لقطة أوضح بدون حدود سوداء أو ترجمة فوقها.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    ForEach(results) { result in
                        Button { previewResult = result } label: {
                            HStack(spacing: 12) {
                                AsyncImage(url: result.imageURL.flatMap { URL(string: $0) }) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().scaledToFill()
                                    default:
                                        Color.accentColor.opacity(0.18)
                                    }
                                }
                                .frame(width: 96, height: 54)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(result.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)
                                        .lineLimit(2)
                                    Text("\(result.episode.map { "الحلقة \($0) • " } ?? "")الدقيقة \(result.timeLabel) • تطابق \(Int((result.similarity * 100).rounded()))%")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.left")
                                    .font(.caption.bold())
                                    .foregroundColor(.secondary)
                            }
                            .padding(10)
                            .background(Color.secondary.opacity(0.10),
                                        in: RoundedRectangle(cornerRadius: 16))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .nexepBackground()
            .navigationTitle("وش هالأنمي؟")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { dismiss() }
                }
            }
            .onChange(of: photoItem) { item in
                Task {
                    imageData = try? await item?.loadTransferable(type: Data.self)
                    results = []
                    searched = false
                }
            }
            .sheet(item: $previewResult) { result in
                NavigationStack {
                    EntryDetailView(entry: AnimeEntry(
                        title: result.title,
                        originalTitle: result.title,
                        status: .plan,
                        anilistId: result.anilistId,
                        mediaKind: MediaKind.anime.rawValue,
                        isFilmFormat: false), isPreview: true)
                    .environmentObject(store)
                }
            }
        }
    }
}

// MARK: - Spotlight + quick actions (no entitlement needed)

extension Notification.Name {
    static let nexepQuickAction = Notification.Name("nexep.quickAction")
}

enum SpotlightIndexer {
    static let domain = "com.ghazoul.animetracker.library"

    static func index(entries: [AnimeEntry]) {
        let items = entries.map { entry in
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            attributes.title = entry.preferredTitle(language: "english")
            attributes.contentDescription =
                "\(entry.status.label) • \(entry.watchedEpisodes)/\(entry.totalEpisodes) حلقة"
            attributes.keywords = [entry.title, entry.originalTitle]
                + entry.genres
            return CSSearchableItem(
                uniqueIdentifier: entry.id.uuidString,
                domainIdentifier: domain,
                attributeSet: attributes)
        }
        CSSearchableIndex.default().deleteSearchableItems(
            withDomainIdentifiers: [domain]) { _ in
            CSSearchableIndex.default().indexSearchableItems(items) { _ in }
        }
    }
}

