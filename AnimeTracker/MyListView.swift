import SwiftUI

// MARK: - Status colors

extension WatchStatus {
    /// Short label for filter chips.
    var shortLabel: String {
        switch self {
        case .watching: return "أشاهده"
        case .completed: return "مكتمل"
        case .plan: return "مخطط"
        case .paused: return "متوقف"
        case .dropped: return "متروك"
        }
    }

    var color: Color {
        switch self {
        case .watching: return .accentColor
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
    /// Hidden-from-tracking entries; they appear only here.
    case hidden
}

private enum ListSort: String, CaseIterable, Identifiable {
    case recent = "الأحدث مشاهدة"
    case rating = "الأعلى تقييمًا"
    case closest = "الأقرب للإنهاء"
    case progress = "الأعلى تقدمًا"
    case newestYear = "الأحدث سنة"
    case name = "الاسم"

    var id: String { rawValue }
}

/// One genre present in the user's own list, with how many of
/// their works carry it (Nexep 4.8).
private struct ListGenreCount: Identifiable {
    let name: String
    let count: Int

    var id: String { name }
}

// MARK: - Full list (lives in the profile now)

struct FullListView: View {
    @EnvironmentObject private var store: Store
    /// Optional: jump to Settings (passed through to Discover).
    var onOpenSettings: (() -> Void)? = nil
    var initialStatus: WatchStatus? = nil
    @State private var searchText = ""
    @State private var filter: ListFilter = .all
    @State private var selectedGenre: String? = nil
    @State private var sort: ListSort = .recent
    @State private var showingDiscover = false
    @State private var showingRandomPick = false

    /// Works the random picker can offer: planned or paused and
    /// not already finished (Nexep 4.1).
    private var randomPickCandidates: [AnimeEntry] {
        store.visibleEntries.filter {
            ($0.status == .plan || $0.status == .paused) && !$0.isFinished
        }
    }

    private var isDefaultView: Bool {
        filter == .all && selectedGenre == nil
            && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Genres actually present in the visible list, most common
    /// first — the filter never offers a genre with no works.
    private var availableGenres: [ListGenreCount] {
        var counts: [String: Int] = [:]
        for entry in store.visibleEntries {
            for genre in Set(entry.genres.map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }) where !genre.isEmpty {
                counts[genre, default: 0] += 1
            }
        }
        return counts
            .map { ListGenreCount(name: $0.key, count: $0.value) }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }

    private func clearFilters() {
        filter = .all
        selectedGenre = nil
        searchText = ""
    }

    private var filteredEntries: [AnimeEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = store.entries.filter { entry in
            let isHidden = entry.hiddenFromTracking == true
            switch filter {
            case .hidden:
                if !isHidden { return false }
            case .all:
                if isHidden { return false }
            case .favorites:
                if isHidden || !entry.favorite { return false }
            case .status(let status):
                if isHidden || entry.status != status { return false }
            }
            if let selectedGenre {
                let matchesGenre = entry.genres.contains {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                        .localizedCaseInsensitiveCompare(selectedGenre) == .orderedSame
                }
                if !matchesGenre { return false }
            }
            if !query.isEmpty {
                let matchesTitle = entry.title.localizedCaseInsensitiveContains(query)
                let matchesOriginal = entry.originalTitle.localizedCaseInsensitiveContains(query)
                    || (entry.englishTitle ?? "").localizedCaseInsensitiveContains(query)
                    || (entry.arabicTitle ?? "").localizedCaseInsensitiveContains(query)
                let matchesGenre = entry.genres.contains {
                    $0.localizedCaseInsensitiveContains(query)
                }
                if !matchesTitle && !matchesOriginal && !matchesGenre { return false }
            }
            return true
        }
        // «قائمتي» is the full list: the default view shows every
        // visible entry below the «أكمل المشاهدة» cards.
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
        case .closest:
            // Started, unfinished works first, fewest episodes
            // left at the top; unstarted/unknown-length next,
            // finished last.
            func rank(_ entry: AnimeEntry) -> Int {
                if entry.isFinished { return 2 }
                if entry.watchedEpisodes > 0 && entry.totalEpisodes > 0 { return 0 }
                return 1
            }
            func remaining(_ entry: AnimeEntry) -> Int {
                guard entry.totalEpisodes > 0 else { return Int.max }
                return max(0, entry.totalEpisodes - entry.watchedEpisodes)
            }
            return entries.sorted {
                if rank($0) != rank($1) { return rank($0) < rank($1) }
                if remaining($0) != remaining($1) {
                    return remaining($0) < remaining($1)
                }
                if $0.progressFraction != $1.progressFraction {
                    return $0.progressFraction > $1.progressFraction
                }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        case .progress:
            return entries.sorted {
                if $0.progressFraction != $1.progressFraction {
                    return $0.progressFraction > $1.progressFraction
                }
                if $0.watchedEpisodes != $1.watchedEpisodes {
                    return $0.watchedEpisodes > $1.watchedEpisodes
                }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        case .newestYear:
            return entries.sorted {
                let left = $0.firstAirYear ?? 0
                let right = $1.firstAirYear ?? 0
                if left != right { return left > right }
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
        case .all: return store.visibleEntries.count
        case .favorites: return store.visibleEntries.filter { $0.favorite }.count
        case .status(let status):
            return store.visibleEntries.filter { $0.status == status }.count
        case .hidden:
            return store.entries.filter { $0.hiddenFromTracking == true }.count
        }
    }

    private var summaryText: String {
        let watching = count(for: .status(.watching))
        let total = store.visibleEntries.count
        if watching > 0 {
            return "عندك \(watching) أنمي تشاهده الآن، من أصل \(total) في قائمتك."
        }
        return "عندك \(total) أنمي في قائمتك. اختر واحدًا وابدأ المشاهدة."
    }

    var body: some View {
        Group {
            if store.entries.isEmpty {
                emptyState
            } else {
                listContent
            }
        }
        .navigationTitle(initialStatus?.label ?? "قائمتي")
        .onAppear { if let initialStatus { filter = .status(initialStatus) } }
        .searchable(text: $searchText, prompt: "ابحث في قائمتك")
        .sheet(isPresented: $showingDiscover) {
            DiscoverView(onOpenSettings: onOpenSettings)
        }
        .sheet(isPresented: $showingRandomPick) {
            RandomPickView(candidates: randomPickCandidates) { entry in
                store.setStatusManually(entry, status: .watching)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("الترتيب", selection: $sort) {
                        ForEach(ListSort.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                } label: {
                    Label("الترتيب: \(sort.rawValue)", systemImage: "arrow.up.arrow.down")
                }
                Button {
                    showingDiscover = true
                } label: {
                    Label("بحث وإضافة أنمي", systemImage: "plus.magnifyingglass")
                }
            }
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: "play.tv.fill")
                .font(.system(size: 60))
                .foregroundColor(Color.accentColor)

            VStack(spacing: 8) {
                Text("قائمتك فارغة للحين")
                    .font(.title3.bold())
                Text("ابدأ بخطوة وحدة من هذي:")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 14) {
                emptyStep(number: "1", text: "ابحث عن أنمي يعجبك وأضفه لقائمتك من زر «بحث وإضافة» فوق.")
                emptyStep(number: "2", text: "أو اربط حساب Stremio من «الإعدادات»، وبتنزل مشاهداتك هنا تلقائيًا.")
            }
            .padding(18)
            .background(Color.secondary.opacity(0.12))
            .cornerRadius(16)
            .padding(.horizontal, 24)

            Button {
                showingDiscover = true
            } label: {
                Label("بحث وإضافة أنمي", systemImage: "plus.magnifyingglass")
                    .font(.headline)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)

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
                .background(Color.accentColor)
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

                    if let recovery = store.dataRecoveryMessage {
                        Label(recovery, systemImage: "externaldrive.badge.checkmark")
                            .font(.footnote)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    filterChips

                    if availableGenres.count >= 2 {
                        genreChips
                    }

                    if !isDefaultView {
                        HStack(spacing: 8) {
                            Label("\(filteredEntries.count) نتيجة", systemImage: "line.3.horizontal.decrease.circle.fill")
                                .font(.caption.bold())
                                .foregroundColor(Color.accentColor)
                            if let selectedGenre {
                                Text("النوع: \(selectedGenre)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("مسح الفلاتر") { clearFilters() }
                                .font(.caption.bold())
                        }
                    }

                    if !randomPickCandidates.isEmpty {
                        randomPickBanner
                    }
                }
                .padding(.vertical, 6)
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            Section {
                if filteredEntries.isEmpty {
                    VStack(spacing: 10) {
                        Text(filter == .hidden && selectedGenre == nil
                             ? "ما عندك أنميات مخفية من التتبع."
                             : "لا توجد نتائج مطابقة. جرّب فلترًا أو نوعًا أو بحثًا ثانيًا.")
                        if !isDefaultView {
                            Button("مسح الفلاتر") { clearFilters() }
                                .font(.subheadline.bold())
                        }
                    }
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
                    sectionHeader(isDefaultView ? "كل قائمتك" : "النتائج")
                }
            }
        }
        .listStyle(.plain)
        .refreshable {
            await store.syncStremio()
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.title3.bold())
            .foregroundColor(.primary)
            .textCase(nil)
            .padding(.top, 10)
    }

    // MARK: - Random pick (Nexep 4.1)

    private var randomPickBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "dice.fill")
                .font(.title2)
                .foregroundColor(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("محتار وش تشاهد؟")
                    .font(.subheadline.bold())
                Text("نختار لك واحدًا من مخططك ومتوقفك (\(randomPickCandidates.count)).")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button {
                showingRandomPick = true
            } label: {
                Text("اختر لي")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("اختر لي أنمي عشوائيًا من قائمتي")
        }
        .padding(14)
        .background(Color.accentColor.opacity(0.12))
        .cornerRadius(16)
    }

    // MARK: - Filters

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "الكل", count: count(for: .all), value: .all)
                ForEach([WatchStatus.watching, .completed, .paused, .plan, .dropped]) { status in
                    chip(title: status.shortLabel, count: count(for: .status(status)), value: .status(status))
                }
                chip(title: "مفضلة", count: count(for: .favorites), value: .favorites)
                chip(title: "مخفي", count: count(for: .hidden), value: .hidden)
            }
            .padding(.vertical, 2)
        }
    }

    /// Genre filter (Nexep 4.8): combines with the status filter
    /// and search above; tapping the selected genre clears it.
    private var genreChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Label("النوع", systemImage: "theatermasks.fill")
                    .font(.footnote.bold())
                    .foregroundColor(.secondary)
                ForEach(availableGenres) { genre in
                    let isSelected = selectedGenre == genre.name
                    Button {
                        selectedGenre = isSelected ? nil : genre.name
                    } label: {
                        HStack(spacing: 5) {
                            Text(genre.name)
                            Text("\(genre.count)")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(isSelected
                                    ? Color.white.opacity(0.25)
                                    : Color.secondary.opacity(0.25))
                                .clipShape(Capsule())
                        }
                        .font(.footnote.weight(isSelected ? .bold : .regular))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(isSelected
                            ? Color.accentColor
                            : Color.secondary.opacity(0.16))
                        .foregroundColor(isSelected ? .white : .primary)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("فلتر النوع \(genre.name)، \(genre.count) عمل")
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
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
            .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.16))
            .foregroundColor(isSelected ? .white : .primary)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Continue watching (the «المتابعة» tab)

struct MyListView: View {
    @EnvironmentObject private var store: Store

    /// Anime currently being watched, most recently watched first.
    private var watching: [AnimeEntry] {
        store.visibleEntries
            .filter { $0.status == .watching }
            .sorted {
                let left = $0.lastWatched ?? .distantPast
                let right = $1.lastWatched ?? .distantPast
                if left != right { return left > right }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
    }

    var body: some View {
        NavigationStack {
            Group {
                if watching.isEmpty {
                    emptyState
                } else {
                    content
                }
            }
            .navigationTitle("متابعة المشاهدة")
        }
    }

    private var content: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("عندك \(watching.count) أنمي تتابعه الآن.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    if let recovery = store.dataRecoveryMessage {
                        Label(recovery, systemImage: "externaldrive.badge.checkmark")
                            .font(.footnote)
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            Section {
                ForEach(watching) { entry in
                    ContinueCard(entry: entry)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                }
                .onDelete { offsets in
                    store.delete(atOffsets: offsets, in: watching)
                }
            }
        }
        .listStyle(.plain)
        .refreshable {
            await store.syncStremio()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "play.tv.fill")
                .font(.system(size: 56))
                .foregroundColor(Color.accentColor)
            Text("ما عندك شي تتابعه الحين")
                .font(.title3.bold())
            Text(store.entries.isEmpty
                 ? "قائمتك فارغة. من «الملف الشخصي» ‹ «قائمتي» تقدر تبحث وتضيف أنمي، أو اربط Stremio من الإعدادات وتنزل مشاهداتك هنا تلقائيًا."
                 : "ما فيه أنمي بحالة «أشاهده». غيّر حالة أي عمل من قائمتك في الملف الشخصي وبيظهر هنا.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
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
            Color.accentColor.opacity(0.18)
            Image(systemName: "photo")
                .foregroundColor(Color.accentColor)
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
                    HStack(alignment: .top, spacing: 8) {
                        Text(entry.title)
                            .font(.headline)
                            .lineLimit(2)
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
                        .accessibilityLabel(
                            entry.favorite ? "إزالة من المفضلة" : "إضافة إلى المفضلة")
                    }

                    if isFinished {
                        Text("أنهيت كل الحلقات 🎉")
                            .font(.subheadline)
                            .foregroundColor(.green)
                    } else {
                        Text("الحلقة التالية: \(entry.nextEpisodeToWatch ?? 0)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(Color.accentColor)
                        Text(nextEpisodeStatus)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if entry.totalEpisodes > 0 {
                        ProgressView(value: entry.progressFraction)
                            .tint(Color.accentColor)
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
                            .background(isFinished ? Color.secondary.opacity(0.3) : Color.accentColor)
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

                    if entry.hiddenFromTracking == true {
                        Label("مخفي", systemImage: "eye.slash.fill")
                            .font(.caption.bold())
                            .foregroundColor(.gray)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.gray.opacity(0.16))
                            .clipShape(Capsule())
                    }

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

// MARK: - Random pick sheet (Nexep 4.1)

/// «اختر لي أنمي»: offers one planned/paused work at random,
/// can re-roll without repeating the current pick, and starts
/// watching the chosen work (manual status, so sync keeps it).
private struct RandomPickView: View {
    let candidates: [AnimeEntry]
    var onStart: (AnimeEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pick: AnimeEntry?
    @State private var rollCount = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let pick {
                        PosterView(entry: pick, width: 190, height: 270)
                            .shadow(color: .black.opacity(0.25), radius: 14, y: 8)
                            .id(pick.id)
                            .transition(.scale(scale: 0.92).combined(with: .opacity))

                        VStack(spacing: 8) {
                            Text(pick.title)
                                .font(.title3.bold())
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)

                            HStack(spacing: 8) {
                                Text(pick.status.shortLabel)
                                    .font(.caption.bold())
                                    .foregroundColor(pick.status.color)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(pick.status.color.opacity(0.16))
                                    .clipShape(Capsule())
                                if pick.totalEpisodes > 0 {
                                    Label("\(pick.totalEpisodes) حلقة",
                                          systemImage: "play.rectangle.fill")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                if pick.watchedEpisodes > 0 {
                                    Text("شاهدت \(pick.watchedEpisodes)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }

                            if !pick.genres.isEmpty {
                                Text(pick.genres.prefix(4).joined(separator: " • "))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                            }

                            if !pick.overview.isEmpty {
                                Text(pick.overview)
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .lineLimit(4)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.horizontal, 24)

                        VStack(spacing: 12) {
                            Button {
                                onStart(pick)
                                dismiss()
                            } label: {
                                Label(pick.watchedEpisodes > 0
                                      ? "كمّل من الحلقة \(pick.watchedEpisodes + 1)"
                                      : "ابدأ المشاهدة",
                                      systemImage: "play.fill")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(Color.accentColor)
                                    .foregroundColor(.white)
                                    .cornerRadius(14)
                            }
                            .buttonStyle(.plain)

                            Button {
                                roll()
                            } label: {
                                Label("اختر غيره", systemImage: "dice.fill")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color.secondary.opacity(0.16))
                                    .foregroundColor(.primary)
                                    .cornerRadius(14)
                            }
                            .buttonStyle(.plain)
                            .disabled(candidates.count < 2)
                            .opacity(candidates.count < 2 ? 0.45 : 1)
                        }
                        .padding(.horizontal, 24)
                    } else {
                        VStack(spacing: 14) {
                            Image(systemName: "dice.fill")
                                .font(.system(size: 52))
                                .foregroundColor(Color.accentColor)
                            Text("ما عندك أعمال مخططة أو متوقفة للاختيار منها.")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(32)
                    }
                }
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("اختر لي أنمي")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("إغلاق") { dismiss() }
                }
            }
            .onAppear {
                if pick == nil { pick = candidates.randomElement() }
            }
        }
        .presentationDetents([.large])
    }

    private func roll() {
        let others = candidates.filter { $0.id != pick?.id }
        guard let next = others.randomElement() else { return }
        rollCount += 1
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            pick = next
        }
    }
}
