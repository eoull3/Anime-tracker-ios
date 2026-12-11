import SwiftUI
import UniformTypeIdentifiers

// MARK: - Comparison pair

private struct FriendPair: Identifiable {
    let mine: AnimeEntry
    let friend: AnimeEntry

    var id: UUID { friend.id }
}

// MARK: - Friends

struct FriendsView: View {
    @EnvironmentObject private var store: Store

    @State private var exportURL: URL?
    @State private var exportError: String?
    @State private var showingImporter = false
    @State private var importedEntries: [AnimeEntry]?
    @State private var importedAt: Date?
    @State private var importError: String?
    @State private var addedMessage: String?
    @State private var includeNotes = false
    @State private var includeRatings = false
    @State private var friendName = ""

    // MARK: Matching

    private func normalizedTitle(_ title: String) -> String {
        title.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Matches by TMDB id, then MAL id, then AniList id, then by
    /// normalized title / original title. When both entries carry the
    /// same kind of external id, that id decides the match, so two
    /// different shows that happen to share a title are not merged.
    private func isSameAnime(_ mine: AnimeEntry, _ friend: AnimeEntry) -> Bool {
        var hasSharedIdKind = false

        if let mineId = mine.tmdbId, let friendId = friend.tmdbId {
            if mineId == friendId { return true }
            hasSharedIdKind = true
        }
        if let mineId = mine.malId, let friendId = friend.malId {
            if mineId == friendId { return true }
            hasSharedIdKind = true
        }
        if let mineId = mine.anilistId, let friendId = friend.anilistId {
            if mineId == friendId { return true }
            hasSharedIdKind = true
        }
        if let mineId = mine.imdbId, let friendId = friend.imdbId, !mineId.isEmpty, !friendId.isEmpty {
            if mineId == friendId { return true }
            hasSharedIdKind = true
        }
        if let mineId = mine.stremioId, let friendId = friend.stremioId, !mineId.isEmpty, !friendId.isEmpty {
            if mineId == friendId { return true }
            hasSharedIdKind = true
        }
        if hasSharedIdKind { return false }

        let myTitles = Set([mine.title, mine.originalTitle, mine.englishTitle ?? ""].map(normalizedTitle))
            .subtracting([""])
        let friendTitles = Set([friend.title, friend.originalTitle, friend.englishTitle ?? ""].map(normalizedTitle))
            .subtracting([""])
        return !myTitles.isDisjoint(with: friendTitles)
    }

    private var sharedPairs: [FriendPair] {
        guard let importedEntries else { return [] }
        return importedEntries.compactMap { friend in
            guard let mine = store.entries.first(where: { isSameAnime($0, friend) }) else {
                return nil
            }
            return FriendPair(mine: mine, friend: friend)
        }
    }

    private var friendOnlyEntries: [AnimeEntry] {
        guard let importedEntries else { return [] }
        return importedEntries.filter { friend in
            !store.entries.contains { isSameAnime($0, friend) }
        }
    }

    private var mineOnlyEntries: [AnimeEntry] {
        guard let importedEntries else { return [] }
        return store.entries.filter { mine in
            !importedEntries.contains { isSameAnime(mine, $0) }
        }
    }

    // MARK: Body

    var body: some View {
        ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    introCard
                    exportSection
                    importSection
                    if importedEntries != nil {
                        comparisonSections
                    }
                }
                .padding()
            }
            .navigationTitle("الأصدقاء")
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.json]
            ) { result in
                handleImport(result)
            }
            .onAppear {
                if importedEntries == nil, let saved = store.savedFriendList {
                    importedEntries = saved.entries
                    importedAt = saved.exportedAt
                    friendName = saved.ownerName ?? ""
                }
            }
            .onChange(of: store.entries) { _ in
                // The prepared export file no longer matches the list.
                exportURL = nil
            }
    }

    // MARK: - Intro

    private var introCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "person.2.fill")
                .font(.title2)
                .foregroundColor(Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text("قارن قائمتك مع صديقك")
                    .font(.headline)
                Text("صدّر قائمتك ملفًا وأرسله لصديقك، أو استورد ملفه هنا عشان تشوف وش تشاهدونه معًا ووش عند كل واحد منكم.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.secondary.opacity(0.12))
        .cornerRadius(16)
    }

    // MARK: - Export

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("تصدير قائمتك")
                .font(.title3.bold())

            if store.entries.isEmpty {
                Text("قائمتك فارغة للحين، أضف أنميات أولًا عشان تقدر تصدّرها.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                Text("عندك \(store.entries.count) أنمي في قائمتك. التصدير آمن افتراضيًا: بدون ملاحظاتك الخاصة وتقييماتك، والمعرفات اللازمة للمطابقة فقط.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle("مشاركة ملاحظاتي الخاصة", isOn: $includeNotes)
                Toggle("مشاركة تقييماتي", isOn: $includeRatings)
                Text("عندك \(store.entries.count) أنمي في قائمتك. جهّز ملف المشاركة ثم أرسله لصديقك.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    prepareExport()
                } label: {
                    Label(
                        exportURL == nil ? "تجهيز ملف التصدير" : "إعادة تجهيز ملف التصدير",
                        systemImage: "square.and.arrow.up"
                    )
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .cornerRadius(14)
                }
                .buttonStyle(.plain)

                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("مشاركة anitr-list.json", systemImage: "paperplane.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.secondary.opacity(0.18))
                            .foregroundColor(.primary)
                            .cornerRadius(14)
                    }
                }
            }

            if let exportError {
                Label(exportError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func prepareExport() {
        exportError = nil
        guard let data = store.exportData(includeNotes: includeNotes, includeRatings: includeRatings) else {
            exportURL = nil
            exportError = "تعذّر تجهيز ملف التصدير. جرّب مرة ثانية."
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("anitr-list.json")
        do {
            try data.write(to: url, options: [.atomic])
            exportURL = url
        } catch {
            exportURL = nil
            exportError = "تعذّر حفظ ملف التصدير على الجهاز. جرّب مرة ثانية."
        }
    }

    // MARK: - Import

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("استيراد قائمة صديق")
                .font(.title3.bold())

            Text("اختر ملف JSON اللي أرسله لك صديقك من Anitr، وبتظهر المقارنة تحت على طول. الاستيراد ما يغيّر قائمتك.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("اسم صديقك (اختياري)", text: $friendName)
                .textFieldStyle(.roundedBorder)

            Button {
                showingImporter = true
            } label: {
                Label("اختيار ملف صديقك", systemImage: "square.and.arrow.down")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.secondary.opacity(0.18))
                    .foregroundColor(.primary)
                    .cornerRadius(14)
            }
            .buttonStyle(.plain)

            if let importedEntries {
                HStack(spacing: 8) {
                    Label(
                        "استُوردت قائمة فيها \(importedEntries.count) أنمي.",
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.footnote)
                    .foregroundColor(.green)
                    Spacer()
                    Button("مسح المقارنة", role: .destructive) {
                        self.importedEntries = nil
                        importedAt = nil
                        addedMessage = nil
                        store.clearFriendList()
                    }
                    .font(.footnote)
                }
                if !friendName.isEmpty {
                    Text("قائمة: \(friendName)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if let importedAt {
                    Text("تاريخ تصدير ملف صديقك: \(Self.dateFormatter.string(from: importedAt))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            if let addedMessage {
                Label(addedMessage, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundColor(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let importError {
                Label(importError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        importError = nil
        switch result {
        case .failure:
            importError = "تعذّر فتح الملف. تأكد إنك اخترت ملف JSON صحيح وجرّب مرة ثانية."
        case .success(let url):
            let isScoped = url.startAccessingSecurityScopedResource()
            defer {
                if isScoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            guard let data = try? Data(contentsOf: url) else {
                importError = "تعذّرت قراءة الملف. جرّب تنزيله من جديد أو اختر ملفًا ثانيًا."
                return
            }
            guard let decoded = Self.decodeImportedList(from: data) else {
                importError = "هذا الملف ما يبدو قائمة Anitr صالحة. اطلب من صديقك يصدّر قائمته من جديد."
                return
            }
            guard !decoded.entries.isEmpty else {
                importError = "قائمة صديقك فارغة، ما فيها أنميات للمقارنة."
                return
            }
            importedEntries = decoded.entries
            importedAt = decoded.exportedAt
            addedMessage = nil
            let name = friendName.trimmingCharacters(in: .whitespacesAndNewlines)
            store.saveFriendList(SharedListExport(
                version: 1,
                exportedAt: decoded.exportedAt ?? Date(),
                entries: decoded.entries,
                ownerName: name.isEmpty ? decoded.ownerName : name
            ))
        }
    }

    /// Decodes a `SharedListExport`, falling back to a bare
    /// `[AnimeEntry]` array. Both ISO8601 and the default date
    /// strategy are tried so older exports still import.
    private static func decodeImportedList(
        from data: Data
    ) -> (entries: [AnimeEntry], exportedAt: Date?, ownerName: String?)? {
        for strategy in [JSONDecoder.DateDecodingStrategy.iso8601, .deferredToDate] {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = strategy
            if let export = try? decoder.decode(SharedListExport.self, from: data) {
                return (export.entries, export.exportedAt, export.ownerName)
            }
            if let entries = try? decoder.decode([AnimeEntry].self, from: data) {
                return (entries, nil, nil)
            }
        }
        return nil
    }

    // MARK: - Comparison

    private var comparisonSections: some View {
        VStack(alignment: .leading, spacing: 20) {
            comparisonSection(
                title: "تشاهدانه معًا",
                systemImage: "person.2.fill",
                isEmpty: sharedPairs.isEmpty,
                emptyText: "ما عندكم أنميات مشتركة للحين."
            ) {
                ForEach(sharedPairs) { pair in
                    sharedRow(pair)
                }
            }

            comparisonSection(
                title: "عنده وليس عندك",
                systemImage: "sparkles",
                isEmpty: friendOnlyEntries.isEmpty,
                emptyText: "ما عنده شي جديد عليك، قائمتك مغطية كل اللي عنده."
            ) {
                ForEach(friendOnlyEntries) { entry in
                    friendOnlyRow(entry)
                }
            }

            comparisonSection(
                title: "عندك وليس عنده",
                systemImage: "bookmark.fill",
                isEmpty: mineOnlyEntries.isEmpty,
                emptyText: "ما عندك شي مو عنده، كل قائمتك مشتركة معه."
            ) {
                ForEach(mineOnlyEntries) { entry in
                    entryRow(entry, caption: "تقدمك: \(progressText(for: entry))")
                }
            }
        }
    }

    private func comparisonSection<Content: View>(
        title: String,
        systemImage: String,
        isEmpty: Bool,
        emptyText: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage)
                .font(.title3.bold())
                .foregroundColor(Color.accentColor)

            if isEmpty {
                Text(emptyText)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.secondary.opacity(0.10))
                    .cornerRadius(16)
            } else {
                VStack(spacing: 10) {
                    content()
                }
            }
        }
    }

    private func progressText(for entry: AnimeEntry) -> String {
        if entry.totalEpisodes > 0 {
            return "\(entry.watchedEpisodes) / \(entry.totalEpisodes) حلقة"
        }
        return "\(entry.watchedEpisodes) حلقة"
    }

    private func sharedRow(_ pair: FriendPair) -> some View {
        HStack(spacing: 12) {
            friendPoster(pair.friend)
            VStack(alignment: .leading, spacing: 5) {
                Text(pair.friend.title)
                    .font(.headline)
                    .lineLimit(2)
                Text("أنت: \(progressText(for: pair.mine)) • \(pair.mine.status.shortLabel)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("صديقك: \(progressText(for: pair.friend)) • \(pair.friend.status.shortLabel)")
                    .font(.caption)
                    .foregroundColor(Color.accentColor)
            }
            Spacer()
        }
        .padding(12)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(16)
    }

    private func friendOnlyRow(_ entry: AnimeEntry) -> some View {
        HStack(spacing: 12) {
            friendPoster(entry)
            VStack(alignment: .leading, spacing: 5) {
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
                    Text("تقدمه: \(progressText(for: entry))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if entry.rating > 0 {
                    Label(
                        "تقييمه \(String(format: "%.1f", entry.rating))",
                        systemImage: "star.fill"
                    )
                    .font(.caption)
                    .foregroundColor(.yellow)
                }
            }
            Spacer()
            Button {
                addToMyList(entry)
            } label: {
                Label("إضافة", systemImage: "plus")
                    .font(.footnote.bold())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("إضافة \(entry.title) إلى قائمتك")
        }
        .padding(12)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(16)
    }

    private func entryRow(_ entry: AnimeEntry, caption: String) -> some View {
        HStack(spacing: 12) {
            friendPoster(entry)
            VStack(alignment: .leading, spacing: 5) {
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
                    Text(caption)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
        }
        .padding(12)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(16)
    }

    private func friendPoster(_ entry: AnimeEntry) -> some View {
        AsyncImage(url: entry.posterURL) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            case .failure:
                friendPosterPlaceholder
            case .empty:
                ZStack {
                    friendPosterPlaceholder
                    ProgressView()
                }
            @unknown default:
                friendPosterPlaceholder
            }
        }
        .frame(width: 54, height: 78)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var friendPosterPlaceholder: some View {
        ZStack {
            Color.accentColor.opacity(0.18)
            Image(systemName: "photo")
                .foregroundColor(Color.accentColor)
        }
    }

    /// Copies the friend's entry into my list with a fresh id and
    /// without their rating, notes or favorite flag. Their watched
    /// progress and status are kept, per the shared-list contract.
    private func addToMyList(_ friendEntry: AnimeEntry) {
        var copy = friendEntry
        copy.id = UUID()
        copy.rating = 0
        copy.notes = ""
        copy.favorite = false
        store.addOrUpdate(copy, historicalImport: true)
        addedMessage = "أُضيف «\(friendEntry.title)» إلى قائمتك، وصار ضمن اللي تشاهدانه معًا."
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}
