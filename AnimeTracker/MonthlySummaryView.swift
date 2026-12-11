import SwiftUI

// MARK: - Monthly summary data («وش تابعت هذا الشهر», Anitr 2.7)

/// One month of watching, computed from the per-episode history.
/// Historical imports are excluded (as in 2.3 stats) so importing
/// a library never inflates the current month.
struct MonthlySummaryData {
    let monthStart: Date
    let episodes: Int
    let knownMinutes: Int
    let unknownRuntimeCount: Int
    let startedTitles: [String]
    let completedTitles: [String]
    let topTitle: String?
    let topTitleEpisodes: Int
    let activeDays: Int
    let longestStreakInMonth: Int
    let topGenre: String?

    var hoursText: String {
        if knownMinutes < 60 { return "\(knownMinutes) دقيقة" }
        let hours = Double(knownMinutes) / 60
        if hours.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(hours)) ساعة"
        }
        return "\(String(format: "%.1f", hours)) ساعة"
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
                monthStart: monthStart, episodes: 0, knownMinutes: 0,
                unknownRuntimeCount: 0, startedTitles: [], completedTitles: [],
                topTitle: nil, topTitleEpisodes: 0, activeDays: 0,
                longestStreakInMonth: 0, topGenre: nil)
        }
        let entriesById = Dictionary(
            store.entries.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let activity = store.watchEvents.filter { $0.isHistorical != true }
        let monthEvents = activity.filter { $0.date >= monthStart && $0.date < monthEnd }

        var knownMinutes = 0
        var unknownRuntime = 0
        var perEntry: [UUID: Int] = [:]
        var genreCounts: [String: Int] = [:]
        var days = Set<Date>()
        for event in monthEvents {
            perEntry[event.entryId, default: 0] += 1
            days.insert(calendar.startOfDay(for: event.date))
            let minutes = event.durationMinutes
                ?? entriesById[event.entryId]?.episodeRuntimeMinutes
            if let minutes, minutes > 0 {
                knownMinutes += minutes
            } else {
                unknownRuntime += 1
            }
            if let entry = entriesById[event.entryId] {
                for genre in Set(entry.genres) where !genre.isEmpty {
                    genreCounts[genre, default: 0] += 1
                }
            }
        }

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
            if let title = entriesById[entryId]?.title {
                started.append(title)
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
                completed.append(entry.title)
            }
        }
        completed.sort()

        let topPair = perEntry.max { $0.value < $1.value }
        let topTitle = topPair.flatMap { entriesById[$0.key]?.title }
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
            knownMinutes: knownMinutes,
            unknownRuntimeCount: unknownRuntime,
            startedTitles: started,
            completedTitles: completed,
            topTitle: topTitle,
            topTitleEpisodes: topPair?.value ?? 0,
            activeDays: days.count,
            longestStreakInMonth: longest,
            topGenre: topGenre)
    }

    var shareText: String {
        var lines: [String] = []
        lines.append("وش تابعت في \(monthTitle) مع Anitr")
        lines.append("الحلقات: \(episodes)")
        lines.append("ساعات المشاهدة: \(hoursText)")
        lines.append("أيام المشاهدة: \(activeDays)")
        if let topTitle {
            lines.append("أكثر أنمي تابعته: \(topTitle) (\(topTitleEpisodes) حلقة)")
        }
        if !completedTitles.isEmpty {
            lines.append("أكملت: \(completedTitles.joined(separator: "، "))")
        }
        if !startedTitles.isEmpty {
            lines.append("بدأت: \(startedTitles.joined(separator: "، "))")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Shareable card

/// The summary as a designed card; rendered to an image for
/// sharing with ImageRenderer.
struct MonthlySummaryCard: View {
    let summary: MonthlySummaryData
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("وش تابعت في \(summary.monthTitle)", systemImage: "calendar.badge.checkmark")
                .font(.title3.bold())
                .foregroundColor(accent)

            HStack(spacing: 18) {
                metric(value: "\(summary.episodes)", label: "حلقة")
                metric(value: summary.hoursText, label: "مشاهدة")
                metric(value: "\(summary.activeDays)", label: "يوم مشاهدة")
            }

            if let topTitle = summary.topTitle {
                Label(
                    "أكثر أنمي: \(topTitle) (\(summary.topTitleEpisodes) حلقة)",
                    systemImage: "flame.fill")
                    .font(.subheadline.weight(.semibold))
            }
            if !summary.completedTitles.isEmpty {
                Label(
                    "أكملت: \(summary.completedTitles.joined(separator: "، "))",
                    systemImage: "checkmark.seal.fill")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !summary.startedTitles.isEmpty {
                Label(
                    "بدأت: \(summary.startedTitles.joined(separator: "، "))",
                    systemImage: "play.circle.fill")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Anitr")
                .font(.caption.bold())
                .foregroundColor(accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(accent.opacity(0.12))
        .cornerRadius(20)
    }

    private func metric(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title2.bold())
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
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
                MonthlySummaryCard(summary: summary, accent: accent)
                detailsSection
                shareSection
                Text("الأرقام من سجل حلقاتك، والحلقات المستوردة تاريخيًا ما تنحسب في نشاط الشهر. الساعات من مدة الحلقة المعروفة فقط.")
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

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            detailRow(
                icon: "play.rectangle.fill",
                title: "حلقات شاهدتها",
                value: "\(summary.episodes)")
            detailRow(
                icon: "clock.fill",
                title: summary.unknownRuntimeCount > 0
                    ? "ساعات معروفة المدة (و\(summary.unknownRuntimeCount) حلقة بلا مدة)"
                    : "ساعات المشاهدة",
                value: summary.hoursText)
            detailRow(
                icon: "calendar",
                title: "أيام شاهدت فيها",
                value: "\(summary.activeDays)")
            detailRow(
                icon: "bolt.fill",
                title: "أطول سلسلة أيام في الشهر",
                value: "\(summary.longestStreakInMonth)")
            if let topGenre = summary.topGenre {
                detailRow(icon: "theatermasks.fill", title: "أكثر نوع تابعته", value: topGenre)
            }
            if summary.episodes == 0 {
                Text("ما سجلنا مشاهدات في هذا الشهر. شاهد حلقة وبتلقى ملخصك هنا.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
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
            Spacer()
            Text(value)
                .font(.subheadline.bold())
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
                    Text("\(summary.episodes) حلقة • \(summary.hoursText) • \(summary.activeDays) يوم مشاهدة")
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
