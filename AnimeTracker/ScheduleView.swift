import SwiftUI

/// Season-wide airing schedule (AniList) for today + 6 days,
/// grouped by day with the exact air time. Anime that are in the
/// user's list are badged («من قائمتك» / «من مفضلتك») and can be
/// isolated with the «قائمتي» filter. Tracked entries that have a
/// date from TMDB/Cinemeta but are not found in AniList still show.
/// Hidden entries never appear as «mine».
struct ScheduleView: View {
    @EnvironmentObject private var store: Store
    @StateObject private var season = SeasonScheduleModel()
    @State private var isRefreshing = false
    @State private var scope: Scope = .all

    private enum Scope: String, CaseIterable, Identifiable {
        case all, mine
        var id: String { rawValue }
        var label: String { self == .all ? "كل الموسم" : "قائمتي" }
    }

    /// An episode of one of the user's own entries (TMDB/Cinemeta).
    private struct ScheduleItem {
        let entry: AnimeEntry
        let episode: Int
        let airDate: Date
    }

    /// One schedule row, from AniList or from the user's own data.
    private struct Row: Identifiable {
        let id: String
        let title: String
        let posterURL: URL?
        let episode: Int
        let airDate: Date
        let hasExactTime: Bool
        let entry: AnimeEntry?
        let pageURL: URL?
    }

    private struct DayGroup: Identifiable {
        let day: Date
        let items: [Row]
        var id: Date { day }
    }

    private struct Lookup {
        var byAnilist: [Int: AnimeEntry] = [:]
        var byMal: [Int: AnimeEntry] = [:]
        var byTitle: [String: AnimeEntry] = [:]
    }

    // MARK: - Data

