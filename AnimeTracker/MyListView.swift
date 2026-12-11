import SwiftUI

struct MyListView: View {
    @EnvironmentObject private var store: Store
    @State private var searchText = ""
    @State private var selectedStatus: WatchStatus?

    private var filteredEntries: [AnimeEntry] {
        store.entries.filter { entry in
            if let selectedStatus, entry.status != selectedStatus {
                return false
            }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.isEmpty {
                let matchesTitle = entry.title.localizedCaseInsensitiveContains(query)
                let matchesOriginal = entry.originalTitle.localizedCaseInsensitiveContains(query)
                if !matchesTitle && !matchesOriginal {
                    return false
                }
            }
            return true
        }
    }

    private var totalWatchedEpisodes: Int {
        store.entries.reduce(0) { $0 + $1.watchedEpisodes }
    }

    private var favoritesCount: Int {
        store.entries.filter { $0.favorite }.count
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
            .navigationTitle("متابعة أنمي")
            .searchable(text: $searchText, prompt: "ابحث في قائمتك")
        }
    }

    // MARK: - Sections

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "tv")
                .font(.system(size: 56))
                .foregroundColor(.purple)
            Text("قائمتك فارغة")
                .font(.title3.bold())
            Text("اكتشف أنمي جديدًا وأضفه من تبويب «اكتشف»، أو اربط حساب Stremio من الإعدادات لمزامنة مكتبتك.")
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
    }

    private var listContent: some View {
        List {
            Section {
                statsHeader
                statusChips
            }
            .listRowSeparator(.hidden)

            if filteredEntries.isEmpty {
                Section {
                    Text("لا توجد نتائج مطابقة.")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                }
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(filteredEntries) { entry in
                        NavigationLink {
                            EntryDetailView(entry: entry)
                        } label: {
                            EntryRow(entry: entry)
                        }
                    }
                    .onDelete { offsets in
                        store.delete(atOffsets: offsets, in: filteredEntries)
                    }
                }
            }
        }
        .listStyle(.plain)
        .refreshable {
            await store.syncStremio()
        }
    }

    private var statsHeader: some View {
        HStack(spacing: 12) {
            statBox(value: store.entries.count, label: "أنمي في القائمة", systemImage: "rectangle.stack.fill")
            statBox(value: totalWatchedEpisodes, label: "حلقة شاهدتها", systemImage: "play.rectangle.fill")
            statBox(value: favoritesCount, label: "في المفضلة", systemImage: "heart.fill")
        }
        .padding(.vertical, 4)
    }

    private func statBox(value: Int, label: String, systemImage: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
                .foregroundColor(.purple)
            Text("\(value)")
                .font(.headline)
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.purple.opacity(0.12))
        .cornerRadius(12)
    }

    private var statusChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: "الكل", systemImage: "square.grid.2x2.fill", isSelected: selectedStatus == nil) {
                    selectedStatus = nil
                }
                ForEach(WatchStatus.allCases) { status in
                    chip(title: status.label, systemImage: status.systemImage, isSelected: selectedStatus == status) {
                        selectedStatus = status
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func chip(title: String, systemImage: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(isSelected ? .bold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isSelected ? Color.purple : Color.secondary.opacity(0.18))
                .foregroundColor(isSelected ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Row

private struct EntryRow: View {
    @EnvironmentObject private var store: Store
    let entry: AnimeEntry

    private var isFinished: Bool {
        entry.totalEpisodes > 0 && entry.watchedEpisodes >= entry.totalEpisodes
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            poster

            VStack(alignment: .leading, spacing: 6) {
                Text(entry.title)
                    .font(.headline)
                    .lineLimit(2)

                Label(entry.status.label, systemImage: entry.status.systemImage)
                    .font(.caption)
                    .foregroundColor(.purple)

                if entry.totalEpisodes > 0 {
                    ProgressView(value: entry.progressFraction)
                        .tint(.purple)
                    Text("شاهدت \(entry.watchedEpisodes) من \(entry.totalEpisodes) حلقة")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("شاهدت \(entry.watchedEpisodes) حلقة")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                if entry.rating > 0 {
                    Label(String(format: "%.1f", entry.rating), systemImage: "star.fill")
                        .font(.caption)
                        .foregroundColor(.yellow)
                }
            }

            Spacer()

            VStack(spacing: 10) {
                Button {
                    store.toggleFavorite(entry)
                } label: {
                    Image(systemName: entry.favorite ? "heart.fill" : "heart")
                        .foregroundColor(entry.favorite ? .pink : .secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(entry.favorite ? "إزالة من المفضلة" : "إضافة إلى المفضلة")

                Button {
                    store.incrementEpisode(entry)
                } label: {
                    Text("+1")
                        .font(.footnote.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(isFinished ? Color.secondary.opacity(0.25) : Color.purple)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(.borderless)
                .disabled(isFinished)
                .accessibilityLabel("إضافة حلقة مشاهدة")
            }
        }
        .padding(.vertical, 4)
    }

    private var poster: some View {
        AsyncImage(url: entry.posterURL) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            case .failure:
                posterPlaceholder
            case .empty:
                ZStack {
                    posterPlaceholder
                    ProgressView()
                }
            @unknown default:
                posterPlaceholder
            }
        }
        .frame(width: 62, height: 90)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var posterPlaceholder: some View {
        ZStack {
            Color.purple.opacity(0.18)
            Image(systemName: "photo")
                .foregroundColor(.purple)
        }
    }
}
