import SwiftUI

// MARK: - Period

private enum StatsPeriod: String, CaseIterable, Identifiable {
    case month = "شهري"
    case year = "سنوي"

    var id: String { rawValue }

    var calendarComponent: Calendar.Component {
        switch self {
        case .month: return .month
        case .year: return .year
        }
    }

    var title: String {
        switch self {
        case .month: return "هذا الشهر"
        case .year: return "هذه السنة"
        }
    }
}

private struct StatsGenreCount: Identifiable {
    let name: String
    let count: Int

    var id: String { name }
}

// MARK: - Achievement

private struct StatsAchievement: Identifiable {
    let id: String
    let title: String
    let detail: String
    let systemImage: String
    let isUnlocked: Bool
    let progressText: String
}

// MARK: - Stats

struct StatsView: View {
    @EnvironmentObject private var store: Store
    @State private var period: StatsPeriod = .month
    @State private var calendarMonth = Date()
    @State private var selectedCalendarDay = Calendar.current.startOfDay(for: Date())
    @AppStorage("nexep.weeklyEpisodeGoal") private var weeklyGoal = 10

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    // MARK: Derived data

    private var entriesById: [UUID: AnimeEntry] {
        Dictionary(store.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Activity events only: historical imports are excluded so a
    /// first sync does not inflate this period or the streak.
    private var activityEvents: [WatchEvent] {
        store.watchEvents.filter { $0.isHistorical != true }
    }

    private var periodEvents: [WatchEvent] {
        let calendar = Calendar.current
        let now = Date()
        return activityEvents.filter {
            calendar.isDate($0.date, equalTo: now, toGranularity: period.calendarComponent)
        }
    }

    /// Known runtime only — no silent 24-minute assumption.
    private func minutes(for event: WatchEvent) -> Int? {
        if let duration = event.durationMinutes, duration > 0 {
            return duration
        }
        if let runtime = entriesById[event.entryId]?.episodeRuntimeMinutes, runtime > 0 {
            return runtime
        }
        return nil
    }

    private var periodMinutes: Int {
        periodEvents.reduce(0) { $0 + (minutes(for: $1) ?? 0) }
    }

    private var periodUnknownRuntimeCount: Int {
        periodEvents.filter { minutes(for: $0) == nil }.count
    }

    private var periodHoursText: String {
        if periodMinutes < 60 {
            return "\(periodMinutes) دقيقة"
        }
        let hours = Double(periodMinutes) / 60
        if hours.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(hours)) ساعة"
        }
        return "\(String(format: "%.1f", hours)) ساعة"
    }

    /// Most-watched genres in the selected period, counting each
    /// genre once per watched episode.
    private var topGenres: [StatsGenreCount] {
        var counts: [String: Int] = [:]
        for event in periodEvents {
            guard let entry = entriesById[event.entryId] else { continue }
            for genre in Set(entry.genres) where !genre.isEmpty {
                counts[genre, default: 0] += 1
            }
        }
        let sorted = counts
            .map { StatsGenreCount(name: $0.key, count: $0.value) }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        return Array(sorted.prefix(5))
    }

    private var completedCount: Int {
        store.entries.filter { $0.status == .completed || $0.isFinished }.count
    }

    private var favoritesCount: Int {
        store.entries.filter { $0.favorite }.count
    }

    // MARK: Streaks (all-time)

    private var watchedDays: Set<Date> {
        let calendar = Calendar.current
        return Set(activityEvents.map { calendar.startOfDay(for: $0.date) })
    }

