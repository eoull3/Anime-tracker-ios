import SwiftUI

// MARK: - Monthly summary data («وش تابعت هذا الشهر», Nexep 2.7;
// podium redesign in 2.8)

/// One work on the monthly podium: how much of it was watched in
/// the month, with its own known/unknown runtime split.
struct MonthlyTopWork: Identifiable {
    let id: UUID
    let title: String
    let posterURL: URL?
    /// Episodes watched (series) or times watched (movie).
    let count: Int
    let knownMinutes: Int
    let unknownRuntimeCount: Int
    let isMovie: Bool

    /// «٣ حلقات • ساعتان» / «شاهدته مرة • ساعة و٤٠ دقيقة», with an
    /// explicit note when some/all runtimes are unknown.
    var detailText: String {
        let countText: String
        if isMovie {
            countText = count == 1 ? "شاهدته مرة وحدة" : "شاهدته \(count) مرات"
        } else {
            countText = count == 1 ? "حلقة وحدة" : "\(count) حلقة"
        }
        if knownMinutes > 0 {
            var text = "\(countText) • \(MonthlySummaryData.formatMinutes(knownMinutes))"
            if unknownRuntimeCount > 0 {
                text += " (+ \(unknownRuntimeCount) بلا مدة معروفة)"
            }
            return text
        }
        return "\(countText) • المدة غير معروفة"
    }
}

/// One month of watching, computed from the per-episode history.
/// Historical imports are excluded (as in 2.3 stats) so importing
/// a library never inflates the current month. Anime series and
/// anime films are counted separately (Nexep 2.8 podium).
struct MonthlySummaryData {
    let monthStart: Date
    /// All watch events in the month (episodes + film watches).
    let episodes: Int
    let animeEpisodes: Int
    let movieWatches: Int
    /// Known-runtime minutes, split by kind; total = anime + movie.
    let knownMinutes: Int
    let animeMinutes: Int
    let movieMinutes: Int
    let unknownRuntimeCount: Int
    let animeUnknownRuntimeCount: Int
    let movieUnknownRuntimeCount: Int
    let startedTitles: [String]
    let completedTitles: [String]
    /// Top 3 series / films of the month, most watched first.
    let topAnime: [MonthlyTopWork]
    let topMovies: [MonthlyTopWork]
    let activeDays: Int
    let longestStreakInMonth: Int
    let topGenre: String?

    var topTitle: String? { topAnime.first?.title }
    var topTitleEpisodes: Int { topAnime.first?.count ?? 0 }

    var hoursText: String { Self.formatMinutes(knownMinutes) }
    var animeHoursText: String { Self.formatMinutes(animeMinutes) }
    var movieHoursText: String { Self.formatMinutes(movieMinutes) }

    /// Clear Arabic duration: «٤٥ دقيقة» / «ساعة» / «ساعتان» /
    /// «٣ ساعات» / «ساعة و٢٠ دقيقة».
    static func formatMinutes(_ minutes: Int) -> String {
        if minutes <= 0 { return "٠ دقيقة" }
        if minutes < 60 { return "\(minutes) دقيقة" }
        let hours = minutes / 60
        let rest = minutes % 60
        let hoursText: String
        switch hours {
        case 1: hoursText = "ساعة"
        case 2: hoursText = "ساعتان"
        case 3...10: hoursText = "\(hours) ساعات"
        default: hoursText = "\(hours) ساعة"
        }
        if rest == 0 { return hoursText }
        return "\(hoursText) و\(rest) دقيقة"
    }

    var monthTitle: String {
        Self.monthFormatter.string(from: monthStart)
    }

