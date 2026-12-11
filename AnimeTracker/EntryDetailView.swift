import SwiftUI

struct EntryDetailView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var entry: AnimeEntry
    @State private var showingDeleteConfirmation = false
    @State private var showingMatchCorrection = false
    @State private var didDelete = false
    @State private var storyExpanded = false
    @State private var providers: TMDBWatchRegion?
    @State private var providersLoading = false
    @State private var providersLoaded = false
    @State private var workInfo: WorkInfo?
    @State private var workInfoLoading = false
    @State private var workInfoLoaded = false
    @State private var showAllCharacters = false
    @State private var expandedSeasons: Set<Int> = []
    @State private var didInitSeasons = false
    @State private var pendingSeasonAction: SeasonAction?

    private struct SeasonAction: Identifiable {
        let seasonNumber: Int
        let title: String
        let episodes: [Int]
        let watched: Bool
        var id: String { "\(seasonNumber)-\(watched)" }
    }

    private var seasonConfirmTitle: String {
        let title = pendingSeasonAction?.title ?? ""
        if pendingSeasonAction?.watched == true {
            return "تعليم \(title) كاملًا مشاهدًا؟"
        }
        return "إلغاء تعليم \(title) كاملًا؟"
    }

    init(entry: AnimeEntry) {
        _entry = State(initialValue: entry)
    }

    var body: some View {
        Form {
            headerSection
            storySection
            workInfoSection
            whereToWatchSection
            nextEpisodeSection
            episodeGridSection
            trackingSection
            ratingSection
            historySection
            notesSection
            matchSection
            deleteSection
        }
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            initExpandedSeasons()
            await store.enrichEntryDetails(entry)
            // Season map may have just arrived from enrichment.
            if expandedSeasons.isEmpty {
                didInitSeasons = false
                initExpandedSeasons()
            }
            await loadProviders()
            await loadWorkInfo()
        }
        .confirmationDialog(
            Text(seasonConfirmTitle),
            isPresented: Binding(
                get: { pendingSeasonAction != nil },
                set: { if !$0 { pendingSeasonAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button {
                if let action = pendingSeasonAction {
                    store.setEpisodesWatched(
                        entry, episodes: Set(action.episodes), watched: action.watched)
                }
                pendingSeasonAction = nil
            } label: {
                Text(pendingSeasonAction?.watched == true ? "علّم الموسم" : "ألغِ التعليم")
            }
            Button("إلغاء", role: .cancel) { pendingSeasonAction = nil }
        } message: {
            Text("ينعكس على تقدمك وسجل المشاهدة، وتقدر تعدّل أي حلقة وحدها بعدها.")
        }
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
                    HStack(spacing: 10) {
                        Label(entry.status.label, systemImage: entry.status.systemImage)
                            .font(.caption)
                            .foregroundColor(Color.accentColor)
                        Button {
                            store.toggleFavorite(entry)
                        } label: {
                            Label(
                                entry.favorite ? "في المفضلة" : "أضف للمفضلة",
                                systemImage: entry.favorite ? "heart.fill" : "heart")
                                .font(.caption.bold())
                                .foregroundColor(entry.favorite ? .pink : .secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.pink.opacity(entry.favorite ? 0.16 : 0.08))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    if entry.hiddenFromTracking == true {
                        Label("مخفي من التتبع", systemImage: "eye.slash.fill")
                            .font(.caption.bold())
                            .foregroundColor(.gray)
                    }
                    if entry.totalEpisodes > 0 {
                        ProgressView(value: entry.progressFraction)
                            .tint(Color.accentColor)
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

    // MARK: - Story («القصة», Anitr 2.7)

    private var storySection: some View {
        Section("القصة") {
            if !entry.genres.isEmpty {
                Text(entry.genres.joined(separator: " • "))
                    .font(.subheadline)
                    .foregroundColor(Color.accentColor)
            }
            if entry.overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("ما عندنا قصة لهذا العمل للحين. بنحاول نجيبها من TMDB أو Cinemeta أو AniList إذا توفرت بياناته.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Button {
                    Task { await store.enrichEntryDetails(entry) }
                } label: {
                    Label("حاول جلب القصة", systemImage: "arrow.clockwise")
                }
            } else {
                Text(entry.overview)
                    .font(.body)
                    .lineLimit(storyExpanded ? nil : 4)
                if entry.overview.count > 180 {
                    Button(storyExpanded ? "طيّ القصة" : "اقرأ المزيد") {
                        withAnimation { storyExpanded.toggle() }
                    }
                    .font(.footnote.bold())
                }
            }
        }
    }


    // MARK: - Work info («معلومات العمل», Anitr 2.8)

    private func loadWorkInfo() async {
        guard !workInfoLoaded, !workInfoLoading else { return }
        workInfoLoading = true
        workInfo = await store.loadWorkInfo(for: entry)
        workInfoLoading = false
        workInfoLoaded = true
    }

    private var workInfoSection: some View {
        Section("معلومات العمل") {
            if workInfoLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("نجيب معلومات العمل والشخصيات…")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            } else if let info = workInfo {
                if let date = info.firstAirDate {
                    factRow(icon: "calendar", label: "تاريخ النزول", value: date)
                }
                if let status = info.workStatus {
                    factRow(icon: "antenna.radiowaves.left.and.right",
                            label: "حالة العمل", value: status)
                }
                if let seasons = info.seasonCount {
                    factRow(icon: "square.stack.3d.up", label: "المواسم",
                            value: "\(seasons)")
                }
                if let episodes = info.episodeCount {
                    factRow(icon: "play.rectangle", label: "الحلقات",
                            value: "\(episodes)")
                }
                if !info.studios.isEmpty {
                    companyRow(title: "الاستوديو", companies: info.studios)
                }
                if !info.producers.isEmpty {
                    companyRow(title: "المنتجون", companies: info.producers)
                }
                ForEach(info.staff) { member in
                    factRow(icon: "person.crop.rectangle",
                            label: member.role, value: member.name)
                }
                if !info.characters.isEmpty {
                    charactersRow(info.characters)
                }
                if let source = info.sourceNote {
                    Text("البيانات من \(source).")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else if workInfoLoaded {
                Text("ما لقينا معلومات إضافية عن هذا العمل للحين. إذا كان مربوطًا بـ AniList أو TMDB بتظهر هنا الاستوديو والمنتجون والشخصيات.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func factRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(Color.accentColor)
                .frame(width: 24)
            Text(label)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.semibold)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private func companyRow(title: String, companies: [WorkInfo.Company]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.bold())
                .foregroundColor(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(companies) { company in
                        VStack(spacing: 5) {
                            AsyncImage(url: company.logoURL.flatMap { URL(string: $0) }) { phase in
                                switch phase {
                                case .success(let image):
                                    image
                                        .resizable()
                                        .scaledToFit()
                                case .failure, .empty:
                                    Image(systemName: "building.2")
                                        .foregroundColor(.secondary)
                                @unknown default:
                                    Image(systemName: "building.2")
                                        .foregroundColor(.secondary)
                                }
                            }
                            .frame(width: 56, height: 36)
                            Text(company.name)
                                .font(.caption2)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .frame(width: 76)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.vertical, 2)
    }

    private func charactersRow(_ characters: [WorkInfo.Character]) -> some View {
        let visible = showAllCharacters ? characters : Array(characters.prefix(12))
        return VStack(alignment: .leading, spacing: 8) {
            Text("الشخصيات الرئيسية")
                .font(.caption.bold())
                .foregroundColor(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(visible) { character in
                        VStack(spacing: 4) {
                            AsyncImage(url: character.imageURL.flatMap { URL(string: $0) }) { phase in
                                switch phase {
                                case .success(let image):
                                    image
                                        .resizable()
                                        .scaledToFill()
                                case .failure, .empty:
                                    Image(systemName: "person.crop.square")
                                        .foregroundColor(.secondary)
                                @unknown default:
                                    Image(systemName: "person.crop.square")
                                        .foregroundColor(.secondary)
                                }
                            }
                            .frame(width: 64, height: 84)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            Text(character.name)
                                .font(.caption2.weight(.semibold))
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                            if let role = character.role {
                                Text(role)
                                    .font(.caption2)
                                    .foregroundColor(Color.accentColor)
                            }
                            if let actor = character.voiceActorName {
                                Text("الصوت: \(actor)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                            }
                        }
                        .frame(width: 84)
                    }
                }
                .padding(.vertical, 2)
            }
            if characters.count > 12 {
                Button(showAllCharacters ? "عرض أقل" : "عرض كل الشخصيات (\(characters.count))") {
                    withAnimation { showAllCharacters.toggle() }
                }
                .font(.footnote.bold())
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Where to watch («وين تشاهده», Anitr 2.7)

    private func loadProviders() async {
        guard !providersLoaded, !providersLoading else { return }
        providersLoading = true
        providers = await store.loadWatchProviders(for: entry)
        providersLoading = false
        providersLoaded = true
    }

    private var whereToWatchSection: some View {
        Section("وين تشاهده") {
            HStack(spacing: 12) {
                Image(systemName: "play.tv.fill")
                    .font(.title3)
                    .foregroundColor(Color.accentColor)
                    .frame(width: 40, height: 40)
                    .background(Color.accentColor.opacity(0.14))
                    .cornerRadius(10)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stremio")
                        .font(.subheadline.weight(.semibold))
                    Text("خيارك الحالي في Anitr")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            StremioPlayButton(entry: entry, compact: true)

            if providersLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("ندور منصات العرض في منطقتك…")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            } else if !store.hasTMDBKey {
                Text("أضف مفتاح TMDB من الإعدادات عشان نعرض منصات البث والشراء المتوفرة في منطقتك.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else if entry.tmdbId == nil {
                Text("هذا العمل غير مربوط بـ TMDB، فما نقدر نجيب منصات عرضه. صحّح المطابقة من تحت وبيظهر هنا.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else if let providers, !providers.isEmpty {
                providerGroup(title: "بث", providers: providers.flatrate)
                providerGroup(title: "مجاني", providers: providers.free)
                providerGroup(title: "مع إعلانات", providers: providers.ads)
                providerGroup(title: "إيجار", providers: providers.rent)
                providerGroup(title: "شراء", providers: providers.buy)
                if let link = providers.link, let url = URL(string: link) {
                    Link(destination: url) {
                        Label("كل خيارات العرض (TMDB / JustWatch)", systemImage: "arrow.up.forward.square")
                            .font(.footnote.bold())
                    }
                }
                Text("بيانات المنصات من TMDB لمنطقة \(store.watchRegion)، وتقدر تغيّر المنطقة من الإعدادات.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if providersLoaded {
                Text("ما لقينا منصات عرض مسجلة لهذا العمل في منطقتك (\(store.watchRegion)) في TMDB.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }

    @ViewBuilder
    private func providerGroup(title: String, providers: [TMDBWatchProvider]?) -> some View {
        if let providers, !providers.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(providers) { provider in
                            VStack(spacing: 5) {
                                AsyncImage(url: provider.logoURL) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image
                                            .resizable()
                                            .scaledToFill()
                                    case .failure, .empty:
                                        Image(systemName: "tv")
                                            .foregroundColor(.secondary)
                                    @unknown default:
                                        Image(systemName: "tv")
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                Text(provider.providerName)
                                    .font(.caption2)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(width: 64)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.vertical, 2)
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
                        .foregroundColor(Color.accentColor)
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
                    .tint(Color.accentColor)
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

    /// One season's absolute episode range (Anitr 2.7).
    private struct SeasonGroup: Identifiable {
        let seasonNumber: Int
        let title: String
        let episodes: [Int]
        var id: Int { seasonNumber }
    }

    /// Episodes grouped by season exactly as TMDB/Cinemeta report
    /// them; season 0 specials stay separate (see below) so the
    /// absolute numbering used by sync never shifts. Empty when
    /// we have no season map — the flat grid is the fallback.
    private var seasonGroups: [SeasonGroup] {
        let seasons = (entry.seasons ?? [])
            .filter { $0.seasonNumber > 0 && $0.episodeCount > 0 }
            .sorted { $0.seasonNumber < $1.seasonNumber }
        guard !seasons.isEmpty else { return [] }
        var groups: [SeasonGroup] = []
        var start = 1
        for season in seasons {
            var episodes = Array(start..<(start + season.episodeCount))
            if entry.totalEpisodes > 0 {
                episodes = episodes.filter { $0 <= entry.totalEpisodes }
            }
            if !episodes.isEmpty {
                let name = season.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (name?.isEmpty == false && name != "Season \(season.seasonNumber)")
                    ? "الموسم \(season.seasonNumber): \(name ?? "")"
                    : "الموسم \(season.seasonNumber)"
                groups.append(SeasonGroup(
                    seasonNumber: season.seasonNumber,
                    title: title,
                    episodes: episodes))
            }
            start += season.episodeCount
        }
        // Episodes beyond the known season map (still airing /
        // map lagging) get their own group instead of vanishing.
        if entry.totalEpisodes > 0, start <= entry.totalEpisodes {
            groups.append(SeasonGroup(
                seasonNumber: 999,
                title: "حلقات إضافية",
                episodes: Array(start...entry.totalEpisodes)))
        }
        return groups
    }

    private func initExpandedSeasons() {
        guard !didInitSeasons else { return }
        didInitSeasons = true
        let next = entry.nextEpisodeToWatch ?? 1
        if let group = seasonGroups.first(where: { $0.episodes.contains(next) }) {
            expandedSeasons = [group.seasonNumber]
        } else if let first = seasonGroups.first {
            expandedSeasons = [first.seasonNumber]
        }
    }

    private var episodeGridSection: some View {
        Section {
            if seasonGroups.isEmpty {
                flatEpisodeGrid
                Text("ما عندنا تقسيم مواسم لهذا العمل للحين، فالحلقات معروضة مجمعة. إذا توفرت بيانات TMDB أو Cinemeta بتنقسم على مواسمها تلقائيًا.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(seasonGroups) { group in
                    seasonGroupView(group)
                }
                if let specials = entry.specialsEpisodeCount, specials > 0 {
                    HStack(spacing: 10) {
                        Image(systemName: "star.circle.fill")
                            .foregroundColor(.yellow)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("حلقات خاصة")
                                .font(.subheadline.weight(.semibold))
                            Text("\(specials) حلقة خاصة (الموسم ٠) منفصلة عن ترقيم الحلقات الأساسي، فما تدخل في تقدمك.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
            }
            Text("اضغط أي حلقة لتعليمها مشاهدة أو إلغائها وحدها. الفجوات تنحفظ: مشاهدة ١ و٢ و٥ تعني الحلقة الجاية ٣.")
                .font(.caption)
                .foregroundColor(.secondary)
        } header: {
            Text("الحلقات")
        }
    }

    private var flatEpisodeGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 46), spacing: 8)], spacing: 8) {
            ForEach(1...gridEpisodeCount, id: \.self) { episode in
                episodeCell(episode)
            }
        }
        .padding(.vertical, 4)
    }

    private func seasonGroupView(_ group: SeasonGroup) -> some View {
        let watchedCount = group.episodes.filter { entry.watchedSet.contains($0) }.count
        let fraction = group.episodes.isEmpty
            ? 0.0
            : Double(watchedCount) / Double(group.episodes.count)
        let isExpanded = expandedSeasons.contains(group.seasonNumber)
        let allWatched = watchedCount == group.episodes.count && !group.episodes.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation {
                    if isExpanded {
                        expandedSeasons.remove(group.seasonNumber)
                    } else {
                        expandedSeasons.insert(group.seasonNumber)
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.title)
                            .font(.headline)
                            .foregroundColor(.primary)
                        Text("\(watchedCount) / \(group.episodes.count) حلقة")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if allWatched {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundColor(.green)
                    }
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ProgressView(value: fraction)
                .tint(Color.accentColor)

            if isExpanded {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 46), spacing: 8)], spacing: 8) {
                    ForEach(Array(group.episodes.enumerated()), id: \.offset) { pair in
                        episodeCell(pair.element, displayNumber: pair.offset + 1)
                    }
                }
                Button {
                    pendingSeasonAction = SeasonAction(
                        seasonNumber: group.seasonNumber,
                        title: group.title,
                        episodes: group.episodes,
                        watched: !allWatched)
                } label: {
                    Label(
                        allWatched ? "إلغاء تعليم الموسم كاملًا" : "علّم الموسم كاملًا مشاهدًا",
                        systemImage: allWatched ? "xmark.circle" : "checkmark.circle.fill")
                        .font(.footnote.bold())
                }
                .buttonStyle(.bordered)
                .tint(Color.accentColor)
            }
        }
        .padding(.vertical, 6)
    }

    private func episodeCell(_ episode: Int, displayNumber: Int? = nil) -> some View {
        let watched = entry.watchedSet.contains(episode)
        let isNext = episode == entry.nextEpisodeToWatch
        return Button {
            store.toggleEpisode(entry, episode: episode)
        } label: {
            Text("\(displayNumber ?? episode)")
                .font(.footnote.weight(isNext || watched ? .bold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(
                    watched ? Color.accentColor
                        : (isNext ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.14))
                )
                .foregroundColor(watched || isNext ? .white : .secondary)
                .cornerRadius(10)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(isNext ? Color.accentColor : Color.clear, lineWidth: 1.5)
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
                            .foregroundColor(Color.accentColor)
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
            Color.accentColor.opacity(0.18)
            Image(systemName: "photo")
                .foregroundColor(Color.accentColor)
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
