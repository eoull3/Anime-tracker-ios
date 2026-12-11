import SwiftUI
import UniformTypeIdentifiers

// MARK: - Custom & shared lists (Nexep 2.9)
//
// Named local lists referencing library entries by UUID, saved
// in Documents/custom-lists.json (separate file, so old versions
// ignore it and nothing in the main list format changes).
// Sharing: text, a JSON file (entry snapshots without notes/
// ratings/sync internals), or a rendered image card. Importing a
// friend's list file merges its entries into the library
// (progress historical, never overwriting local data) and
// recreates the list pointing at the merged entries.

struct CustomList: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var entryIds: [UUID] = []
    var createdAt: Date = Date()
}

/// Shareable file format for one custom list.
struct SharedCustomList: Codable {
    var kind: String = "anitr-custom-list"
    var version: Int = 1
    var name: String
    var exportedAt: Date = Date()
    var entries: [AnimeEntry]
}

enum CustomListStore {
    private static var fileURL: URL {
        let documents = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return documents.appendingPathComponent("custom-lists.json")
    }

    static func load() -> [CustomList] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([CustomList].self, from: data)) ?? []
    }

    static func save(_ lists: [CustomList]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(lists) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }
}

struct CustomListsView: View {
    @EnvironmentObject private var store: Store

