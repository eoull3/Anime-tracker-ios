import SwiftUI

// MARK: - Anime news tab (Nexep 3.1)
//
// Headlines from Anime News Network + Crunchyroll News RSS
// (see NewsService). News about works in the user's list and
// favorites are pinned first with a badge. Every card names
// its source, opens the original article, and can translate
// its title/summary to Arabic on tap.

struct NewsView: View {
    @EnvironmentObject private var store: Store

    @State private var items: [NewsItem] = []
    @State private var loading = false
    @State private var loaded = false
    @State private var message: String?
    @State private var searchText = ""
    @State private var filter: NewsFilter = .all

    enum NewsFilter: String, CaseIterable, Identifiable {
        case all, mine, favorites, ann, crunchyroll
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return "الكل"
            case .mine: return "قائمتي"
            case .favorites: return "المفضلة"
            case .ann: return "ANN"
            case .crunchyroll: return "Crunchyroll"
            }
        }
    }

    /// Normalized titles of the user's works for matching.
    private var myTitles: [(title: String, favorite: Bool)] {
        store.entries
            .filter { !$0.isHiddenFromTracking }
            .flatMap { entry -> [(String, Bool)] in
                [entry.englishTitle, entry.title, entry.originalTitle]
                    .compactMap { $0 }
                    .map { (Self.normalize($0), entry.favorite) }
                    .filter { $0.0.count >= 4 }
            }
    }

    private func match(for item: NewsItem) -> Bool? {
        // true = favorite match, false = list match, nil = none
        let haystack = Self.normalize(item.title + " " + item.summary)
        var listMatch = false
        for candidate in myTitles where haystack.contains(candidate.title) {
            if candidate.favorite { return true }
            listMatch = true
        }
        return listMatch ? false : nil
    }

    private var visibleItems: [NewsItem] {
        var result = items
        switch filter {
        case .all:
            break
        case .mine:
            result = result.filter { match(for: $0) != nil }
        case .favorites:
            result = result.filter { match(for: $0) == true }
        case .ann:
            result = result.filter { $0.source == "Anime News Network" }
        case .crunchyroll:
            result = result.filter { $0.source == "Crunchyroll News" }
        }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            result = result.filter {
                $0.title.localizedCaseInsensitiveContains(query)
                    || $0.summary.localizedCaseInsensitiveContains(query)
            }
        }
        if filter == .all && query.isEmpty {
            // Personalized: favorites, then list, then the rest,
            // newest first inside each group.
            result = result.sorted { lhs, rhs in
                let l = match(for: lhs)
                let r = match(for: rhs)
                let lRank = l == true ? 0 : (l == false ? 1 : 2)
                let rRank = r == true ? 0 : (r == false ? 1 : 2)
                if lRank != rRank { return lRank < rRank }
                return (lhs.publishedAt ?? .distantPast)
                    > (rhs.publishedAt ?? .distantPast)
            }
        }
        return result
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("الفلتر", selection: $filter) {
                        ForEach(NewsFilter.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                }

                if loading && items.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("نجيب أخبار الأنمي…")
                            .foregroundColor(.secondary)
                    }
                } else if let message, items.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(message)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            Task { await load(force: true) }
                        } label: {
                            Label("حاول مرة أخرى", systemImage: "arrow.clockwise")
                                .font(.footnote.bold())
                        }
                    }
                } else if loaded && visibleItems.isEmpty {
                    Text(filter == .mine || filter == .favorites
                         ? "ما فيه أخبار جديدة عن أعمالك الحين. جرّب «الكل»."
                         : "ما فيه أخبار مطابقة.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                ForEach(visibleItems) { item in
                    newsCard(item)
                }

                Section {
                    Text("الأخبار من Anime News Network وCrunchyroll News عبر RSS، والعناوين والملخصات من المصدر نفسه. اضغط الخبر لقراءته كاملًا عند المصدر، و«ترجم للعربية» ترجمة آلية مجانية بحصة يومية محدودة.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .listStyle(.insetGrouped)
            .nexepBackground()
            .navigationTitle("أخبار الأنمي")
            .searchable(text: $searchText, prompt: "ابحث في الأخبار")
            .refreshable { await load(force: true) }
            .task { await load() }
        }
    }

    @ViewBuilder
    private func newsCard(_ item: NewsItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let imageURL = item.imageURL,
               let url = URL(string: imageURL.replacingOccurrences(of: "http://", with: "https://")) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        Color.secondary.opacity(0.12)
                    }
                }
                .frame(height: 170)
                .frame(maxWidth: .infinity)
                .clipped()
                .cornerRadius(12)
            }
            HStack(spacing: 8) {
                Text(item.source)
                    .font(.caption.bold())
                    .foregroundColor(Color.accentColor)
                if let date = item.publishedAt {
                    Text(Self.relativeFormatter.localizedString(
                        for: date, relativeTo: Date()))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if let matched = match(for: item) {
                    Label(
                        matched ? "من مفضلتك" : "من قائمتك",
                        systemImage: matched ? "heart.fill" : "bookmark.fill")
                        .font(.caption2.bold())
                        .foregroundColor(matched ? .pink : Color.accentColor)
                }
            }
            Text(item.title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if !item.summary.isEmpty {
                TranslatableText(
                    original: item.summary,
                    font: .subheadline,
                    lineLimit: 4)
                    .foregroundColor(.secondary)
            }
            if let url = item.url {
                Link(destination: url) {
                    Label("اقرأ الخبر عند المصدر", systemImage: "arrow.up.left.square")
                        .font(.footnote.bold())
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func load(force: Bool = false) async {
        guard !loading else { return }
        loading = true
        do {
            items = try await NewsService.shared.fetchNews(forceRefresh: force)
            message = nil
            loaded = true
        } catch {
            message = (error as? LocalizedError)?.errorDescription
                ?? "تعذّر جلب الأخبار الحين."
            loaded = true
        }
        loading = false
    }

    static func normalize(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.unitsStyle = .full
        return formatter
    }()
}
