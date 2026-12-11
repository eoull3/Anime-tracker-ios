import SwiftUI

// MARK: - Anitr Wrapped (Anitr 2.9)
//
// Yearly summary card: episodes, hours split anime/films,
// podium of most-watched anime and film (same podium as the
// monthly summary), top genres, longest streak. Historical
// imports are excluded and that is stated on screen, so a
// library import never inflates the year. Share as image/text.

struct WrappedData {
    let year: Int
    let animeEpisodes: Int
    let movieWatches: Int
    let animeMinutes: Int
    let movieMinutes: Int
    let unknownRuntimeCount: Int
    let topAnime: [MonthlyTopWork]
    let topMovies: [MonthlyTopWork]
    let topGenres: [(name: String, count: Int)]
    let activeDays: Int
    let longestStreak: Int
    let completedCount: Int

    var totalMinutes: Int { animeMinutes + movieMinutes }

    var shareText: String {
        var lines: [String] = []
        lines.append("Anitr Wrapped \(year) 🎉")
        lines.append("حلقات أنمي شاهدتها: \(animeEpisodes)")
        lines.append("أفلام شاهدتها: \(movieWatches)")
        lines.append("مجموع ساعات المشاهدة: \(MonthlySummaryData.formatMinutes(totalMinutes)) (أنمي \(MonthlySummaryData.formatMinutes(animeMinutes)) + أفلام \(MonthlySummaryData.formatMinutes(movieMinutes)))")
        if unknownRuntimeCount > 0 {
            lines.append("حلقات بلا مدة معروفة ما انحسبت في الساعات: \(unknownRuntimeCount)")
        }
        lines.append("أيام تابعت فيها: \(activeDays)، وأطول سلسلة: \(longestStreak) يوم")
        if let top = topAnime.first {
            lines.append("أكثر أنمي تابعته: \(top.title) — \(top.detailText)")
        }
        if let top = topMovies.first {
            lines.append("أكثر فيلم شاهدته: \(top.title) — \(top.detailText)")
        }
        if !topGenres.isEmpty {
            lines.append("أكثر الأنواع: " + topGenres.map(\.name).joined(separator: "، "))
        }
        return lines.joined(separator: "\n")
    }

