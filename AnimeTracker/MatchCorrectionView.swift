import SwiftUI

/// Lets the user re-link an entry to the correct TMDB show when the
/// automatic match picked the wrong anime. Progress, rating, notes
/// and watch history are preserved by `Store.correctMatch`.
struct MatchCorrectionView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    let entry: AnimeEntry

    @State private var query: String
    @State private var results: [TMDBShow] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var errorMessage: String?
    @State private var pendingShow: TMDBShow?
    @State private var applyingShowId: Int?

    private let tmdbService = TMDBService()

    init(entry: AnimeEntry) {
        self.entry = entry
        let initialQuery = entry.originalTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
        _query = State(initialValue: initialQuery.isEmpty ? entry.title : entry.originalTitle)
    }

    var body: some View {
        Group {
            if !store.hasTMDBKey {
                missingKeyState
            } else {
                content
            }
        }
        .navigationTitle("تصحيح المطابقة")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if store.hasTMDBKey, !hasSearched {
                await runSearch()
            }
        }
        .confirmationDialog(
            confirmationTitle,
            isPresented: Binding(
                get: { pendingShow != nil },
                set: { if !$0 { pendingShow = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("تأكيد الربط") {
                if let pendingShow {
                    let show = pendingShow
                    self.pendingShow = nil
                    Task { await apply(show) }
                }
            }
            Button("إلغاء", role: .cancel) {
                pendingShow = nil
            }
        } message: {
            Text("بيتغيّر ربط الأنمي وبياناته (العنوان والملصق وعدد الحلقات)، لكن تقدمك وتقييمك وملاحظاتك وسجل مشاهدتك تبقى كما هي.")
        }
    }

    private var confirmationTitle: String {
        if let pendingShow {
            return "ربط «\(entry.title)» بـ «\(pendingShow.displayTitle)»؟"
        }
        return "تأكيد الربط؟"
    }

    // MARK: - Missing key

    private var missingKeyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "key.fill")
                .font(.system(size: 48))
                .foregroundColor(Color.accentColor)
            Text("يلزم مفتاح TMDB API")
                .font(.title3.bold())
            Text("لتصحيح مطابقة الأنمي والبحث في TMDB، أضف مفتاح TMDB API الخاص بك من تبويب «الإعدادات»، ثم ارجع هنا. المفتاح يُحفظ على جهازك فقط.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 32)
    }

    // MARK: - Content

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                currentEntryCard
                preservedNote
                searchBar
                resultsSection
            }
            .padding()
        }
    }

    private var currentEntryCard: some View {
        HStack(spacing: 14) {
            AsyncImage(url: entry.posterURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                case .failure:
                    matchPosterPlaceholder
                case .empty:
                    ZStack {
                        matchPosterPlaceholder
                        ProgressView()
                    }
                @unknown default:
                    matchPosterPlaceholder
                }
            }
            .frame(width: 64, height: 92)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 5) {
                Text("الربط الحالي")
                    .font(.caption.bold())
                    .foregroundColor(Color.accentColor)
                Text(entry.title)
                    .font(.headline)
                    .lineLimit(2)
                if !entry.originalTitle.isEmpty, entry.originalTitle != entry.title {
                    Text(entry.originalTitle)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                if entry.totalEpisodes > 0 {
                    Text("شاهدت \(entry.watchedEpisodes) من \(entry.totalEpisodes) حلقة")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else if entry.watchedEpisodes > 0 {
                    Text("شاهدت \(entry.watchedEpisodes) حلقة")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()
        }
        .padding(14)
        .background(Color.secondary.opacity(0.12))
        .cornerRadius(16)
    }

    private var preservedNote: some View {
        Label(
            "اختر الأنمي الصحيح من النتائج. تقدمك وتقييمك وملاحظاتك وسجل مشاهدتك ما تتغيّر، بس بيانات الأنمي المرتبط.",
            systemImage: "info.circle.fill"
        )
        .font(.footnote)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                TextField("ابحث عن الأنمي الصحيح", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit {
                        Task { await runSearch() }
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("مسح البحث")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(Color.secondary.opacity(0.14))
            .cornerRadius(12)

            Button {
                Task { await runSearch() }
            } label: {
                if isSearching {
                    ProgressView()
                        .frame(width: 52)
                } else {
                    Text("بحث")
                        .font(.headline)
                        .frame(width: 52)
                }
            }
            .padding(.vertical, 11)
            .background(Color.accentColor)
            .foregroundColor(.white)
            .cornerRadius(12)
            .buttonStyle(.plain)
            .disabled(isSearching || applyingShowId != nil
                      || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(
                query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1
            )
        }
    }

    // MARK: - Results

    private var resultsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("نتائج TMDB")
                .font(.title3.bold())

            if isSearching && results.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("جارٍ البحث في TMDB…")
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundColor(.orange)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button("إعادة المحاولة") {
                        Task { await runSearch() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.accentColor)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else if hasSearched && results.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2)
                        .foregroundColor(Color.accentColor)
                    Text("لا توجد نتائج لهذا البحث.")
                        .font(.subheadline.weight(.semibold))
                    Text("جرّب العنوان الأصلي أو اسمًا أقصر، وتأكد من الإملاء.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                VStack(spacing: 10) {
                    ForEach(results) { show in
                        resultRow(show)
                    }
                }
            }
        }
    }

    private func resultRow(_ show: TMDBShow) -> some View {
        let isCurrentMatch = entry.tmdbId == show.id
        let isApplying = applyingShowId == show.id
        return Button {
            pendingShow = show
        } label: {
            HStack(spacing: 12) {
                AsyncImage(url: show.posterURL) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    case .failure:
                        matchPosterPlaceholder
                    case .empty:
                        ZStack {
                            matchPosterPlaceholder
                            ProgressView()
                        }
                    @unknown default:
                        matchPosterPlaceholder
                    }
                }
                .frame(width: 54, height: 78)
                .clipShape(RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 5) {
                    Text(show.displayTitle)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let originalName = show.originalName,
                       !originalName.isEmpty,
                       originalName != show.displayTitle {
                        Text(originalName)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        if let year = show.year {
                            Text(year)
                        }
                        if let voteAverage = show.voteAverage, voteAverage > 0 {
                            Label(
                                String(format: "%.1f", voteAverage),
                                systemImage: "star.fill"
                            )
                            .foregroundColor(.yellow)
                        }
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                }

                Spacer()

                if isApplying {
                    ProgressView()
                } else if isCurrentMatch {
                    Label("الربط الحالي", systemImage: "checkmark.circle.fill")
                        .font(.caption.bold())
                        .foregroundColor(.green)
                } else {
                    Image(systemName: "link")
                        .foregroundColor(Color.accentColor)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(isCurrentMatch ? 0.16 : 0.10))
            .cornerRadius(16)
        }
        .buttonStyle(.plain)
        .disabled(isCurrentMatch || applyingShowId != nil || isSearching)
        .accessibilityLabel(
            isCurrentMatch
                ? "\(show.displayTitle)، الربط الحالي"
                : "ربط الأنمي بـ \(show.displayTitle)"
        )
    }

    private var matchPosterPlaceholder: some View {
        ZStack {
            Color.accentColor.opacity(0.18)
            Image(systemName: "photo")
                .foregroundColor(Color.accentColor)
        }
    }

    // MARK: - Actions

    @MainActor
    private func runSearch() async {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard store.hasTMDBKey, !trimmedQuery.isEmpty, !isSearching else { return }
        isSearching = true
        errorMessage = nil
        defer { isSearching = false }
        do {
            let response = try await tmdbService.searchAnime(
                apiKey: store.tmdbApiKey,
                query: trimmedQuery,
                page: 1
            )
            results = response.results
            hasSearched = true
        } catch {
            hasSearched = true
            results = []
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "تعذّر البحث في TMDB. تأكد من اتصالك ومفتاح API وجرّب مرة ثانية."
        }
    }

    @MainActor
    private func apply(_ show: TMDBShow) async {
        guard applyingShowId == nil else { return }
        applyingShowId = show.id
        errorMessage = nil
        defer { applyingShowId = nil }

        // Details enrich the corrected entry (episode count, genres);
        // if the fetch fails, the correction still goes through with
        // the search-result data alone.
        let details = try? await tmdbService.details(
            apiKey: store.tmdbApiKey,
            id: show.id
        )
        await store.correctMatch(entryId: entry.id, show: show, details: details)
        dismiss()
    }
}