    static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateFormat = "MMMM yyyy"
        return formatter
    }()

    @MainActor
    static func compute(store: Store, monthStart: Date) -> MonthlySummaryData {
        let calendar = Calendar.current
        guard let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) else {
            return MonthlySummaryData(
                monthStart: monthStart, episodes: 0, animeEpisodes: 0,
                movieWatches: 0, knownMinutes: 0, animeMinutes: 0,
                movieMinutes: 0, unknownRuntimeCount: 0,
                animeUnknownRuntimeCount: 0, movieUnknownRuntimeCount: 0,
                startedTitles: [], completedTitles: [],
                topAnime: [], topMovies: [], activeDays: 0,
                longestStreakInMonth: 0, topGenre: nil)
        }
        let entriesById = Dictionary(
            store.entries.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let activity = store.watchEvents.filter { $0.isHistorical != true }
        let monthEvents = activity.filter { $0.date >= monthStart && $0.date < monthEnd }

        // Per-work tallies, split into series vs films.
        struct Tally {
            var count = 0
            var knownMinutes = 0
            var unknownRuntime = 0
        }
        var tallies: [UUID: Tally] = [:]
        var genreCounts: [String: Int] = [:]
        var days = Set<Date>()
        for event in monthEvents {
            var tally = tallies[event.entryId] ?? Tally()
            tally.count += 1
            let minutes = event.durationMinutes
                ?? entriesById[event.entryId]?.episodeRuntimeMinutes
            if let minutes, minutes > 0 {
                tally.knownMinutes += minutes
            } else {
                tally.unknownRuntime += 1
            }
            tallies[event.entryId] = tally
            days.insert(calendar.startOfDay(for: event.date))
            if let entry = entriesById[event.entryId] {
                for genre in Set(entry.genres) where !genre.isEmpty {
                    genreCounts[genre, default: 0] += 1
                }
            }
        }

        var animeEpisodes = 0
        var movieWatches = 0
        var animeMinutes = 0
        var movieMinutes = 0
        var animeUnknown = 0
        var movieUnknown = 0
        var animeWorks: [MonthlyTopWork] = []
        var movieWorks: [MonthlyTopWork] = []
        for (entryId, tally) in tallies {
            guard let entry = entriesById[entryId] else { continue }
            let work = MonthlyTopWork(
                id: entry.id,
                title: entry.preferredTitle(language: store.titleLanguage),
                posterURL: entry.posterURL,
                count: tally.count,
                knownMinutes: tally.knownMinutes,
                unknownRuntimeCount: tally.unknownRuntime,
                isMovie: entry.isMovie)
            if entry.isMovie {
                movieWatches += tally.count
                movieMinutes += tally.knownMinutes
                movieUnknown += tally.unknownRuntime
                movieWorks.append(work)
            } else {
                animeEpisodes += tally.count
                animeMinutes += tally.knownMinutes
                animeUnknown += tally.unknownRuntime
                animeWorks.append(work)
            }
        }
        func podiumOrder(_ a: MonthlyTopWork, _ b: MonthlyTopWork) -> Bool {
            if a.count != b.count { return a.count > b.count }
            if a.knownMinutes != b.knownMinutes {
                return a.knownMinutes > b.knownMinutes
            }
            return a.title < b.title
        }
        let topAnime = Array(animeWorks.sorted(by: podiumOrder).prefix(3))
        let topMovies = Array(movieWorks.sorted(by: podiumOrder).prefix(3))

        // Started: first-ever activity event falls in this month.
        var firstEventByEntry: [UUID: Date] = [:]
        for event in activity {
            if let existing = firstEventByEntry[event.entryId] {
                firstEventByEntry[event.entryId] = min(existing, event.date)
            } else {
                firstEventByEntry[event.entryId] = event.date
            }
        }
        var started: [String] = []
        for (entryId, firstDate) in firstEventByEntry
        where firstDate >= monthStart && firstDate < monthEnd {
            if let entry = entriesById[entryId] {
                started.append(entry.preferredTitle(language: store.titleLanguage))
            }
        }
        started.sort()

        // Completed: finished now, and the completing episode was
        // recorded in this month.
        var completed: [String] = []
        for entry in store.entries where entry.isFinished && entry.totalEpisodes > 0 {
            let finishing = monthEvents.contains {
                $0.entryId == entry.id && $0.episode == entry.totalEpisodes
            }
            if finishing {
                completed.append(entry.preferredTitle(language: store.titleLanguage))
            }
        }
        completed.sort()

        let topGenre = genreCounts.max { $0.value < $1.value }?.key

        // Longest run of consecutive active days inside the month.
        var longest = 0
        var running = 0
        var previous: Date?
        for day in days.sorted() {
            if let previous,
               let next = calendar.date(byAdding: .day, value: 1, to: previous),
               next == day {
                running += 1
            } else {
                running = 1
            }
            longest = max(longest, running)
            previous = day
        }

        return MonthlySummaryData(
            monthStart: monthStart,
            episodes: monthEvents.count,
            animeEpisodes: animeEpisodes,
            movieWatches: movieWatches,
            knownMinutes: animeMinutes + movieMinutes,
            animeMinutes: animeMinutes,
            movieMinutes: movieMinutes,
            unknownRuntimeCount: animeUnknown + movieUnknown,
            animeUnknownRuntimeCount: animeUnknown,
            movieUnknownRuntimeCount: movieUnknown,
            startedTitles: started,
            completedTitles: completed,
            topAnime: topAnime,
            topMovies: topMovies,
            activeDays: days.count,
            longestStreakInMonth: longest,
            topGenre: topGenre)
    }

    var shareText: String {
        var lines: [String] = []
        lines.append("وش تابعت في \(monthTitle) مع Nexep")
        lines.append("حلقات أنمي شاهدتها: \(animeEpisodes)")
        lines.append("أفلام شاهدتها: \(movieWatches)")
        lines.append("مجموع ساعات المشاهدة: \(hoursText) (أنمي \(animeHoursText) + أفلام \(movieHoursText))")
        if unknownRuntimeCount > 0 {
            lines.append("حلقات بلا مدة معروفة ما انحسبت في الساعات: \(unknownRuntimeCount)")
        }
        lines.append("أيام تابعت فيها: \(activeDays)")
        if !topAnime.isEmpty {
            lines.append("أكثر أنميات تابعتها:")
            for (index, work) in topAnime.enumerated() {
                lines.append("\(index + 1). \(work.title) — \(work.detailText)")
            }
        }
        if !topMovies.isEmpty {
            lines.append("أكثر أفلام شاهدتها:")
            for (index, work) in topMovies.enumerated() {
                lines.append("\(index + 1). \(work.title) — \(work.detailText)")
            }
        }
        if !completedTitles.isEmpty {
            lines.append("أنميات أكملتها: \(completedTitles.joined(separator: "، "))")
        }
        if !startedTitles.isEmpty {
            lines.append("أنميات بدأتها: \(startedTitles.joined(separator: "، "))")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Podium (الأول بالوسط، الثاني والثالث على الجانبين)

/// Podium for the top 3 works: #1 large in the centre, #2 on the
/// right and #3 on the left (RTL reading order), each with a rank
/// badge, title, episode count and its own watching hours.
struct MonthlyPodiumView: View {
    let works: [MonthlyTopWork]
    let accent: Color
    /// Share-card rendering cannot load network posters, so the
    /// card uses a coloured placeholder instead.
    var loadPosters: Bool = true

    var body: some View {
        // In RTL the first HStack item sits on the right, so this
        // order reads: الثاني (يمين) – الأول (وسط) – الثالث (يسار).
        HStack(alignment: .bottom, spacing: 12) {
            column(rank: 2)
            column(rank: 1)
            column(rank: 3)
        }
        .frame(maxWidth: .infinity)
        .environment(\.layoutDirection, .rightToLeft)
    }

    @ViewBuilder
    private func column(rank: Int) -> some View {
        if rank - 1 < works.count {
            let work = works[rank - 1]
            let isFirst = rank == 1
            VStack(spacing: 6) {
                poster(for: work, rank: rank)
                Text(work.title)
                    .font(isFirst ? .headline : .subheadline.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(work.detailText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, isFirst ? 0 : 34)
        } else {
            // Keep the winner centred when there are fewer than 3.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 1)
        }
    }

    private func poster(for work: MonthlyTopWork, rank: Int) -> some View {
        let isFirst = rank == 1
        let width: CGFloat = isFirst ? 118 : 82
        let height: CGFloat = isFirst ? 172 : 120
        return ZStack(alignment: .topTrailing) {
            Group {
                if loadPosters, let url = work.posterURL {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image
                                .resizable()
                                .scaledToFill()
                        } else {
                            placeholder(for: work)
                        }
                    }
                } else {
                    placeholder(for: work)
                }
            }
            .frame(width: width, height: height)
            .clipped()
            .cornerRadius(14)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(isFirst ? accent : Color.secondary.opacity(0.35),
                            lineWidth: isFirst ? 2.5 : 1))

            Text("\(rank)")
                .font(isFirst ? .title3.bold() : .headline.bold())
                .foregroundColor(.white)
                .frame(width: isFirst ? 34 : 28, height: isFirst ? 34 : 28)
                .background(rankColor(rank))
                .clipShape(Circle())
                .offset(x: 8, y: -8)
        }
    }

    private func placeholder(for work: MonthlyTopWork) -> some View {
        ZStack {
            accent.opacity(0.18)
            Image(systemName: work.isMovie ? "film.fill" : "play.rectangle.fill")
                .font(.title)
                .foregroundColor(accent)
        }
    }

    private func rankColor(_ rank: Int) -> Color {
        switch rank {
        case 1: return Color(red: 0.85, green: 0.64, blue: 0.10) // ذهبي
        case 2: return Color(red: 0.55, green: 0.58, blue: 0.62) // فضي
        default: return Color(red: 0.72, green: 0.45, blue: 0.20) // برونزي
        }
    }
}

// MARK: - Shareable card

/// The summary as a designed card; rendered to an image for
/// sharing with ImageRenderer. Same podium spirit as the screen.
struct MonthlySummaryCard: View {
    let summary: MonthlySummaryData
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("وش تابعت في \(summary.monthTitle)", systemImage: "calendar.badge.checkmark")
                .font(.title3.bold())
                .foregroundColor(accent)

            if !summary.topAnime.isEmpty {
                Text("أكثر أنميات تابعتها")
                    .font(.headline)
                MonthlyPodiumView(works: summary.topAnime, accent: accent,
                                  loadPosters: false)
            }
            if !summary.topMovies.isEmpty {
                Text("أكثر أفلام شاهدتها")
                    .font(.headline)
                MonthlyPodiumView(works: summary.topMovies, accent: accent,
                                  loadPosters: false)
            }

            VStack(alignment: .leading, spacing: 6) {
                metricRow(label: "حلقات أنمي شاهدتها",
                          value: "\(summary.animeEpisodes)")
                metricRow(label: "أفلام شاهدتها",
                          value: "\(summary.movieWatches)")
                metricRow(label: "مجموع ساعات المشاهدة",
                          value: summary.hoursText)
                metricRow(label: "منها ساعات الأنمي",
                          value: summary.animeHoursText)
                metricRow(label: "منها ساعات الأفلام",
                          value: summary.movieHoursText)
                metricRow(label: "أيام تابعت فيها",
                          value: "\(summary.activeDays)")
            }

            if !summary.completedTitles.isEmpty {
                Label(
                    "أنميات أكملتها: \(summary.completedTitles.joined(separator: "، "))",
                    systemImage: "checkmark.seal.fill")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !summary.startedTitles.isEmpty {
                Label(
                    "أنميات بدأتها: \(summary.startedTitles.joined(separator: "، "))",
                    systemImage: "play.circle.fill")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Nexep")
                .font(.caption.bold())
                .foregroundColor(accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(accent.opacity(0.12))
        .cornerRadius(20)
    }

    private func metricRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.bold())
        }
    }
}

