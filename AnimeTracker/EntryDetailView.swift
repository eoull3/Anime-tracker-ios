import SwiftUI

struct EntryDetailView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var entry: AnimeEntry
    @State private var showingDeleteConfirmation = false
    @State private var didDelete = false

    init(entry: AnimeEntry) {
        _entry = State(initialValue: entry)
    }

    var body: some View {
        Form {
            headerSection
            trackingSection
            ratingSection
            if !entry.overview.isEmpty || !entry.genres.isEmpty {
                aboutSection
            }
            notesSection
            deleteSection
        }
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: entry) { newValue in
            guard !didDelete else { return }
            store.update(newValue)
        }
        .onDisappear {
            guard !didDelete else { return }
            store.update(entry)
        }
        .confirmationDialog(
            "حذف «\(entry.title)» من قائمتك؟",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("حذف", role: .destructive) {
                didDelete = true
                store.delete(entry)
                dismiss()
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("سيُحذف تتبّعك وتقييمك وملاحظاتك لهذا الأنمي من هذا الجهاز.")
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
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
                .frame(width: 92, height: 132)
                .clipShape(RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.title)
                        .font(.headline)
                    if !entry.originalTitle.isEmpty, entry.originalTitle != entry.title {
                        Text(entry.originalTitle)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    Label(entry.status.label, systemImage: entry.status.systemImage)
                        .font(.caption)
                        .foregroundColor(.purple)
                    if entry.totalEpisodes > 0 {
                        ProgressView(value: entry.progressFraction)
                            .tint(.purple)
                        Text("شاهدت \(entry.watchedEpisodes) من \(entry.totalEpisodes) حلقة")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if let lastWatched = entry.lastWatched {
                        Text("آخر مشاهدة: \(Self.dateFormatter.string(from: lastWatched))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var trackingSection: some View {
        Section("التتبّع") {
            Picker("الحالة", selection: $entry.status) {
                ForEach(WatchStatus.allCases) { status in
                    Label(status.label, systemImage: status.systemImage)
                        .tag(status)
                }
            }

            Stepper(
                "الحلقات المشاهدة: \(entry.watchedEpisodes)",
                value: $entry.watchedEpisodes,
                in: 0...(entry.totalEpisodes > 0 ? entry.totalEpisodes : 10000)
            )
            .onChange(of: entry.watchedEpisodes) { watched in
                if entry.totalEpisodes > 0, watched >= entry.totalEpisodes {
                    entry.status = .completed
                } else if watched > 0, entry.status == .plan {
                    entry.status = .watching
                }
                if watched > 0 {
                    entry.lastWatched = Date()
                }
            }

            Stepper(
                "إجمالي الحلقات: \(entry.totalEpisodes)",
                value: $entry.totalEpisodes,
                in: 0...10000
            )
            .onChange(of: entry.totalEpisodes) { total in
                if total > 0, entry.watchedEpisodes > total {
                    entry.watchedEpisodes = total
                }
            }

            Toggle(isOn: $entry.favorite) {
                Label("في المفضلة", systemImage: entry.favorite ? "heart.fill" : "heart")
                    .foregroundColor(entry.favorite ? .pink : .primary)
            }
            .tint(.pink)
        }
    }

    private var ratingSection: some View {
        Section("تقييمك") {
            HStack {
                Image(systemName: "star.fill")
                    .foregroundColor(.yellow)
                Slider(value: $entry.rating, in: 0...10, step: 0.5)
                    .tint(.yellow)
                Text(entry.rating > 0 ? String(format: "%.1f", entry.rating) : "—")
                    .font(.headline)
                    .frame(width: 44)
            }
            Stepper(
                "التقييم من 10: \(String(format: "%.1f", entry.rating))",
                value: $entry.rating,
                in: 0...10,
                step: 0.5
            )
            if entry.rating > 0 {
                Button("مسح التقييم", role: .destructive) {
                    entry.rating = 0
                }
            }
        }
    }

    private var aboutSection: some View {
        Section("نبذة") {
            if !entry.genres.isEmpty {
                Text(entry.genres.joined(separator: " • "))
                    .font(.subheadline)
                    .foregroundColor(.purple)
            }
            if !entry.overview.isEmpty {
                Text(entry.overview)
                    .font(.body)
            }
        }
    }

    private var notesSection: some View {
        Section("ملاحظاتك") {
            TextEditor(text: $entry.notes)
                .frame(minHeight: 100)
        }
    }

    private var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                showingDeleteConfirmation = true
            } label: {
                Label("حذف من قائمتي", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var posterPlaceholder: some View {
        ZStack {
            Color.purple.opacity(0.18)
            Image(systemName: "photo")
                .foregroundColor(.purple)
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