    @MainActor
    static func compute(store: Store, year: Int) -> WrappedData {
        let calendar = Calendar.current
        let entriesById = Dictionary(
            store.entries.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let events = store.watchEvents.filter { event in
            event.isHistorical != true
                && calendar.component(.year, from: event.date) == year
        }

        struct Tally {
            var count = 0
            var knownMinutes = 0
            var unknownRuntime = 0
        }
        var tallies: [UUID: Tally] = [:]
        var genreCounts: [String: Int] = [:]
        var days = Set<Date>()
        for event in events {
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
        var unknown = 0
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
            unknown += tally.unknownRuntime
            if entry.isMovie {
                movieWatches += tally.count
                movieMinutes += tally.knownMinutes
                movieWorks.append(work)
            } else {
                animeEpisodes += tally.count
                animeMinutes += tally.knownMinutes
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

        let completed = store.entries.filter { entry in
            entry.isFinished && entry.totalEpisodes > 0 && events.contains {
                $0.entryId == entry.id && $0.episode == entry.totalEpisodes
            }
        }.count

        let genres = genreCounts
            .map { (name: $0.key, count: $0.value) }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.name < $1.name
            }

        return WrappedData(
            year: year,
            animeEpisodes: animeEpisodes,
            movieWatches: movieWatches,
            animeMinutes: animeMinutes,
            movieMinutes: movieMinutes,
            unknownRuntimeCount: unknown,
            topAnime: Array(animeWorks.sorted(by: podiumOrder).prefix(3)),
            topMovies: Array(movieWorks.sorted(by: podiumOrder).prefix(3)),
            topGenres: Array(genres.prefix(5)),
            activeDays: days.count,
            longestStreak: longest,
            completedCount: completed)
    }
}

struct WrappedView: View {
    @EnvironmentObject private var store: Store
    @State private var year: Int = Calendar.current.component(.year, from: Date())
    @State private var shareImage: Image?

    private var years: [Int] {
        let current = Calendar.current.component(.year, from: Date())
        let eventYears = Set(
            store.watchEvents
                .filter { $0.isHistorical != true }
                .map { Calendar.current.component(.year, from: $0.date) })
        return Array(Set(eventYears + [current])).sorted(by: >)
    }

    var body: some View {
        let data = WrappedData.compute(store: store, year: year)
        let accent = Color(hex: store.accentColorHex) ?? Color.accentColor
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Picker("السنة", selection: $year) {
                    ForEach(years, id: \.self) { value in
                        Text(String(value)).tag(value)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: year) { _ in shareImage = nil }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Anitr Wrapped \(year)")
                        .font(.largeTitle.bold())
                    Text("سنتك مع الأنمي في بطاقة وحدة. الأحداث التاريخية المستوردة مستبعدة، فالأرقام من مشاهداتك الفعلية المسجلة فقط.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if data.animeEpisodes + data.movieWatches == 0 {
                    Text("ما فيه مشاهدات مسجلة في \(year) للحين. شاهد حلقة وبتبدأ بطاقتك تتكوّن.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    statsGrid(data)
                    if !data.topAnime.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("أكثر أنميات تابعتها")
                                .font(.headline)
                            MonthlyPodiumView(works: data.topAnime, accent: accent)
                        }
                    }
                    if !data.topMovies.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("أكثر أفلام شاهدتها")
                                .font(.headline)
                            MonthlyPodiumView(works: data.topMovies, accent: accent)
                        }
                    }
                    if !data.topGenres.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("أكثر الأنواع")
                                .font(.headline)
                            ForEach(data.topGenres, id: \.name) { genre in
                                HStack {
                                    Text(genre.name)
                                    Spacer()
                                    Text("\(genre.count) حلقة")
                                        .foregroundColor(.secondary)
                                }
                                .font(.subheadline)
                            }
                        }
                    }
                }

                VStack(spacing: 12) {
                    if let shareImage {
                        ShareLink(
                            item: shareImage,
                            preview: SharePreview(
                                "Anitr Wrapped \(year)", image: shareImage)
                        ) {
                            Label("مشاركة البطاقة كصورة", systemImage: "photo")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(accent)
                                .foregroundColor(.white)
                                .cornerRadius(14)
                        }
                    } else {
                        Button {
                            shareImage = renderCard(data: data, accent: accent)
                        } label: {
                            Label("تجهيز بطاقة المشاركة", systemImage: "photo.badge.plus")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(accent)
                                .foregroundColor(.white)
                                .cornerRadius(14)
                        }
                        .buttonStyle(.plain)
                    }
                    ShareLink(item: data.shareText) {
                        Label("مشاركة كنص", systemImage: "text.quote")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.secondary.opacity(0.14))
                            .cornerRadius(14)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("بطاقة السنة")
    }

    private func statsGrid(_ data: WrappedData) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12)
        ]
        return LazyVGrid(columns: columns, spacing: 12) {
            statCard(title: "حلقات أنمي", value: "\(data.animeEpisodes)", icon: "play.rectangle.fill")
            statCard(title: "أفلام", value: "\(data.movieWatches)", icon: "film.fill")
            statCard(
                title: "مجموع المشاهدة",
                value: MonthlySummaryData.formatMinutes(data.totalMinutes),
                icon: "clock.fill")
            statCard(
                title: "أنمي + أفلام",
                value: "\(MonthlySummaryData.formatMinutes(data.animeMinutes)) + \(MonthlySummaryData.formatMinutes(data.movieMinutes))",
                icon: "hourglass")
            statCard(title: "أيام تابعت فيها", value: "\(data.activeDays)", icon: "calendar")
            statCard(title: "أطول سلسلة", value: "\(data.longestStreak) يوم", icon: "flame.fill")
            statCard(title: "أكملتها هالسنة", value: "\(data.completedCount)", icon: "checkmark.seal.fill")
            statCard(
                title: "بلا مدة معروفة",
                value: "\(data.unknownRuntimeCount) حلقة",
                icon: "questionmark.circle")
        }
    }

    private func statCard(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.caption.bold())
                .foregroundColor(.secondary)
            Text(value)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(16)
    }

    @MainActor
    private func renderCard(data: WrappedData, accent: Color) -> Image? {
        let card = WrappedShareCard(data: data, accent: accent)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        guard let uiImage = renderer.uiImage else { return nil }
        return Image(uiImage: uiImage)
    }
}

private struct WrappedShareCard: View {
    let data: WrappedData
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Anitr Wrapped \(data.year)")
                .font(.largeTitle.bold())
                .foregroundColor(.white)
            Text("\(data.animeEpisodes) حلقة أنمي • \(data.movieWatches) فيلم")
                .font(.title3.bold())
                .foregroundColor(.white.opacity(0.95))
            Text("مجموع المشاهدة: \(MonthlySummaryData.formatMinutes(data.totalMinutes))")
                .font(.headline)
                .foregroundColor(.white.opacity(0.9))
            Text("أنمي \(MonthlySummaryData.formatMinutes(data.animeMinutes)) + أفلام \(MonthlySummaryData.formatMinutes(data.movieMinutes))")
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.85))
            if !data.topAnime.isEmpty {
                Text("أكثر أنميات تابعتها")
                    .font(.headline.bold())
                    .foregroundColor(.white)
                MonthlyPodiumView(works: data.topAnime, accent: .white, loadPosters: false)
            }
            if let top = data.topMovies.first {
                Text("أكثر فيلم: \(top.title)")
                    .font(.headline)
                    .foregroundColor(.white.opacity(0.95))
            }
            Text("أطول سلسلة: \(data.longestStreak) يوم • أيام نشطة: \(data.activeDays)")
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.85))
            Spacer()
            Text("Anitr")
                .font(.headline.bold())
                .foregroundColor(.white.opacity(0.85))
        }
        .padding(30)
        .frame(width: 440, height: 640, alignment: .topLeading)
        .background(
            LinearGradient(
                colors: [accent, accent.opacity(0.5)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing))
        .environment(\.layoutDirection, .rightToLeft)
    }
}