    /// Episodes of the user's own watching/planned entries airing
    /// from today through today + 6 days (previous behaviour).
    private var ownItems: [ScheduleItem] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let weekEnd = calendar.date(byAdding: .day, value: 7, to: today) else {
            return []
        }
        var items: [ScheduleItem] = []
        var seen: Set<String> = []
        for entry in store.visibleEntries
        where entry.status == .watching || entry.status == .plan {
            var candidates: [(episode: Int, airDate: Date)] =
                (entry.upcomingEpisodes ?? []).map { ($0.episode, $0.airDate) }
            if let number = entry.nextEpisodeNumber, let date = entry.nextEpisodeAirDate {
                candidates.append((number, date))
            }
            for candidate in candidates {
                let day = calendar.startOfDay(for: candidate.airDate)
                guard day >= today, day < weekEnd,
                      !entry.watchedSet.contains(candidate.episode)
                else { continue }
                let key = "\(entry.id.uuidString)-\(candidate.episode)"
                guard seen.insert(key).inserted else { continue }
                items.append(ScheduleItem(entry: entry,
                                          episode: candidate.episode,
                                          airDate: candidate.airDate))
            }
        }
        return items
    }

    private var lookup: Lookup {
        var result = Lookup()
        for entry in store.visibleEntries {
            if let id = entry.anilistId { result.byAnilist[id] = entry }
            if let id = entry.malId { result.byMal[id] = entry }
            let titles: [String] = [entry.englishTitle, entry.title, entry.originalTitle]
                .compactMap { $0 }
            for raw in titles {
                let key = Self.normalize(raw)
                if key.count >= 4 { result.byTitle[key] = entry }
            }
        }
        return result
    }

    private func matchedEntry(
        for slot: SeasonScheduleModel.Slot,
        in lookup: Lookup
    ) -> AnimeEntry? {
        if let entry = lookup.byAnilist[slot.mediaId] { return entry }
        if let mal = slot.malId, let entry = lookup.byMal[mal] { return entry }
        let titles: [String] = [slot.english, slot.romaji].compactMap { $0 }
        for raw in titles {
            if let entry = lookup.byTitle[Self.normalize(raw)] { return entry }
        }
        return nil
    }

    private var allRows: [Row] {
        let lookup = self.lookup
        var rows: [Row] = []
        var matchedIds: Set<UUID> = []

        for slot in season.slots {
            let entry = matchedEntry(for: slot, in: lookup)
            if let entry { matchedIds.insert(entry.id) }
            let title: String = entry?.preferredTitle(language: store.titleLanguage)
                ?? slot.english ?? slot.romaji ?? "—"
            rows.append(Row(
                id: "a-\(slot.id)",
                title: title,
                posterURL: entry?.posterURL ?? slot.coverURL,
                episode: slot.episode,
                airDate: slot.airDate,
                hasExactTime: true,
                entry: entry,
                pageURL: slot.pageURL))
        }

        for item in ownItems where !matchedIds.contains(item.entry.id) {
            rows.append(Row(
                id: "o-\(item.entry.id.uuidString)-\(item.episode)",
                title: item.entry.preferredTitle(language: store.titleLanguage),
                posterURL: item.entry.posterURL,
                episode: item.episode,
                airDate: item.airDate,
                hasExactTime: false,
                entry: item.entry,
                pageURL: nil))
        }

        return rows.sorted { lhs, rhs in
            if lhs.airDate != rhs.airDate { return lhs.airDate < rhs.airDate }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    private var dayGroups: [DayGroup] {
        let calendar = Calendar.current
        let rows = scope == .mine ? allRows.filter { $0.entry != nil } : allRows
        let grouped = Dictionary(grouping: rows) {
            calendar.startOfDay(for: $0.airDate)
        }
        return grouped.keys.sorted().map { day in
            DayGroup(day: day, items: grouped[day] ?? [])
        }
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Picker("النطاق", selection: $scope) {
                        ForEach(Scope.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)

                    statusArea

                    ForEach(dayGroups) { group in
                        daySection(group)
                    }

                    if !season.slots.isEmpty {
                        Text("مواعيد الموسم من AniList بتوقيت جهازك. أنمياتك عليها علامة «من قائمتك».")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding()
            }
            .nexepBackground()
            .navigationTitle("الجدول")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        refresh()
                    } label: {
                        if isRefreshing {
                            ProgressView()
                        } else {
                            Label("تحديث المواعيد", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .disabled(isRefreshing)
                }
            }
            .refreshable {
                await refreshAsync()
            }
            .task {
                await season.load()
            }
        }
    }

    @ViewBuilder
    private var statusArea: some View {
        if season.loading && season.slots.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                Text("نجيب جدول الموسم…")
                    .foregroundColor(.secondary)
            }
        } else if season.failed && season.slots.isEmpty {
            failedState
        } else if dayGroups.isEmpty {
            Text(scope == .mine
                 ? "ما فيه حلقات من أنمياتك هالأسبوع. جرّب «كل الموسم»."
                 : "ما فيه حلقات هالأسبوع.")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Day section

    private func daySection(_ group: DayGroup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(dayTitle(for: group.day))
                    .font(.title3.bold())
                Text(Self.dateFormatter.string(from: group.day))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(group.items.count) حلقة")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundColor(Color.accentColor)
                    .clipShape(Capsule())
            }

            ForEach(group.items) { row in
                rowCard(row)
            }
        }
    }

    @ViewBuilder
    private func rowCard(_ row: Row) -> some View {
        if let entry = row.entry {
            NavigationLink {
                EntryDetailView(entry: entry)
            } label: {
                rowContent(row, chevron: "chevron.left")
            }
            .buttonStyle(.plain)
        } else if let url = row.pageURL {
            Link(destination: url) {
                rowContent(row, chevron: "arrow.up.left.square")
            }
            .buttonStyle(.plain)
        } else {
            rowContent(row, chevron: nil)
        }
    }

    private func rowContent(_ row: Row, chevron: String?) -> some View {
        HStack(spacing: 12) {
            poster(row.posterURL)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title)
                    .font(.headline)
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("الحلقة \(row.episode)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Color.accentColor)
                timeLine(row)
                badges(row)
            }
            Spacer()
            if let chevron {
                Image(systemName: chevron)
                    .font(.footnote.bold())
                    .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(16)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func timeLine(_ row: Row) -> some View {
        if row.hasExactTime {
            HStack(spacing: 6) {
                Text(Self.timeFormatter.string(from: row.airDate))
                    .font(.caption)
                    .foregroundColor(.secondary)
                if row.airDate <= Date() {
                    Text("نزلت")
                        .font(.caption.bold())
                        .foregroundColor(.green)
                }
            }
        } else if Calendar.current.isDateInToday(row.airDate) {
            Text("نزلت الآن")
                .font(.caption.bold())
                .foregroundColor(.green)
        }
    }

    @ViewBuilder
    private func badges(_ row: Row) -> some View {
        if let entry = row.entry {
            HStack(spacing: 10) {
                Label(entry.favorite ? "من مفضلتك" : "من قائمتك",
                      systemImage: entry.favorite ? "heart.fill" : "bookmark.fill")
                    .font(.caption2.bold())
                    .foregroundColor(entry.favorite ? .pink : Color.accentColor)
                if entry.watchedSet.contains(row.episode) {
                    Label("شاهدتها", systemImage: "checkmark.circle.fill")
                        .font(.caption2.bold())
                        .foregroundColor(.green)
                }
            }
        }
    }

    private func poster(_ url: URL?) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            default:
                ZStack {
                    Color.accentColor.opacity(0.18)
                    Image(systemName: "photo")
                        .foregroundColor(Color.accentColor)
                }
            }
        }
        .frame(width: 54, height: 78)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func dayTitle(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "اليوم" }
        if calendar.isDateInTomorrow(day) { return "بكرة" }
        return Self.weekdayFormatter.string(from: day)
    }

    // MARK: - Failed state

    private var failedState: some View {
        VStack(spacing: 14) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: 44))
                .foregroundColor(Color.accentColor)
            Text("تعذّر جلب جدول الموسم")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("تأكد من اتصالك بالإنترنت وحاول مرة ثانية.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button {
                refresh()
            } label: {
                if isRefreshing {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("جارٍ تحديث المواعيد…")
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                } else {
                    Label("تحديث المواعيد", systemImage: "arrow.triangle.2.circlepath")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.accentColor)
            .disabled(isRefreshing)
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .background(Color.accentColor.opacity(0.08))
        .cornerRadius(18)
    }

    // MARK: - Refresh

    private func refresh() {
        guard !isRefreshing else { return }
        Task { await refreshAsync() }
    }

    @MainActor
    private func refreshAsync() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await season.load(force: true)
        await store.refreshNextEpisodeInfo()
        _ = await store.syncStremio()
    }

    // MARK: - Helpers

    private static func normalize(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let weekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateFormat = "EEEE"
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()
}