    @State private var lists: [CustomList] = []
    @State private var newListName = ""
    @State private var message: String?
    @State private var showingImporter = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    TextField("اسم قائمة جديدة، مثل: أفضل أنميات ٢٠٢٦", text: $newListName)
                    Button("أنشئ") {
                        createList()
                    }
                    .disabled(newListName.trimmingCharacters(
                        in: .whitespacesAndNewlines).isEmpty)
                }
                Button {
                    showingImporter = true
                } label: {
                    Label("استيراد قائمة صديق (ملف JSON)", systemImage: "square.and.arrow.down")
                }
                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("قوائمي المخصصة")
            } footer: {
                Text("القوائم محفوظة على جهازك. شارك أي قائمة كنص أو ملف أو بطاقة صورة، واستورد قائمة صديق فتندمج أعمالها في قائمتك بدون حذف أو تنزيل تقدمك.")
            }

            if lists.isEmpty {
                Section {
                    Text("ما عندك قوائم مخصصة للحين. أنشئ أول قائمة فوق.")
                        .foregroundColor(.secondary)
                }
            } else {
                Section {
                    ForEach(lists) { list in
                        NavigationLink {
                            CustomListDetailView(listId: list.id, lists: $lists)
                        } label: {
                            HStack {
                                Label(list.name, systemImage: "list.star")
                                Spacer()
                                Text("\(list.entryIds.count) عمل")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        lists.remove(atOffsets: offsets)
                        CustomListStore.save(lists)
                    }
                }
            }
        }
        .navigationTitle("القوائم المخصصة")
        .onAppear { lists = CustomListStore.load() }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.json]
        ) { result in
            handleImport(result)
        }
    }

    private func createList() {
        let name = newListName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        lists.append(CustomList(name: name))
        CustomListStore.save(lists)
        newListName = ""
        message = "أنشأنا قائمة «\(name)». افتحها وأضف أعمالًا من قائمتك."
    }

    private func handleImport(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else {
            message = "أُلغي الاستيراد."
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        guard let data = try? Data(contentsOf: url) else {
            message = "تعذّرت قراءة الملف."
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let shared = try? decoder.decode(SharedCustomList.self, from: data),
              shared.kind == "anitr-custom-list" else {
            message = "هذا الملف ليس قائمة Nexep مشتركة."
            return
        }
        var entryIds: [UUID] = []
        for entry in shared.entries {
            let merged = store.addOrUpdate(
                entry, source: .manual, historicalImport: true)
            if !entryIds.contains(merged.id) {
                entryIds.append(merged.id)
            }
        }
        let name = shared.name.isEmpty ? "قائمة صديق" : shared.name
        lists.append(CustomList(name: name, entryIds: entryIds))
        CustomListStore.save(lists)
        message = "استوردنا قائمة «\(name)» وفيها \(entryIds.count) عمل."
    }
}

private struct CustomListDetailView: View {
    let listId: UUID
    @Binding var lists: [CustomList]

    @EnvironmentObject private var store: Store
    @State private var showingPicker = false
    @State private var shareFileURL: URL?
    @State private var shareImage: Image?

    private var list: CustomList? {
        lists.first(where: { $0.id == listId })
    }

    private var entries: [AnimeEntry] {
        guard let list else { return [] }
        return list.entryIds.compactMap { store.entry(id: $0) }
    }

    var body: some View {
        Form {
            Section {
                if entries.isEmpty {
                    Text("القائمة فارغة. أضف أعمالًا من قائمتك.")
                        .foregroundColor(.secondary)
                }
                ForEach(entries) { entry in
                    NavigationLink {
                        EntryDetailView(entry: entry)
                    } label: {
                        HStack(spacing: 12) {
                            AnimePosterView(entry: entry, width: 40, height: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(2)
                                Text(entry.status.label)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    removeEntries(at: offsets)
                }
                Button {
                    showingPicker = true
                } label: {
                    Label("أضف من قائمتي", systemImage: "plus.circle.fill")
                }
            }

            Section("المشاركة") {
                ShareLink(item: shareText) {
                    Label("مشاركة كنص", systemImage: "text.quote")
                }
                if let shareFileURL {
                    ShareLink(item: shareFileURL) {
                        Label("مشاركة كملف (لاستيراد صديق)", systemImage: "doc.badge.arrow.up")
                    }
                } else {
                    Button {
                        shareFileURL = makeShareFile()
                    } label: {
                        Label("تجهيز ملف المشاركة", systemImage: "doc.badge.plus")
                    }
                }
                if let shareImage {
                    ShareLink(
                        item: shareImage,
                        preview: SharePreview(list?.name ?? "قائمة Nexep", image: shareImage)
                    ) {
                        Label("مشاركة بطاقة صورة", systemImage: "photo")
                    }
                } else {
                    Button {
                        shareImage = renderCard()
                    } label: {
                        Label("تجهيز بطاقة صورة", systemImage: "photo.badge.plus")
                    }
                }
            }
        }
        .navigationTitle(list?.name ?? "قائمة")
        .sheet(isPresented: $showingPicker) {
            entryPicker
        }
        .onChange(of: entries) { _ in
            shareFileURL = nil
            shareImage = nil
        }
    }

    private var shareText: String {
        var lines = ["\(list?.name ?? "قائمتي") — من Nexep"]
        for (index, entry) in entries.enumerated() {
            lines.append("\(index + 1). \(entry.title)")
        }
        return lines.joined(separator: "\n")
    }

    private func makeShareFile() -> URL? {
        let cleaned = entries.map { entry -> AnimeEntry in
            var copy = entry
            copy.notes = ""
            copy.rating = 0
            copy.lastSyncedStremioEpisodeNumbers = nil
            copy.lastStremioFingerprint = nil
            copy.lastAniListUploadFingerprint = nil
            copy.lastMALUploadFingerprint = nil
            copy.statusManuallySet = nil
            copy.matchManuallyCorrected = nil
            copy.reminderSnoozedUntil = nil
            copy.hiddenFromTracking = nil
            copy.manuallyRemovedEpisodeNumbers = nil
            return copy
        }
        let shared = SharedCustomList(name: list?.name ?? "قائمة", entries: cleaned)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(shared) else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("anitr-list-\(listId.uuidString).json")
        do {
            try data.write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }

    @MainActor
    private func renderCard() -> Image? {
        let card = CustomListShareCard(
            name: list?.name ?? "قائمتي",
            titles: entries.map(\.title),
            accent: Color(hex: store.accentColorHex) ?? Color.accentColor)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        guard let uiImage = renderer.uiImage else { return nil }
        return Image(uiImage: uiImage)
    }

    private func removeEntries(at offsets: IndexSet) {
        guard let index = lists.firstIndex(where: { $0.id == listId }) else { return }
        let current = entries
        let removedIds = offsets.map { current[$0].id }
        lists[index].entryIds.removeAll { removedIds.contains($0) }
        CustomListStore.save(lists)
    }

    private var entryPicker: some View {
        NavigationStack {
            List(store.visibleEntries) { entry in
                let included = list?.entryIds.contains(entry.id) == true
                Button {
                    toggle(entry)
                } label: {
                    HStack(spacing: 12) {
                        AnimePosterView(entry: entry, width: 36, height: 50)
                        Text(entry.title)
                            .foregroundColor(.primary)
                            .lineLimit(2)
                        Spacer()
                        Image(systemName: included
                            ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(included ? Color.accentColor : .secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("أضف من قائمتي")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { showingPicker = false }
                }
            }
        }
    }

    private func toggle(_ entry: AnimeEntry) {
        guard let index = lists.firstIndex(where: { $0.id == listId }) else { return }
        if lists[index].entryIds.contains(entry.id) {
            lists[index].entryIds.removeAll { $0 == entry.id }
        } else {
            lists[index].entryIds.append(entry.id)
        }
        CustomListStore.save(lists)
    }
}

/// Rendered share card for a custom list (no network posters, so
/// ImageRenderer output is deterministic).
private struct CustomListShareCard: View {
    let name: String
    let titles: [String]
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(name, systemImage: "list.star")
                .font(.title2.bold())
                .foregroundColor(.white)
            ForEach(Array(titles.prefix(10).enumerated()), id: \.offset) { pair in
                Text("\(pair.offset + 1). \(pair.element)")
                    .font(.headline)
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
            }
            if titles.count > 10 {
                Text("و\(titles.count - 10) عمل آخر…")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.8))
            }
            Spacer()
            Text("Nexep")
                .font(.headline.bold())
                .foregroundColor(.white.opacity(0.85))
        }
        .padding(28)
        .frame(width: 420, height: 560, alignment: .topLeading)
        .background(
            LinearGradient(
                colors: [accent, accent.opacity(0.55)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing))
        .environment(\.layoutDirection, .rightToLeft)
    }
}
