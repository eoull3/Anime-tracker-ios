import SwiftUI

// MARK: - Status colors

extension WatchStatus {
    /// Short label for filter chips.
    var shortLabel: String {
        switch self {
        case .watching: return "أشاهده"
        case .completed: return "أكملته"
        case .plan: return "أخطط"
        case .paused: return "متوقف"
        case .dropped: return "تركته"
        }
    }

    var color: Color {
        switch self {
        case .watching: return .purple
        case .completed: return .green
        case .plan: return .blue
        case .paused: return .orange
        case .dropped: return .gray
        }
    }
}

// MARK: - Filter & sort

private enum ListFilter: Equatable {
    case all
    case favorites
    case status(WatchStatus)
}

private enum ListSort: String, CaseIterable, Identifiable {
    case recent = "الأحدث مشاهدة"
    case rating = "الأعلى تقييمًا"
    case name = "الاسم"

    var id: String { rawValue }
}

// MARK: - My list

struct MyListView: View {
    @EnvironmentObject private var store: Store
    @State private var searchText = ""
    @State private var filter: ListFilter = .all
    @State private var sort: ListSort = .recent

    private var isDefaultView: Bool {
        filter == .all && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Anime currently being watched, most recently watched first.
    private var continueWatching: [AnimeEntry] {
        sorted(store.entries.filter { $0.status == .watching })
    }

    private var filteredEntries: [AnimeEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = store.entries.filter { entry in
            switch filter {
            case .all:
                break
            case .favorites:
                if !entry.favorite { return false }
            case .status(let status):
                if entry.status != status { return false }
            }
            if !query.isEmpty {
                let matchesTitle = entry.title.localizedCaseInsensitiveContains(query)
                let matchesOriginal = entry.originalTitle.localizedCaseInsensitiveContains(query)
                if !matchesTitle && !matchesOriginal { return false }
            }
            return true
        }
        // In the default view the watching anime already appear in
        // "أكمل المشاهدة", so don't repeat them below.
        if isDefaultView {
            return sorted(base.filter { $0.status != .watching })
        }
        return sorted(base)
    }

    private func sorted(_ entries: [AnimeEntry]) -> [AnimeEntry] {
        switch sort {
        case .recent:
            return entries.sorted {
                let left = $0.lastWatched ?? .distantPast
                let right = $1.lastWatched ?? .distantPast
                if left != right { return left > right }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        case .rating:
            return entries.sorted {
                if $0.rating != $1.rating { return $0.rating > $1.rating }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        case .name:
            return entries.sorted {
                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
    }

    private func count(for filter: ListFilter) -> Int {
        switch filter {
        case .all: return store.entries.count
        case .favorites: return store.entries.filter { $0.favorite }.count
        case .status(let status): return store.entries.filter { $0.status == status }.count
        }
    }

    private var summaryText: String {
        let watching = count(for: .status(.watching))
        let total = store.entries.count
        if watching > 0 {
            return "عندك \(watching) أنمي تشاهده الآن، من أصل \(total) في قائمتك."
        }
        return "عندك \(total) أنمي في قائمتك. اختر واحدًا وابدأ المشاهدة."
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.entries.isEmpty {
                    emptyState
                } else {
                    listContent
                }
            }
            .navigationTitle("Anitr")
            .searchable(text: $searchText, prompt: "ابحث في قائمتك")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("الترتيب", selection: $sort) {
                            ForEach(ListSort.allCases) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                    } label: {
                        Label("الترتيب: \(sort.rawValue)", systemImage: "arrow.up.arrow.down")
                            .font(.footnote)
                    }
                }
            }
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: "play.tv.fill")
                .font(.system(size: 60))
                .foregroundColor(.purple)

            VStack(spacing: 8) {
                Text("قائمتك فارغة للحين")
                    .font(.title3.bold())
                Text("ابدأ بخطوة وحدة من هذي:")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 14) {
                emptyStep(number: "1", text: "روح تبويب «اكتشف» تحت، واختر أنمي يعجبك وأضفه لقائمتك.")
                emptyStep(number: "2", text: "أو اربط حساب Stremio من «الإعدادات»، وبتنزل مشاهداتك هنا تلقائيًا.")
            }
            .padding(18)
            .background(Color.secondary.opacity(0.12))
            .cornerRadius(16)
            .padding(.horizontal, 24)

            if store.stremioSyncing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("جارٍ المزامنة مع Stremio…")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 32)
    }

    private func emptyStep(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.footnote.bold())
                .foregroundColor(.white)
                .frame(width: 24, height: 24)
                .background(Color.purple)
                .clipShape(Circle())
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - List

    private var listContent: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    Text(summaryText)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    syncStatusCard

                    if let recovery = store.dataRecoveryMessage {
                        Label(recovery, systemImage: "externaldrive.badge.checkmark")
                            .font(.footnote)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    filterChips
                }
                .padding(.vertical, 6)
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            if isDefaultView && !store.staleEntries.isEmpty {
                Section {
                    ForEach(store.staleEntries) { entry in
                        StaleCard(entry: entry)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }
                } header: {
                    sectionHeader("توقفت عنها من فترة")
                }
            }

