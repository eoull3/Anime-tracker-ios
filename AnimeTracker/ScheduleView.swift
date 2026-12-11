import SwiftUI

/// Episodes airing this week (today + 6 days), grouped by day,
/// from `upcomingEpisodes` / `nextEpisodeAirDate` of visible
/// anime only. Hidden entries never appear here.
struct ScheduleView: View {
    @EnvironmentObject private var store: Store
    @State private var isRefreshing = false

    private struct ScheduleItem: Identifiable {
        let entry: AnimeEntry
        let episode: Int
        let airDate: Date
        var id: String { "\(entry.id.uuidString)-\(episode)" }
    }

    private struct DayGroup: Identifiable {
        let day: Date
        let items: [ScheduleItem]
        var id: Date { day }
    }

    /// All episodes airing from today through today + 6 days.
    private var weekItems: [ScheduleItem] {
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
        return items.sorted {
            if $0.airDate != $1.airDate { return $0.airDate < $1.airDate }
            return $0.entry.title.localizedCaseInsensitiveCompare($1.entry.title) == .orderedAscending
        }
    }

    private var dayGroups: [DayGroup] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: weekItems) {
            calendar.startOfDay(for: $0.airDate)
        }
        return grouped.keys.sorted().map { day in
            DayGroup(day: day, items: grouped[day] ?? [])
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if weekItems.count < 3 {
                        sparseState
                    }
                    ForEach(dayGroups) { group in
                        daySection(group)
                    }
                }
                .padding()
            }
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

            ForEach(group.items) { item in
                NavigationLink {
                    EntryDetailView(entry: item.entry)
                } label: {
                    HStack(spacing: 12) {
                        AnimePosterView(entry: item.entry, width: 54, height: 78)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.entry.title)
                                .font(.headline)
                                .foregroundColor(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text("الحلقة \(item.episode)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(Color.accentColor)
                            if Calendar.current.isDateInToday(item.airDate) {
                                Text("نزلت الآن")
                                    .font(.caption.bold())
                                    .foregroundColor(.green)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.left")
                            .font(.footnote.bold())
                            .foregroundColor(.secondary)
                    }
                    .padding(12)
                    .background(Color.secondary.opacity(0.10))
                    .cornerRadius(16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func dayTitle(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "اليوم" }
        if calendar.isDateInTomorrow(day) { return "بكرة" }
        return Self.weekdayFormatter.string(from: day)
    }

    // MARK: - Sparse state

    private var sparseState: some View {
        VStack(spacing: 14) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: 44))
                .foregroundColor(Color.accentColor)
            Text(weekItems.isEmpty
                 ? "ما عندنا مواعيد حلقات لهالأسبوع للحين"
                 : "المواعيد المعروفة لهالأسبوع قليلة")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("الجدول يعتمد على مواعيد الحلقات من TMDB أو Cinemeta للأنميات اللي تشاهدها أو مخطط لها. إذا ما ظهر شيء، يمكن المواعيد ما تحدثت بعد، أو ما عندك أنميات تنزل هالأسبوع.")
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
        await store.refreshNextEpisodeInfo()
        await store.syncStremio()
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
}