// MARK: - AniList airing schedule (season-wide)

@MainActor
final class SeasonScheduleModel: ObservableObject {
    struct Slot: Identifiable {
        let mediaId: Int
        let malId: Int?
        let episode: Int
        let airDate: Date
        let english: String?
        let romaji: String?
        let coverURL: URL?
        let pageURL: URL?
        var id: String { "\(mediaId)-\(episode)" }
    }

    @Published var slots: [Slot] = []
    @Published var loading = false
    @Published var failed = false

    private var loadedAt: Date?

    private struct Response: Decodable { let data: DataBox? }
    private struct DataBox: Decodable {
        let page: PageBox
        enum CodingKeys: String, CodingKey { case page = "Page" }
    }
    private struct PageBox: Decodable {
        let pageInfo: PageInfo
        let airingSchedules: [Airing]
    }
    private struct PageInfo: Decodable { let hasNextPage: Bool? }
    private struct Airing: Decodable {
        let airingAt: Int
        let episode: Int
        let media: Media?
    }
    private struct Media: Decodable {
        struct Title: Decodable {
            let romaji: String?
            let english: String?
        }
        struct Cover: Decodable { let large: String? }
        let id: Int
        let idMal: Int?
        let title: Title
        let coverImage: Cover?
        let siteUrl: String?
        let isAdult: Bool?
    }

    private static let query = """
    query ($from: Int, $to: Int, $page: Int) {
      Page(page: $page, perPage: 50) {
        pageInfo { hasNextPage }
        airingSchedules(airingAt_greater: $from, airingAt_lesser: $to, sort: TIME) {
          airingAt
          episode
          media {
            id
            idMal
            title { romaji english }
            coverImage { large }
            siteUrl
            isAdult
          }
        }
      }
    }
    """

    /// Loads today + 6 days of airing episodes, cached 30 minutes.
    func load(force: Bool = false) async {
        if !force, let loadedAt, !slots.isEmpty,
           Date().timeIntervalSince(loadedAt) < 30 * 60 {
            return
        }
        guard !loading else { return }
        loading = true
        failed = false
        defer { loading = false }

        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        guard let end = calendar.date(byAdding: .day, value: 7, to: start) else { return }
        let from = Int(start.timeIntervalSince1970)
        let to = Int(end.timeIntervalSince1970)

        var collected: [Slot] = []
        var page = 1
        var hasNext = true
        do {
            while hasNext, page <= 8 {
                let result = try await fetchPage(page, from: from, to: to)
                collected.append(contentsOf: result.slots)
                hasNext = result.hasNext
                page += 1
            }
            slots = collected
            loadedAt = Date()
        } catch {
            if collected.isEmpty {
                failed = slots.isEmpty
            } else {
                slots = collected
            }
        }
    }

    private func fetchPage(
        _ page: Int,
        from: Int,
        to: Int
    ) async throws -> (slots: [Slot], hasNext: Bool) {
        guard let url = URL(string: "https://graphql.anilist.co") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let variables: [String: Int] = ["from": from, "to": to, "page": page]
        let body: [String: Any] = ["query": Self.query, "variables": variables]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await URLSession.shared.data(for: request)
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard let box = decoded.data else { throw URLError(.cannotParseResponse) }

        let slots: [Slot] = box.page.airingSchedules.compactMap { airing in
            guard let media = airing.media, media.isAdult != true else { return nil }
            return Slot(
                mediaId: media.id,
                malId: media.idMal,
                episode: airing.episode,
                airDate: Date(timeIntervalSince1970: TimeInterval(airing.airingAt)),
                english: media.title.english,
                romaji: media.title.romaji,
                coverURL: media.coverImage?.large.flatMap { URL(string: $0) },
                pageURL: media.siteUrl.flatMap { URL(string: $0) })
        }
        return (slots, box.page.pageInfo.hasNextPage ?? false)
    }
}