            if isDefaultView && !continueWatching.isEmpty {
                Section {
                    ForEach(continueWatching) { entry in
                        ContinueCard(entry: entry)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }
                    .onDelete { offsets in
                        store.delete(atOffsets: offsets, in: continueWatching)
                    }
                } header: {
                    sectionHeader("أكمل المشاهدة")
                }
            }

            Section {
                if filteredEntries.isEmpty {
                    Text(isDefaultView
                         ? "ما عندك أنميات ثانية في القائمة. كل اللي تشاهده فوق 👆"
                         : "لا توجد نتائج مطابقة. جرّب فلترًا أو بحثًا ثانيًا.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(filteredEntries) { entry in
                        ZStack {
                            NavigationLink {
                                EntryDetailView(entry: entry)
                            } label: {
                                EmptyView()
                            }
                            .opacity(0)

                            EntryRow(entry: entry)
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                    }
                    .onDelete { offsets in
                        store.delete(atOffsets: offsets, in: filteredEntries)
                    }
                }
            } header: {
                if !filteredEntries.isEmpty {
                    sectionHeader(isDefaultView ? "بقية قائمتك" : "النتائج")
                }
            }
        }
        .listStyle(.plain)
        .refreshable {
            await store.syncStremio()
        }
    }

    /// Tracker-first header: when Stremio last synced (foreground
    /// or background) and a clear manual sync button.
    private var syncStatusCard: some View {
        HStack(spacing: 12) {
            Image(systemName: store.stremioConnected ? "arrow.triangle.2.circlepath.circle.fill" : "link.badge.plus")
                .font(.title3)
                .foregroundColor(.purple)

            VStack(alignment: .leading, spacing: 2) {
                if store.stremioSyncing {
                    Text("جارٍ المزامنة مع Stremio…")
                        .font(.subheadline.weight(.semibold))
                } else if store.stremioConnected {
                    Text("التتبع التلقائي مفعّل")
                        .font(.subheadline.weight(.semibold))
                    Text(lastSyncText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("اربط Stremio عشان تنحسب مشاهداتك لحالها")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("من تبويب الإعدادات، بدون كلمة مرور.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            if store.stremioConnected {
                Button {
                    Task { await store.syncStremio() }
                } label: {
                    if store.stremioSyncing {
                        ProgressView()
                    } else {
                        Text("زامن الآن")
                            .font(.footnote.bold())
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(store.stremioSyncing)
            }
        }
        .padding(14)
        .background(Color.purple.opacity(0.10))
        .cornerRadius(16)
    }

    private var lastSyncText: String {
        let dates = [store.lastSyncDate, store.lastBackgroundRefreshDate].compactMap { $0 }
        guard let latest = dates.max() else {
            return "لسى ما صارت أول مزامنة."
        }
        return "آخر مزامنة: \(Self.syncDateFormatter.string(from: latest))"
    }

    private static let syncDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.title3.bold())
            .foregroundColor(.primary)
            .textCase(nil)
            .padding(.top, 10)
    }

    // MARK: - Filters

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "الكل", count: count(for: .all), value: .all)
                ForEach(WatchStatus.allCases) { status in
                    chip(title: status.shortLabel, count: count(for: .status(status)), value: .status(status))
                }
                chip(title: "المفضلة", count: count(for: .favorites), value: .favorites)
            }
            .padding(.vertical, 2)
        }
    }

    private func chip(title: String, count: Int, value: ListFilter) -> some View {
        let isSelected = filter == value
        return Button {
            filter = value
        } label: {
            HStack(spacing: 5) {
                Text(title)
                Text("\(count)")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(isSelected ? Color.white.opacity(0.25) : Color.secondary.opacity(0.25))
                    .clipShape(Capsule())
            }
            .font(.footnote.weight(isSelected ? .bold : .regular))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isSelected ? Color.purple : Color.secondary.opacity(0.16))
            .foregroundColor(isSelected ? .white : .primary)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Poster

private struct PosterView: View {
    let entry: AnimeEntry
    var width: CGFloat
    var height: CGFloat

    var body: some View {
        AsyncImage(url: entry.posterURL) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            case .failure:
                placeholder
            case .empty:
                ZStack {
                    placeholder
                    ProgressView()
                }
            @unknown default:
                placeholder
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var placeholder: some View {
        ZStack {
            Color.purple.opacity(0.18)
            Image(systemName: "photo")
                .foregroundColor(.purple)
        }
    }
}

// MARK: - Continue watching card

private struct ContinueCard: View {
    @EnvironmentObject private var store: Store
    let entry: AnimeEntry

    private var isFinished: Bool { entry.isFinished }

    var body: some View {
        ZStack {
            NavigationLink {
                EntryDetailView(entry: entry)
            } label: {
                EmptyView()
            }
            .opacity(0)

            HStack(alignment: .top, spacing: 14) {
                PosterView(entry: entry, width: 84, height: 120)

                VStack(alignment: .leading, spacing: 8) {
                    Text(entry.title)
                        .font(.headline)
                        .lineLimit(2)

                    if isFinished {
                        Text("أنهيت كل الحلقات 🎉")
                            .font(.subheadline)
                            .foregroundColor(.green)
                    } else {
                        Text("الحلقة التالية: \(entry.nextEpisodeToWatch ?? 0)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.purple)
                        Text(nextEpisodeStatus)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if entry.totalEpisodes > 0 {
                        ProgressView(value: entry.progressFraction)
                            .tint(.purple)
                        Text("\(entry.watchedEpisodes) / \(entry.totalEpisodes) حلقة")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("شاهدت \(entry.watchedEpisodes) حلقة")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    if let reason = store.incrementBlockReason(for: entry) {
                        Text(reason)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Button {
                        store.incrementEpisode(entry)
                    } label: {
                        Label("شاهدت حلقة ✓", systemImage: "checkmark")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(isFinished ? Color.secondary.opacity(0.3) : Color.purple)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.incrementBlockReason(for: entry) != nil)
                    .accessibilityLabel("تسجيل مشاهدة الحلقة التالية")
                }
            }
            .padding(14)
            .background(Color.secondary.opacity(0.12))
            .cornerRadius(18)
        }
    }
}

extension ContinueCard {
    /// Whether the next episode is out yet, from TMDB air dates when
    /// known, otherwise from the episode count.
    var nextEpisodeStatus: String {
        let next = entry.nextEpisodeToWatch ?? entry.watchedEpisodes + 1
        if let airDate = entry.nextEpisodeAirDate {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "ar_SA")
            formatter.dateStyle = .medium
            if airDate > Date() {
                return "لسى ما نزلت، تنزل \(formatter.string(from: airDate))."
            }
            return "نزلت \(formatter.string(from: airDate))، جاهزة للمشاهدة."
        }
        if entry.totalEpisodes > 0 {
            return next <= entry.totalEpisodes
                ? "الحلقة \(next) نازلة وجاهزة."
                : "بانتظار حلقات جديدة."
        }
        return "آخر حلقة شاهدتها: \(entry.lastWatchedEpisode ?? 0). العدد الكلي غير معروف، فزر المشاهدة مفتوح."
    }
}

// MARK: - Stale card

private struct StaleCard: View {
    @EnvironmentObject private var store: Store
    let entry: AnimeEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                PosterView(entry: entry, width: 44, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title)
                        .font(.headline)
                        .lineLimit(2)
                    Text(staleText)
                        .font(.caption)
                        .foregroundColor(.orange)
                }
                Spacer()
            }
            HStack(spacing: 10) {
                Button {
                    store.moveToPaused(entry)
                } label: {
                    Label("انقلها لمتوقف", systemImage: "pause.circle.fill")
                        .font(.footnote.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.orange.opacity(0.85))
                        .foregroundColor(.white)
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)

                Button {
                    store.snoozeStaleReminder(entry)
                } label: {
                    Label("لسى أتابعها", systemImage: "play.circle.fill")
                        .font(.footnote.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.purple)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.10))
        .cornerRadius(18)
    }

    private var staleText: String {
        if let days = entry.daysSinceLastWatched {
            return "ما شاهدته من \(days) يوم، والحلقة الجاية \(entry.nextEpisodeToWatch ?? 0)."
        }
        return "توقفت عن متابعته من فترة."
    }
}

// MARK: - Regular row

private struct EntryRow: View {
    @EnvironmentObject private var store: Store
    let entry: AnimeEntry

    var body: some View {
        HStack(spacing: 12) {
            PosterView(entry: entry, width: 54, height: 78)

            VStack(alignment: .leading, spacing: 6) {
                Text(entry.title)
                    .font(.headline)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    Text(entry.status.shortLabel)
                        .font(.caption.bold())
                        .foregroundColor(entry.status.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(entry.status.color.opacity(0.16))
                        .clipShape(Capsule())

                    if entry.totalEpisodes > 0 {
                        Text("\(entry.watchedEpisodes) / \(entry.totalEpisodes)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else if entry.watchedEpisodes > 0 {
                        Text("\(entry.watchedEpisodes) حلقة")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    if entry.rating > 0 {
                        Label(String(format: "%.1f", entry.rating), systemImage: "star.fill")
                            .font(.caption)
                            .foregroundColor(.yellow)
                    }
                }

                if entry.totalEpisodes > 0 {
                    ProgressView(value: entry.progressFraction)
                        .tint(entry.status.color)
                }
            }

            Spacer()

            Button {
                store.toggleFavorite(entry)
            } label: {
                Image(systemName: entry.favorite ? "heart.fill" : "heart")
                    .font(.title3)
                    .foregroundColor(entry.favorite ? .pink : .secondary)
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.favorite ? "إزالة من المفضلة" : "إضافة إلى المفضلة")
        }
        .padding(12)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(16)
    }
}