// MARK: - Full monthly summary screen

struct MonthlySummaryView: View {
    @EnvironmentObject private var store: Store
    @State private var monthOffset = 0
    @State private var shareImageURL: URL?

    private var monthStart: Date {
        let calendar = Calendar.current
        let now = Date()
        let components = calendar.dateComponents([.year, .month], from: now)
        let current = calendar.date(from: components) ?? now
        return calendar.date(byAdding: .month, value: monthOffset, to: current) ?? current
    }

    private var summary: MonthlySummaryData {
        MonthlySummaryData.compute(store: store, monthStart: monthStart)
    }

    private var accent: Color {
        Color(hex: store.accentColorHex) ?? Color.accentColor
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                monthPicker
                animePodiumSection
                moviePodiumSection
                hoursSection
                detailsSection
                shareSection
                Text("الأرقام من سجل مشاهدتك، والحلقات المستوردة تاريخيًا ما تنحسب في نشاط الشهر. الساعات محسوبة من مدة الحلقة أو الفيلم المعروفة فقط، وأي حلقة بلا مدة معروفة تنذكر بعددها ولا تدخل في الساعات.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding()
        }
        .navigationTitle("وش تابعت هذا الشهر")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: monthOffset) {
            renderShareImage()
        }
    }

    private var monthPicker: some View {
        HStack {
            Button {
                monthOffset -= 1
            } label: {
                Label("الشهر اللي قبل", systemImage: "chevron.right")
                    .font(.footnote.bold())
            }
            Spacer()
            Text(summary.monthTitle)
                .font(.headline)
            Spacer()
            Button {
                monthOffset += 1
            } label: {
                Label("الشهر اللي بعد", systemImage: "chevron.left")
                    .font(.footnote.bold())
            }
            .disabled(monthOffset >= 0)
        }
    }

    private var animePodiumSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("أكثر أنميات تابعتها هذا الشهر", systemImage: "flame.fill")
                .font(.headline)
                .foregroundColor(accent)
            if summary.topAnime.isEmpty {
                Text("ما سجلنا حلقات أنمي في هذا الشهر. شاهد حلقة وبتلقى أكثر أنمياتك هنا.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                MonthlyPodiumView(works: summary.topAnime, accent: accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(18)
    }

    private var moviePodiumSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("أكثر أفلام شاهدتها هذا الشهر", systemImage: "film.fill")
                .font(.headline)
                .foregroundColor(accent)
            if summary.topMovies.isEmpty {
                Text("ما شاهدت أفلام أنمي مسجلة في هذا الشهر.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                MonthlyPodiumView(works: summary.topMovies, accent: accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(18)
    }

    /// Hours, split clearly: total = anime hours + movie hours,
    /// plus what could not be counted for lack of a known runtime.
    private var hoursSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("ساعات المشاهدة مقسمة", systemImage: "clock.fill")
                .font(.headline)
                .foregroundColor(accent)
            detailRow(
                icon: "sum",
                title: "مجموع ساعات المشاهدة",
                value: summary.hoursText)
            detailRow(
                icon: "play.rectangle.fill",
                title: "منها ساعات الأنمي (\(summary.animeEpisodes) حلقة)",
                value: summary.animeHoursText)
            detailRow(
                icon: "film.fill",
                title: "منها ساعات الأفلام (\(summary.movieWatches) فيلم)",
                value: summary.movieHoursText)
            if summary.unknownRuntimeCount > 0 {
                detailRow(
                    icon: "questionmark.circle.fill",
                    title: "حلقات وأفلام بلا مدة معروفة (ما انحسبت في الساعات)",
                    value: "\(summary.unknownRuntimeCount)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(18)
    }

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("تفاصيل الشهر", systemImage: "list.bullet.rectangle.fill")
                .font(.headline)
                .foregroundColor(accent)
            detailRow(
                icon: "play.rectangle.fill",
                title: "حلقات أنمي شاهدتها",
                value: "\(summary.animeEpisodes)")
            detailRow(
                icon: "film.fill",
                title: "أفلام شاهدتها",
                value: "\(summary.movieWatches)")
            detailRow(
                icon: "calendar",
                title: "أيام تابعت فيها",
                value: "\(summary.activeDays)")
            detailRow(
                icon: "bolt.fill",
                title: "أطول سلسلة أيام متتالية تابعت فيها",
                value: "\(summary.longestStreakInMonth)")
            if let topGenre = summary.topGenre {
                detailRow(icon: "theatermasks.fill",
                          title: "أكثر نوع تابعته", value: topGenre)
            }
            if !summary.startedTitles.isEmpty {
                detailRow(
                    icon: "play.circle.fill",
                    title: "أنميات بدأتها هذا الشهر",
                    value: summary.startedTitles.joined(separator: "، "))
            }
            if !summary.completedTitles.isEmpty {
                detailRow(
                    icon: "checkmark.seal.fill",
                    title: "أنميات أكملتها هذا الشهر",
                    value: summary.completedTitles.joined(separator: "، "))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(18)
    }

    private func detailRow(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundColor(accent)
                .frame(width: 26)
            Text(title)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Text(value)
                .font(.subheadline.bold())
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var shareSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let shareImageURL {
                ShareLink(item: shareImageURL) {
                    Label("شارك الملخص كصورة", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(accent)
                        .foregroundColor(.white)
                        .cornerRadius(14)
                }
            }
            ShareLink(item: summary.shareText) {
                Label("شارك الملخص كنص", systemImage: "text.alignright")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .tint(accent)
        }
    }

    /// Renders the card to a PNG in the temporary directory for
    /// ShareLink. Failure just hides the image button; text share
    /// always remains.
    @MainActor
    private func renderShareImage() {
        let card = MonthlySummaryCard(summary: summary, accent: accent)
            .frame(width: 640)
            .environment(\.layoutDirection, .rightToLeft)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2
        guard let image = renderer.uiImage,
              let data = image.pngData() else {
            shareImageURL = nil
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("anitr-monthly-summary.png")
        do {
            try data.write(to: url, options: .atomic)
            shareImageURL = url
        } catch {
            shareImageURL = nil
        }
    }
}

// MARK: - Compact home card

/// Current-month snapshot on Home, linking to the full screen.
struct MonthlySummaryHomeCard: View {
    @EnvironmentObject private var store: Store

    private var summary: MonthlySummaryData {
        let calendar = Calendar.current
        let components = calendar.dateComponents([.year, .month], from: Date())
        let start = calendar.date(from: components) ?? Date()
        return MonthlySummaryData.compute(store: store, monthStart: start)
    }

    var body: some View {
        NavigationLink {
            MonthlySummaryView()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "calendar.badge.checkmark")
                    .font(.title2)
                    .foregroundColor(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("وش تابعت هذا الشهر")
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text("\(summary.animeEpisodes) حلقة أنمي • \(summary.movieWatches) فيلم • \(summary.hoursText) مشاهدة")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.left")
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
            }
            .padding(16)
            .background(Color.accentColor.opacity(0.10))
            .cornerRadius(18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
