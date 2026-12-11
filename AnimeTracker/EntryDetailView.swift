import SwiftUI

struct EntryDetailView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var entry: AnimeEntry
    @State private var showingDeleteConfirmation = false
    @State private var showingMatchCorrection = false
    @State private var didDelete = false

    init(entry: AnimeEntry) {
        _entry = State(initialValue: entry)
    }

    var body: some View {
        Form {
            headerSection
            nextEpisodeSection
            episodeGridSection
            trackingSection
            ratingSection
            if !entry.overview.isEmpty || !entry.genres.isEmpty {
                aboutSection
            }
            historySection
            notesSection
            matchSection
            deleteSection
        }
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.entries) { _ in
            if let fresh = store.entry(id: entry.id), fresh != entry {
                entry = fresh
            }
        }
        .sheet(isPresented: $showingMatchCorrection) {
            NavigationStack {
                MatchCorrectionView(entry: entry)
            }
        }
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
                    if entry.hiddenFromTracking == true {
                        Label("مخفي من التتبع", systemImage: "eye.slash.fill")
                            .font(.caption.bold())
                            .foregroundColor(.gray)
                    }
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
        Section {
            Picker("الحالة", selection: $entry.status) {
                ForEach(WatchStatus.allCases) { status in
                    Label(status.label, systemImage: status.systemImage)
                        .tag(status)
                }
            }
            .onChange(of: entry.status) { _ in
                // Hand-picked status: sync must not overwrite it.
                entry.statusManuallySet = true
            }

            if entry.statusManuallySet == true {
                HStack {
                    Label("الحالة مضبوطة يدويًا، المزامنة ما تغيّرها", systemImage: "hand.raised.fill")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("إعادة الحالة تلقائية") {
                        store.resetStatusToAutomatic(entry)
                    }
                    .font(.footnote)
                }
            }

            Stepper(
                "الحلقات المشاهدة: \(entry.watchedEpisodes)",
                value: watchedCountBinding,
                in: 0...(entry.totalEpisodes > 0 ? entry.totalEpisodes : 10000)
            )
            Text("تنزيل التقدم يدويًا يثبت: المزامنة تضيف الحلقات الجديدة فقط فوق تصحيحك، ما ترجع الرقم القديم.")
                .font(.caption)
                .foregroundColor(.secondary)

            Stepper(
                "إجمالي الحلقات: \(entry.totalEpisodes)",
                value: $entry.totalEpisodes,
                in: 0...10000
            )
            .onChange(of: entry.totalEpisodes) { _ in
                entry.normalizeProgress()
            }

            Toggle(isOn: $entry.favorite) {
                Label("في المفضلة", systemImage: entry.favorite ? "heart.fill" : "heart")
                    .foregroundColor(entry.favorite ? .pink : .primary)
            }
            .tint(.pink)

            Button {
                store.setHidden(entry, hidden: entry.hiddenFromTracking != true)
            } label: {
                if entry.hiddenFromTracking == true {
                    Label("إلغاء الإخفاء من التتبع", systemImage: "eye.fill")
                } else {
                    Label("إخفاء من التتبع", systemImage: "eye.slash.fill")
                }
            }
            Text("المخفي ما يظهر في الرئيسية والجدول وقائمتك (إلا في فلتر «مخفي»)، وما توصلك تنبيهات عنه. تقدمك وتقييمك وملاحظاتك تبقى محفوظة.")
                .font(.caption)
                .foregroundColor(.secondary)
        } header: {
            Text("التتبّع")
        }
    }

    /// Stepper binding over the exact watched set: increasing adds
    /// the smallest unwatched episodes, decreasing removes the
    /// highest watched ones. Gaps elsewhere are preserved.
    private var watchedCountBinding: Binding<Int> {
        Binding(
            get: { entry.watchedEpisodes },
            set: { newCount in
                var set = entry.watchedSet
                if newCount > set.count {
                    var episode = 1
                    while set.count < newCount {
                        if !set.contains(episode) {
                            set.insert(episode)
                        }
                        episode += 1
                    }
                } else if newCount < set.count {
                    for episode in set.sorted().reversed() where set.count > newCount {
                        set.remove(episode)
                    }
                }
                entry.setWatchedSet(set)
                if newCount > 0 {
                    entry.lastWatched = Date()
                }
                if entry.totalEpisodes > 0,
                   (1...entry.totalEpisodes).allSatisfy({ set.contains($0) }) {
                    entry.status = .completed
                }
            }
        )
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

    // MARK: - Next episode

    private var nextEpisodeSection: some View {
        Section("الحلقة الجاية") {
            if entry.isFinished {
                Label("أنهيت كل الحلقات 🎉", systemImage: "checkmark.seal.fill")
                    .foregroundColor(.green)
                StremioPlayButton(entry: entry)
            } else {
                HStack {
                    Label("آخر حلقة شاهدتها", systemImage: "eye.fill")
                    Spacer()
                    Text(entry.lastWatchedEpisode.map { "\($0)" } ?? "لسى ما بدأت")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Label("الحلقة التالية", systemImage: "play.circle.fill")
                        .foregroundColor(.purple)
                    Spacer()
                    Text("\(entry.nextEpisodeToWatch ?? 0)")
                        .font(.headline)
                }
                Text(nextEpisodeStatusText)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                StremioPlayButton(entry: entry)
                if let reason = store.incrementBlockReason(for: entry) {
                    Label(reason, systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    Button {
                        store.incrementEpisode(entry)
                    } label: {
                        Label("شاهدت حلقة ✓", systemImage: "plus.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    if entry.totalEpisodes == 0 {
                        Text("عدد الحلقات الكلي غير معروف، فالتسجيل مفتوح بدون سقف.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    private var nextEpisodeStatusText: String {
        let next = entry.nextEpisodeToWatch ?? entry.watchedEpisodes + 1
        if let airDate = entry.nextEpisodeAirDate {
            let date = Self.dateFormatter.string(from: airDate)
            return airDate > Date()
                ? "لسى ما نزلت، موعد نزولها \(date)."
                : "نزلت بتاريخ \(date) وجاهزة للمشاهدة."
        }
        if entry.totalEpisodes > 0 {
            return next <= entry.totalEpisodes
                ? "الحلقة \(next) نازلة وجاهزة للمشاهدة."
                : "بانتظار نزول حلقات جديدة."
        }
        return "عدد الحلقات الكلي غير معروف للحين."
    }

    // MARK: - Episode grid

    private var gridEpisodeCount: Int {
        if entry.totalEpisodes > 0 { return entry.totalEpisodes }
        return max((entry.watchedSet.max() ?? 0) + 12, 12)
    }

    private var episodeGridSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 46), spacing: 8)], spacing: 8) {
                ForEach(1...gridEpisodeCount, id: \.self) { episode in
                    episodeCell(episode)
                }
            }
            .padding(.vertical, 4)
            Text("اضغط أي حلقة لتعليمها مشاهدة أو إلغائها وحدها. الفجوات تنحفظ: مشاهدة ١ و٢ و٥ تعني الحلقة الجاية ٣.")
                .font(.caption)
                .foregroundColor(.secondary)
        } header: {
            Text("الحلقات")
        }
    }

    private func episodeCell(_ episode: Int) -> some View {
        let watched = entry.watchedSet.contains(episode)
        let isNext = episode == entry.nextEpisodeToWatch
        return Button {
            store.toggleEpisode(entry, episode: episode)
        } label: {
            Text("\(episode)")
                .font(.footnote.weight(isNext || watched ? .bold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(
                    watched ? Color.purple
                        : (isNext ? Color.purple.opacity(0.35) : Color.secondary.opacity(0.14))
                )
                .foregroundColor(watched || isNext ? .white : .secondary)
                .cornerRadius(10)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(isNext ? Color.purple : Color.clear, lineWidth: 1.5)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            watched ? "الحلقة \(episode) مشاهدة"
                : (isNext ? "الحلقة \(episode) التالية" : "الحلقة \(episode) لم تشاهد بعد")
        )
    }

    // MARK: - Watch history

    private var historySection: some View {
        Section("سجل المشاهدة") {
            let events = store.events(for: entry)
            if events.isEmpty {
                Text("لا يوجد سجل حلقات بعد. أي حلقة تسجلها من الحين بتنحفظ هنا بتاريخها.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(events.prefix(30)) { event in
                    HStack {
                        Label("الحلقة \(event.episode)", systemImage: "play.rectangle.fill")
                            .foregroundColor(.purple)
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(Self.dateTimeFormatter.string(from: event.date))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(event.source.label)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                if events.count > 30 {
                    Text("و\(events.count - 30) حدث أقدم في الإحصائيات.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    // MARK: - Match correction

    private var matchSection: some View {
        Section {
            matchStatusRow(
                service: "AniList",
                id: entry.anilistId,
                mappingIds: (entry.externalSeasonMappings ?? []).map { $0.anilistId }
            )
            matchStatusRow(
                service: "MyAnimeList",
                id: entry.malId,
                mappingIds: (entry.externalSeasonMappings ?? []).map { $0.malId }
            )
            Button {
                showingMatchCorrection = true
            } label: {
                Label("تصحيح المطابقة", systemImage: "wand.and.stars")
            }
        } header: {
            Text("حالة المطابقة")
        } footer: {
            Text("إذا كان هذا العمل مربوطًا بأنمي غلط، أو المطابقة غامضة/ناقصة، صحّح المطابقة واختر العمل الصحيح. تقدمك وتقييمك وملاحظاتك وسجلّك تبقى كما هي، وبتنعاد مطابقة AniList/MyAnimeList مع أول مزامنة.")
        }
    }

    /// «مرتبط برقم X» when the entry (and every season segment) has
    /// an id, «غامض» when only some seasons are mapped, otherwise
    /// «غير مرتبط».
    private func matchStatusRow(service: String, id: Int?, mappingIds: [Int?]) -> some View {
        let mappedCount = mappingIds.compactMap { $0 }.count
        let text: String
        let color: Color
        let icon: String
        if let id, mappingIds.isEmpty || mappedCount == mappingIds.count {
            text = "مرتبط برقم \(id)"
            color = .green
            icon = "checkmark.circle.fill"
        } else if let id {
            text = "غامض: مرتبط برقم \(id)، لكن \(mappingIds.count - mappedCount) من \(mappingIds.count) موسم بدون مطابقة"
            color = .orange
            icon = "exclamationmark.triangle.fill"
        } else if mappedCount > 0 {
            text = "غامض: \(mappedCount) من \(mappingIds.count) موسم مرتبط فقط"
            color = .orange
            icon = "exclamationmark.triangle.fill"
        } else {
            text = "غير مرتبط"
            color = .gray
            icon = "circle.dashed"
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(service)
                    .font(.subheadline.weight(.semibold))
                Text(text)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private var posterPlaceholder: some View {
        ZStack {
            Color.purple.opacity(0.18)
            Image(systemName: "photo")
                .foregroundColor(.purple)
        }
    }

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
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