    private var currentStreak: Int {
        let calendar = Calendar.current
        let days = watchedDays
        var day = calendar.startOfDay(for: Date())
        // A streak is still alive if the last watch was yesterday.
        if !days.contains(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day),
                  days.contains(yesterday) else {
                return 0
            }
            day = yesterday
        }
        var streak = 0
        while days.contains(day) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return streak
    }

    private var longestStreak: Int {
        let calendar = Calendar.current
        var longest = 0
        var running = 0
        var previousDay: Date?
        for day in watchedDays.sorted() {
            if let previousDay,
               let next = calendar.date(byAdding: .day, value: 1, to: previousDay),
               next == day {
                running += 1
            } else {
                running = 1
            }
            longest = max(longest, running)
            previousDay = day
        }
        return longest
    }

    private var maxEpisodesInOneDay: Int {
        let calendar = Calendar.current
        var counts: [Date: Int] = [:]
        for event in activityEvents {
            counts[calendar.startOfDay(for: event.date), default: 0] += 1
        }
        return counts.values.max() ?? 0
    }

    private var achievements: [StatsAchievement] {
        let total = activityEvents.count
        return [
            StatsAchievement(
                id: "first-episode",
                title: "أول حلقة",
                detail: "سجّل مشاهدة أول حلقة لك.",
                systemImage: "play.circle.fill",
                isUnlocked: total >= 1,
                progressText: "\(min(total, 1)) / 1"
            ),
            StatsAchievement(
                id: "marathon",
                title: "ماراثون",
                detail: "شاهد 10 حلقات في يوم واحد.",
                systemImage: "flame.fill",
                isUnlocked: maxEpisodesInOneDay >= 10,
                progressText: "\(min(maxEpisodesInOneDay, 10)) / 10"
            ),
            StatsAchievement(
                id: "hundred-episodes",
                title: "مئة حلقة",
                detail: "شاهد 100 حلقة إجمالًا.",
                systemImage: "trophy.fill",
                isUnlocked: total >= 100,
                progressText: "\(min(total, 100)) / 100"
            ),
            StatsAchievement(
                id: "week-streak",
                title: "أسبوع متواصل",
                detail: "شاهد حلقة كل يوم لمدة 7 أيام متتالية.",
                systemImage: "calendar.badge.checkmark",
                isUnlocked: longestStreak >= 7,
                progressText: "\(min(longestStreak, 7)) / 7"
            ),
            StatsAchievement(
                id: "finish-anime",
                title: "إكمال أنمي",
                detail: "أنهِ مشاهدة أنمي كامل.",
                systemImage: "checkmark.seal.fill",
                isUnlocked: completedCount >= 1,
                progressText: "\(min(completedCount, 1)) / 1"
            ),
            StatsAchievement(
                id: "ten-favorites",
                title: "عاشق الأنمي",
                detail: "أضف 10 أنميات إلى المفضلة.",
                systemImage: "heart.fill",
                isUnlocked: favoritesCount >= 10,
                progressText: "\(min(favoritesCount, 10)) / 10"
            )
        ]
    }

    private var recentEvents: [WatchEvent] {
        Array(activityEvents.sorted { $0.date > $1.date }.prefix(10))
    }

    // MARK: Body

    var body: some View {
        ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    MonthlySummaryHomeCard()
                    weeklyChallengeSection
                    recordsSection
                    tasteFingerprintSection
                    if store.watchEvents.isEmpty {
                        emptyState
                    } else {
                        periodSection
                        dailyActivitySection
                        watchCalendarSection
                        streakSection
                    }
                    achievementsSection
                    if !recentEvents.isEmpty {
                        recentSection
                    }
                }
                .padding()
            }
            .nexepBackground()
            .navigationTitle("إحصائيات")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink {
                        WrappedView()
                    } label: {
                        Label("بطاقة السنة", systemImage: "party.popper.fill")
                    }
                }
            }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "chart.bar.fill")
                .font(.system(size: 52))
                .foregroundColor(Color.accentColor)
            Text("ما عندك سجل مشاهدة للحين")
                .font(.title3.bold())
                .multilineTextAlignment(.center)
            Text("سجّل أول حلقة تشاهدها، وبتبدأ إحصائياتك وسلسلة أيامك وإنجازاتك تظهر هنا.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .background(Color.secondary.opacity(0.12))
        .cornerRadius(18)
    }

    // MARK: - Period stats

    private var periodSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("الفترة", selection: $period) {
                ForEach(StatsPeriod.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)

            Text(period.title)
                .font(.title3.bold())

            LazyVGrid(columns: columns, spacing: 12) {
                statCard(
                    title: "حلقات شاهدتها",
                    value: "\(periodEvents.count)",
                    systemImage: "play.rectangle.fill"
                )
                statCard(
                    title: periodUnknownRuntimeCount > 0
                        ? "ساعات معروفة المدة (و\(periodUnknownRuntimeCount) حلقة بلا مدة)"
                        : "ساعات المشاهدة",
                    value: periodHoursText,
                    systemImage: "clock.fill"
                )
                statCard(
                    title: "أنميات مكتملة (إجمالًا)",
                    value: "\(completedCount)",
                    systemImage: "checkmark.circle.fill"
                )
                statCard(
                    title: "في المفضلة (إجمالًا)",
                    value: "\(favoritesCount)",
                    systemImage: "heart.fill"
                )
            }

            Text("الحلقات المستوردة تاريخيًا ما تنحسب في نشاط الفترة ولا السلسلة، والساعات تنحسب من مدة الحلقة المعروفة فقط بدون افتراض ٢٤ دقيقة.")
                .font(.caption)
                .foregroundColor(.secondary)

            genresCard
        }
    }

    private func statCard(title: String, value: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundColor(Color.accentColor)
            Text(value)
                .font(.title2.bold())
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.secondary.opacity(0.12))
        .cornerRadius(16)
    }

    private var genresCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("أكثر الأنواع مشاهدة", systemImage: "theatermasks.fill")
                .font(.headline)
                .foregroundColor(Color.accentColor)

            if topGenres.isEmpty {
                Text("لا توجد أنواع مسجلة لحلقات هذه الفترة.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                let maxCount = topGenres.map { $0.count }.max() ?? 1
                ForEach(topGenres) { genre in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(genre.name)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(genre.count) حلقة")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        ProgressView(value: Double(genre.count) / Double(maxCount))
                            .tint(Color.accentColor)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.secondary.opacity(0.12))
        .cornerRadius(16)
    }

    // MARK: - Daily activity (Nexep 3.9)

    private struct DayActivity: Identifiable {
        let day: Date
        let count: Int
        var id: Date { day }
    }

    private var last14Days: [DayActivity] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var counts: [Date: Int] = [:]
        for event in activityEvents {
            counts[calendar.startOfDay(for: event.date), default: 0] += 1
        }
        return (0..<14).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today)
            else { return nil }
            return DayActivity(day: day, count: counts[day] ?? 0)
        }
    }

    private var dailyActivitySection: some View {
        let days = last14Days
        let maxCount = max(1, days.map(\.count).max() ?? 1)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("نشاطك اليومي", systemImage: "chart.bar.fill")
                    .font(.headline)
                    .foregroundColor(Color.accentColor)
                Spacer()
                Text("آخر ١٤ يوم")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(days) { item in
                    VStack(spacing: 5) {
                        Text(item.count > 0 ? "\(item.count)" : "")
                            .font(.caption2.bold())
                            .foregroundColor(Color.accentColor)
                            .frame(height: 14)
                        RoundedRectangle(cornerRadius: 5)
                            .fill(item.count > 0
                                  ? Color.accentColor
                                  : Color.secondary.opacity(0.18))
                            .frame(height: max(6, 84 * CGFloat(item.count) / CGFloat(maxCount)))
                        Text(Self.dayLetterFormatter.string(from: item.day))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(
                        "\(Self.dateFormatter.string(from: item.day)): \(item.count) حلقة")
                }
            }
            .frame(height: 124, alignment: .bottom)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.12), Color.secondary.opacity(0.08)],
                startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18))
    }

    private static let dayLetterFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateFormat = "EEEEE"
        return formatter
    }()

    // MARK: - Watch calendar (Nexep 4.3)

    private var calendarEventsByDay: [Date: [WatchEvent]] {
        Dictionary(grouping: activityEvents) {
            Calendar.current.startOfDay(for: $0.date)
        }
    }

    private var displayedMonthStart: Date {
        let calendar = Calendar.current
        let components = calendar.dateComponents([.year, .month], from: calendarMonth)
        return calendar.date(from: components) ?? calendar.startOfDay(for: calendarMonth)
    }

    private var calendarCells: [Date?] {
        let calendar = Calendar.current
        let monthStart = displayedMonthStart
        guard let dayRange = calendar.range(of: .day, in: .month, for: monthStart)
        else { return [] }
        let firstWeekday = calendar.component(.weekday, from: monthStart)
        let leadingBlanks = (firstWeekday - calendar.firstWeekday + 7) % 7
        var cells: [Date?] = Array(repeating: nil, count: leadingBlanks)
        for day in dayRange {
            if let date = calendar.date(byAdding: .day, value: day - 1, to: monthStart) {
                cells.append(date)
            }
        }
        return cells
    }

    private var weekdaySymbols: [String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        let symbols = formatter.veryShortWeekdaySymbols ?? []
        guard symbols.count == 7 else { return symbols }
        let start = Calendar.current.firstWeekday - 1
        return Array(symbols[start...] + symbols[..<start])
    }

    private var isDisplayedCurrentMonth: Bool {
        Calendar.current.isDate(displayedMonthStart, equalTo: Date(), toGranularity: .month)
    }

    private var displayedMonthEvents: [WatchEvent] {
        let calendar = Calendar.current
        return activityEvents.filter {
            calendar.isDate($0.date, equalTo: displayedMonthStart, toGranularity: .month)
        }
    }

    private var selectedDayEvents: [WatchEvent] {
        (calendarEventsByDay[selectedCalendarDay] ?? [])
            .sorted { $0.date > $1.date }
    }

    private func moveCalendarMonth(by value: Int) {
        let calendar = Calendar.current
        guard let newMonth = calendar.date(
            byAdding: .month, value: value, to: displayedMonthStart) else { return }
        calendarMonth = newMonth
        if calendar.isDate(newMonth, equalTo: Date(), toGranularity: .month) {
            selectedCalendarDay = calendar.startOfDay(for: Date())
        } else {
            selectedCalendarDay = newMonth
        }
    }

    private func calendarCellBackground(count: Int) -> Color {
        switch count {
        case 0: return Color.secondary.opacity(0.08)
        case 1: return Color.accentColor.opacity(0.25)
        case 2: return Color.accentColor.opacity(0.42)
        case 3...4: return Color.accentColor.opacity(0.62)
        default: return Color.accentColor.opacity(0.88)
        }
    }

    private var watchCalendarSection: some View {
        let calendar = Calendar.current
        let eventsByDay = calendarEventsByDay
        let monthEvents = displayedMonthEvents
        let activeDays = Set(monthEvents.map { calendar.startOfDay(for: $0.date) }).count
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 6), count: 7)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("تقويم مشاهدتك", systemImage: "calendar")
                    .font(.headline)
                    .foregroundColor(Color.accentColor)
                Spacer()
                Button("السابق") { moveCalendarMonth(by: -1) }
                    .font(.caption.bold())
                Button("التالي") { moveCalendarMonth(by: 1) }
                    .font(.caption.bold())
                    .disabled(isDisplayedCurrentMonth)
            }

            HStack(alignment: .firstTextBaseline) {
                Text(Self.monthYearFormatter.string(from: displayedMonthStart))
                    .font(.title3.bold())
                Spacer()
                Text("\(monthEvents.count) حلقة في \(activeDays) يوم")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.caption2.bold())
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                }
                ForEach(Array(calendarCells.enumerated()), id: \.offset) { _, cell in
                    if let day = cell {
                        let count = eventsByDay[day]?.count ?? 0
                        let isSelected = calendar.isDate(day, inSameDayAs: selectedCalendarDay)
                        let isToday = calendar.isDateInToday(day)
                        Button {
                            selectedCalendarDay = day
                        } label: {
                            VStack(spacing: 1) {
                                Text("\(calendar.component(.day, from: day))")
                                    .font(.subheadline.weight(count > 0 ? .bold : .regular))
                                Text(count > 0 ? "\(count)" : " ")
                                    .font(.caption2.bold())
                            }
                            .foregroundColor(count >= 3 ? .white : .primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(
                                calendarCellBackground(count: count),
                                in: RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(
                                        isSelected ? Color.primary
                                            : (isToday ? Color.accentColor : Color.clear),
                                        lineWidth: isSelected ? 2 : 1.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            "\(Self.dateFormatter.string(from: day)): \(count) حلقة")
                    } else {
                        Color.clear.frame(height: 46)
                    }
                }
            }

            HStack(spacing: 5) {
                Text("أقل")
                ForEach([0, 1, 2, 4, 6], id: \.self) { count in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(calendarCellBackground(count: count))
                        .frame(width: 14, height: 14)
                }
                Text("أكثر")
                Spacer()
                Text("اضغط أي يوم لعرض حلقاته")
            }
            .font(.caption2)
            .foregroundColor(.secondary)

            Divider()

            Text("\(Self.dateFormatter.string(from: selectedCalendarDay)) — \(selectedDayEvents.count) حلقة")
                .font(.subheadline.bold())

            if selectedDayEvents.isEmpty {
                Text("ما شاهدت شي بهذا اليوم.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                VStack(spacing: 10) {
                    ForEach(selectedDayEvents) { event in
                        recentRow(event)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.12), Color.secondary.opacity(0.08)],
                startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18))
    }

    private static let monthYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateFormat = "MMMM yyyy"
        return formatter
    }()

    // MARK: - Taste fingerprint (Nexep 4.4)
    //
    // «بصمة ذوقك»: an all-time profile built only from the user's
    // own list — genre affinity weighted by episodes watched,
    // rating and favourites; rating generosity; completion vs
    // dropping; and the time of day they actually watch (real
    // activity events only, historical imports excluded). The
    // personality title is derived from that evidence and the
    // card shows the numbers behind it, so it never claims more
    // than the data supports.

    private struct TasteBar: Identifiable {
        let label: String
        let fraction: Double
        let detail: String
        var id: String { label }
    }

    private var tasteEntries: [AnimeEntry] {
        store.visibleEntries.filter {
            $0.watchedEpisodes > 0 || $0.rating > 0 || $0.favorite
        }
    }

    /// Weighted genre affinity, strongest first (top 5) with each
    /// genre's share of the total weight.
    private var tasteGenres: [TasteBar] {
        var weights: [String: Double] = [:]
        for entry in tasteEntries {
            var weight = 1.0 + Double(min(entry.watchedEpisodes, 24)) / 12.0
            if entry.rating >= 8 { weight += 2 }
            else if entry.rating >= 6 { weight += 1 }
            if entry.favorite { weight += 2 }
            for genre in Set(entry.genres) where !genre.isEmpty {
                weights[genre, default: 0] += weight
            }
        }
        let total = weights.values.reduce(0, +)
        guard total > 0 else { return [] }
        return weights
            .sorted {
                if $0.value != $1.value { return $0.value > $1.value }
                return $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending
            }
            .prefix(5)
            .map { TasteBar(
                label: $0.key,
                fraction: $0.value / total,
                detail: "\(Int(($0.value / total * 100).rounded()))٪") }
    }

    private var tasteRatedEntries: [AnimeEntry] {
        store.visibleEntries.filter { $0.rating > 0 }
    }

    private var tasteAverageRating: Double? {
        guard !tasteRatedEntries.isEmpty else { return nil }
        return tasteRatedEntries.reduce(0) { $0 + $1.rating }
            / Double(tasteRatedEntries.count)
    }

    private var tasteRatingBars: [TasteBar] {
        let rated = tasteRatedEntries
        guard !rated.isEmpty else { return [] }
        let buckets: [(String, (Double) -> Bool)] = [
            ("تحفة (٩–١٠)", { $0 >= 9 }),
            ("عجبني (٧–٨.٩)", { $0 >= 7 && $0 < 9 }),
            ("عادي (٥–٦.٩)", { $0 >= 5 && $0 < 7 }),
            ("ما عجبني (أقل من ٥)", { $0 < 5 })
        ]
        return buckets.map { label, matches in
            let count = rated.filter { matches($0.rating) }.count
            return TasteBar(
                label: label,
                fraction: Double(count) / Double(rated.count),
                detail: "\(count)")
        }
    }

    /// Share of real watch events per part of the day.
    private var tasteDayPartBars: [TasteBar] {
        let events = activityEvents
        guard events.count >= 5 else { return [] }
        let calendar = Calendar.current
        func part(forHour hour: Int) -> Int {
            switch hour {
            case 4..<8: return 0
            case 8..<12: return 1
            case 12..<17: return 2
            case 17..<22: return 3
            default: return 4
            }
        }
        var counts = [0, 0, 0, 0, 0]
        for event in events {
            counts[part(forHour: calendar.component(.hour, from: event.date))] += 1
        }
        let labels = ["الفجر", "الصباح", "العصر", "المساء", "الليل"]
        return zip(labels, counts).map { label, count in
            TasteBar(
                label: label,
                fraction: Double(count) / Double(events.count),
                detail: "\(Int((Double(count) / Double(events.count) * 100).rounded()))٪")
        }
    }

    private var tasteCompletion: (completed: Int, dropped: Int, watching: Int) {
        let visible = store.visibleEntries
        return (
            visible.filter { $0.status == .completed || $0.isFinished }.count,
            visible.filter { $0.status == .dropped }.count,
            visible.filter { $0.status == .watching }.count)
    }

    private func tasteGenreTitle(_ genre: String) -> String {
        let key = genre.lowercased()
        if key.contains("action") || genre.contains("أكشن") || genre.contains("حركة") {
            return "عاشق الحماس"
        }
        if key.contains("comedy") || genre.contains("كوميد") {
            return "صيّاد الضحك"
        }
        if key.contains("drama") || genre.contains("دراما") {
            return "قلب درامي"
        }
        if key.contains("romance") || genre.contains("رومانس") {
            return "رومانسي الهوى"
        }
        if key.contains("horror") || key.contains("thriller")
            || genre.contains("رعب") || genre.contains("إثارة") {
            return "عاشق التوتر"
        }
        if key.contains("sci-fi") || key.contains("fantasy")
            || genre.contains("خيال") {
            return "رحّالة العوالم"
        }
        if key.contains("slice") || genre.contains("شريحة") {
            return "محب الهدوء"
        }
        if key.contains("sports") || genre.contains("رياض") {
            return "روح رياضية"
        }
        if key.contains("mystery") || key.contains("psychological")
            || genre.contains("غموض") || genre.contains("نفسي") {
            return "محلّل الغموض"
        }
        return "ذوقه \(genre)"
    }

    /// Personality title + the evidence sentence behind it.
    private var tastePersonality: (title: String, evidence: String) {
        let genres = tasteGenres
        let base = genres.first.map { tasteGenreTitle($0.label) } ?? "ذوقك يتشكّل"
        var traits: [String] = []

        let dayParts = tasteDayPartBars
        if let night = dayParts.last, night.fraction >= 0.4 {
            traits.append("ساهر ليل (\(night.detail) من مشاهدتك بالليل)")
        }
        let activeDays = watchedDays.count
        if activeDays >= 3 {
            let perDay = Double(activityEvents.count) / Double(activeDays)
            if perDay >= 5 {
                traits.append("ماراثوني (\(String(format: "%.1f", perDay)) حلقة باليوم النشط)")
            }
        }
        let completion = tasteCompletion
        let decided = completion.completed + completion.dropped
        if decided >= 3 {
            let rate = Double(completion.completed) / Double(decided)
            if rate >= 0.75 {
                traits.append("يُنهي ما يبدأه (\(Int((rate * 100).rounded()))٪ إكمال)")
            } else if rate <= 0.4 {
                traits.append("صعب الإرضاء (يترك أكثر مما يُكمل)")
            }
        }
        if let average = tasteAverageRating, tasteRatedEntries.count >= 3 {
            if average >= 8 {
                traits.append("كريم بالتقييم (متوسطك \(String(format: "%.1f", average)))")
            } else if average <= 5.5 {
                traits.append("ناقد صارم (متوسطك \(String(format: "%.1f", average)))")
            }
        }
        let distinctGenres = Set(tasteEntries.flatMap(\.genres)).count
        if distinctGenres >= 8 {
            traits.append("مستكشف (\(distinctGenres) أنواع مختلفة)")
        }

        if genres.isEmpty && traits.isEmpty {
            return (base,
                    "قيّم أعمالك وعلّم مفضلاتك وشاهد حلقات، وبنرسم بصمة ذوقك من بياناتك الحقيقية.")
        }
        var evidence = ""
        if let top = genres.first {
            evidence = "أقوى نوع عندك \(top.label) (\(top.detail) من بصمتك)"
        }
        if !traits.isEmpty {
            evidence += (evidence.isEmpty ? "" : "، و") + traits.joined(separator: "، و")
        }
        evidence += "."
        return (base, evidence)
    }

    private var tasteShareText: String {
        let personality = tastePersonality
        var lines = ["بصمة ذوقي في Nexep: \(personality.title)", personality.evidence]
        if !tasteGenres.isEmpty {
            lines.append("أقوى أنواعي: "
                + tasteGenres.map { "\($0.label) \($0.detail)" }.joined(separator: "، "))
        }
        return lines.joined(separator: "\n")
    }

    private func tasteBarRow(_ bar: TasteBar) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(bar.label)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(bar.detail)
                    .font(.caption.bold())
                    .foregroundColor(Color.accentColor)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.16))
                    Capsule().fill(Color.accentColor)
                        .frame(width: max(6, geometry.size.width * CGFloat(bar.fraction)))
                }
            }
            .frame(height: 8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(bar.label): \(bar.detail)")
    }

    private var tasteFingerprintSection: some View {
        let personality = tastePersonality
        let completion = tasteCompletion
        let decidedTotal = completion.completed + completion.dropped + completion.watching
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("بصمة ذوقك", systemImage: "fingerprint")
                    .font(.headline)
                    .foregroundColor(Color.accentColor)
                Spacer()
                ShareLink(item: tasteShareText) {
                    Label("شاركها", systemImage: "square.and.arrow.up")
                        .font(.caption.bold())
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(personality.title)
                    .font(.title2.bold())
                Text(personality.evidence)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !tasteGenres.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("أنواعك الأقوى")
                        .font(.subheadline.bold())
                    ForEach(tasteGenres) { tasteBarRow($0) }
                }
            }

            if !tasteDayPartBars.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("متى تشاهد؟")
                        .font(.subheadline.bold())
                    ForEach(tasteDayPartBars) { tasteBarRow($0) }
                }
            }

            if !tasteRatingBars.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("تقييماتك")
                            .font(.subheadline.bold())
                        Spacer()
                        if let average = tasteAverageRating {
                            Text("متوسطك \(String(format: "%.1f", average)) من \(tasteRatedEntries.count) عمل")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    ForEach(tasteRatingBars) { tasteBarRow($0) }
                }
            }

            if decidedTotal > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    Text("تُكمل ولا تترك؟")
                        .font(.subheadline.bold())
                    GeometryReader { geometry in
                        HStack(spacing: 2) {
                            if completion.completed > 0 {
                                Capsule().fill(Color.green)
                                    .frame(width: geometry.size.width
                                        * CGFloat(completion.completed) / CGFloat(decidedTotal))
                            }
                            if completion.watching > 0 {
                                Capsule().fill(Color.accentColor)
                                    .frame(width: geometry.size.width
                                        * CGFloat(completion.watching) / CGFloat(decidedTotal))
                            }
                            if completion.dropped > 0 {
                                Capsule().fill(Color.red.opacity(0.75))
                                    .frame(width: geometry.size.width
                                        * CGFloat(completion.dropped) / CGFloat(decidedTotal))
                            }
                        }
                    }
                    .frame(height: 10)
                    HStack(spacing: 14) {
                        Label("أكملت \(completion.completed)", systemImage: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Label("تتابع \(completion.watching)", systemImage: "play.circle.fill")
                            .foregroundColor(Color.accentColor)
                        Label("تركت \(completion.dropped)", systemImage: "xmark.circle.fill")
                            .foregroundColor(.red)
                    }
                    .font(.caption.bold())
                }
            }

            Text("البصمة من قائمتك وتقييماتك ومفضلاتك وسجل مشاهدتك الحقيقي فقط، وتتحدث كل ما شاهدت أو قيّمت.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.16), Color.secondary.opacity(0.08)],
                startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20))
    }

    // MARK: - Weekly challenge

    /// Episodes watched in the current calendar week, from the real
    /// watch log only (historical imports never count).
    private var weeklyChallenge: (watched: Int, activeDays: Int, daysLeft: Int, bestWeek: Int) {
        let calendar = Calendar.current
        let now = Date()
        let interval = calendar.dateInterval(of: .weekOfYear, for: now)
        let thisWeek = activityEvents.filter { interval?.contains($0.date) ?? false }
        let activeDays = Set(thisWeek.map { calendar.startOfDay(for: $0.date) }).count
        var daysLeft = 1
        if let interval {
            let today = calendar.startOfDay(for: now)
            let lastDay = calendar.startOfDay(for: interval.end.addingTimeInterval(-1))
            daysLeft = max(1, (calendar.dateComponents([.day], from: today, to: lastDay).day ?? 0) + 1)
        }
        var perWeek: [String: Int] = [:]
        for event in activityEvents {
            let parts = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: event.date)
            perWeek["\(parts.yearForWeekOfYear ?? 0)-\(parts.weekOfYear ?? 0)", default: 0] += 1
        }
        return (thisWeek.count, activeDays, daysLeft, perWeek.values.max() ?? 0)
    }

    private var weeklyChallengeSection: some View {
        let challenge = weeklyChallenge
        let goal = max(1, weeklyGoal)
        let fraction = min(1, Double(challenge.watched) / Double(goal))
        let remaining = max(0, goal - challenge.watched)
        let perDay = remaining == 0 ? 0
            : Int(ceil(Double(remaining) / Double(max(1, challenge.daysLeft))))
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("تحدي الأسبوع", systemImage: "target")
                    .font(.headline)
                    .foregroundColor(Color.accentColor)
                Spacer()
                if challenge.bestWeek > 0 {
                    Label("أفضل أسبوع: \(challenge.bestWeek)", systemImage: "crown.fill")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                }
            }

            HStack(spacing: 18) {
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.18), lineWidth: 10)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(
                            remaining == 0 ? Color.green : Color.accentColor,
                            style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 0.5), value: fraction)
                    VStack(spacing: 0) {
                        Text("\(challenge.watched)")
                            .font(.title.bold())
                        Text("من \(goal)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .frame(width: 104, height: 104)

                VStack(alignment: .leading, spacing: 8) {
                    if remaining == 0 {
                        Label("خلصت تحدي هالأسبوع", systemImage: "party.popper.fill")
                            .font(.subheadline.bold())
                            .foregroundColor(.green)
                        Text("كل حلقة زيادة هالأسبوع ترفع أفضل أسبوع عندك.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("باقي \(remaining) حلقة على هدفك")
                            .font(.subheadline.bold())
                        Label("\(perDay) باليوم خلال \(challenge.daysLeft) أيام وتخلصه",
                              systemImage: "calendar")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Label("نشط \(challenge.activeDays) من 7 أيام هالأسبوع",
                          systemImage: "flame.fill")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("هدفك الأسبوعي (حلقات)")
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
                HStack(spacing: 8) {
                    ForEach([5, 10, 15, 20, 30], id: \.self) { option in
                        Button {
                            weeklyGoal = option
                        } label: {
                            Text("\(option)")
                                .font(.subheadline.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(
                                    goal == option
                                        ? Color.accentColor
                                        : Color.secondary.opacity(0.14),
                                    in: Capsule())
                                .foregroundColor(goal == option ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("هدف \(option) حلقة بالأسبوع")
                        .accessibilityAddTraits(goal == option ? [.isSelected] : [])
                    }
                }
            }

            Text("ينحسب من سجل مشاهدتك الحقيقي هالأسبوع فقط، والمستورد تاريخيًا ما يدخل فيه.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.14), Color.secondary.opacity(0.08)],
                startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("تحدي الأسبوع: شاهدت \(challenge.watched) من \(goal) حلقة")
    }

    // MARK: - Records hall (Nexep 4.9)
    //
    // «قاعة أرقامك»: all-time personal records from the real watch
    // log only (historical imports excluded, same rule as the
    // streak and weekly challenge): biggest single day, the anime
    // with the most actually-watched episodes, best month, and
    // how long tracking has been running.

    private var biggestDay: (day: Date, count: Int)? {
        let calendar = Calendar.current
        var counts: [Date: Int] = [:]
        for event in activityEvents {
            counts[calendar.startOfDay(for: event.date), default: 0] += 1
        }
        guard let best = counts.max(by: {
            $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key
        }) else { return nil }
        return (best.key, best.value)
    }

    private var bestMonth: (month: Date, count: Int)? {
        let calendar = Calendar.current
        var counts: [Date: Int] = [:]
        for event in activityEvents {
            let parts = calendar.dateComponents([.year, .month], from: event.date)
            if let monthStart = calendar.date(from: parts) {
                counts[monthStart, default: 0] += 1
            }
        }
        guard let best = counts.max(by: {
            $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key
        }) else { return nil }
        return (best.key, best.value)
    }

    private var mostWatchedAnime: (entry: AnimeEntry, count: Int)? {
        var counts: [UUID: Int] = [:]
        for event in activityEvents {
            counts[event.entryId, default: 0] += 1
        }
        let ranked = counts
            .compactMap { id, count -> (entry: AnimeEntry, count: Int)? in
                guard let entry = entriesById[id] else { return nil }
                return (entry, count)
            }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.entry.title.localizedCaseInsensitiveCompare($1.entry.title)
                    == .orderedAscending
            }
        return ranked.first
    }

    private var trackingStart: (firstDay: Date, days: Int)? {
        guard let first = activityEvents.map(\.date).min() else { return nil }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: first)
        let today = calendar.startOfDay(for: Date())
        let days = (calendar.dateComponents([.day], from: start, to: today).day ?? 0) + 1
        return (start, max(1, days))
    }

    private var recordsShareText: String {
        var lines = ["قاعة أرقامي في Nexep"]
        if let top = mostWatchedAnime {
            lines.append("أكثر أنمي شاهدته فعليًا: \(top.entry.title) (\(top.count) حلقة)")
        }
        if let day = biggestDay {
            lines.append("أكبر يوم: \(day.count) حلقة في \(Self.dateFormatter.string(from: day.day))")
        }
        if let month = bestMonth {
            lines.append("أفضل شهر: \(Self.monthYearFormatter.string(from: month.month)) (\(month.count) حلقة)")
        }
        if let start = trackingStart {
            lines.append("أتتبع من \(start.days) يوم، ونشط في \(watchedDays.count) يوم")
        }
        return lines.joined(separator: "\n")
    }

    private var recordsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("قاعة أرقامك", systemImage: "medal.fill")
                    .font(.headline)
                    .foregroundColor(Color.accentColor)
                Spacer()
                if !activityEvents.isEmpty {
                    ShareLink(item: recordsShareText) {
                        Label("شاركها", systemImage: "square.and.arrow.up")
                            .font(.caption.bold())
                    }
                }
            }

            if activityEvents.isEmpty {
                Text("أرقامك القياسية بتظهر هنا بعد أول حلقة تسجلها: أكبر يوم، وأكثر أنمي تشاهده، وأفضل شهر.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                if let top = mostWatchedAnime {
                    HStack(spacing: 12) {
                        AsyncImage(url: top.entry.posterURL) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            default:
                                statsPosterPlaceholder
                            }
                        }
                        .frame(width: 52, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                        VStack(alignment: .leading, spacing: 4) {
                            Label("أكثر أنمي شاهدته فعليًا", systemImage: "crown.fill")
                                .font(.caption.bold())
                                .foregroundColor(Color.accentColor)
                            Text(top.entry.title)
                                .font(.headline)
                                .lineLimit(2)
                            Text("\(top.count) حلقة في سجل مشاهدتك الحقيقي")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(Color.secondary.opacity(0.10))
                    .cornerRadius(16)
                }

                LazyVGrid(columns: columns, spacing: 12) {
                    if let day = biggestDay {
                        statCard(
                            title: "أكبر يوم — \(Self.dateFormatter.string(from: day.day))",
                            value: "\(day.count) حلقة",
                            systemImage: "flame.fill")
                    }
                    if let month = bestMonth {
                        statCard(
                            title: "أفضل شهر — \(Self.monthYearFormatter.string(from: month.month))",
                            value: "\(month.count) حلقة",
                            systemImage: "calendar.badge.checkmark")
                    }
                    if let start = trackingStart {
                        statCard(
                            title: "يوم من التتبع — بدأت \(Self.dateFormatter.string(from: start.firstDay))",
                            value: "\(start.days)",
                            systemImage: "hourglass")
                    }
                    statCard(
                        title: "يوم نشط — بمتوسط \(String(format: "%.1f", Double(activityEvents.count) / Double(max(1, watchedDays.count)))) حلقة باليوم النشط",
                        value: "\(watchedDays.count)",
                        systemImage: "bolt.fill")
                }
            }

            Text("الأرقام من سجل مشاهدتك الحقيقي فقط، والمستورد تاريخيًا ما يدخل فيها.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            LinearGradient(
                colors: [Color.accentColor.opacity(0.14), Color.secondary.opacity(0.08)],
                startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20))
    }

    // MARK: - Streaks

    private var streakSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("سلسلة المشاهدة")
                .font(.title3.bold())

            LazyVGrid(columns: columns, spacing: 12) {
                statCard(
                    title: "أيام متتالية حاليًا",
                    value: "\(currentStreak)",
                    systemImage: "flame.fill"
                )
                statCard(
                    title: "أطول سلسلة",
                    value: "\(longestStreak)",
                    systemImage: "bolt.fill"
                )
            }
        }
    }

    // MARK: - Achievements

    private var achievementsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("الإنجازات")
                .font(.title3.bold())

            VStack(spacing: 10) {
                ForEach(achievements) { achievement in
                    achievementRow(achievement)
                }
            }
        }
    }

    private func achievementRow(_ achievement: StatsAchievement) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(achievement.isUnlocked
                          ? Color.accentColor.opacity(0.22)
                          : Color.secondary.opacity(0.16))
                    .frame(width: 46, height: 46)
                Image(systemName: achievement.systemImage)
                    .font(.title3)
                    .foregroundColor(achievement.isUnlocked ? Color.accentColor : .secondary)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(achievement.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(achievement.isUnlocked ? .primary : .secondary)
                Text(achievement.detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 3) {
                Image(systemName: achievement.isUnlocked ? "lock.open.fill" : "lock.fill")
                    .font(.caption)
                    .foregroundColor(achievement.isUnlocked ? .green : .secondary)
                Text(achievement.isUnlocked ? "مفتوح" : achievement.progressText)
                    .font(.caption.bold())
                    .foregroundColor(achievement.isUnlocked ? .green : .secondary)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(achievement.isUnlocked ? 0.14 : 0.08))
        .cornerRadius(16)
        .opacity(achievement.isUnlocked ? 1 : 0.75)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(achievement.title)، \(achievement.detail) \(achievement.isUnlocked ? "مفتوح" : "مقفل، التقدم \(achievement.progressText)")"
        )
    }

    // MARK: - Recent events

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("آخر المشاهدات")
                .font(.title3.bold())

            VStack(spacing: 10) {
                ForEach(recentEvents) { event in
                    recentRow(event)
                }
            }
        }
    }

    private func recentRow(_ event: WatchEvent) -> some View {
        let entry = entriesById[event.entryId]
        return HStack(spacing: 12) {
            AsyncImage(url: entry?.posterURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                case .failure:
                    statsPosterPlaceholder
                case .empty:
                    ZStack {
                        statsPosterPlaceholder
                        ProgressView()
                    }
                @unknown default:
                    statsPosterPlaceholder
                }
            }
            .frame(width: 44, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 4) {
                Text(entry?.title ?? "أنمي محذوف من قائمتك")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text("الحلقة \(event.episode)")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Color.accentColor)
                HStack(spacing: 6) {
                    Text(Self.dateFormatter.string(from: event.date))
                    Text("•")
                    Text(event.source.label)
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }

            Spacer()
        }
        .padding(12)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(16)
    }

    private var statsPosterPlaceholder: some View {
        ZStack {
            Color.accentColor.opacity(0.18)
            Image(systemName: "photo")
                .foregroundColor(Color.accentColor)
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}
