import SwiftUI

struct EntryDetailView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var entry: AnimeEntry
    @State private var showingDeleteConfirmation = false
    @State private var activeSheet: DetailSheet?
    @State private var showMoreWorkInfo = false
    @State private var didDelete = false
    @State private var storyExpanded = false
    @State private var providers: TMDBWatchRegion?
    @State private var providersLoading = false
    @State private var providersLoaded = false
    @State private var workInfo: WorkInfo?
    @State private var workInfoLoading = false
    @State private var workInfoLoaded = false
    @State private var showAllCharacters = false
    @State private var shareCardImage: Image?
    @State private var selectedTab: DetailTab = .overview
    /// Two tabs (Nexep 4.0): overview holds the work's info,
    /// episodes holds the episode list. Management stays in
    /// sheets / the ••• menu.
    private enum DetailTab: String, CaseIterable, Identifiable {
        case overview, episodes
        var id: String { rawValue }
        var label: String {
            switch self {
            case .overview: return "نظرة عامة"
            case .episodes: return "الحلقات"
            }
        }
    }
    private enum DetailSheet: String, Identifiable {
        case match, manage, comments
        var id: String { rawValue }
    }

    let isPreview: Bool
    var onAddPreview: (() -> Void)? = nil
    @State private var addedPreview = false

    init(entry: AnimeEntry, isPreview: Bool = false, onAddPreview: (() -> Void)? = nil) {
        _entry = State(initialValue: entry)
        self.isPreview = isPreview
        self.onAddPreview = onAddPreview
    }

    /// Poster colour from AniList (4.6), falling back to the
    /// user's chosen accent.
    private var posterColor: Color {
        if let hex = workInfo?.coverColorHex,
           let color = Color(hex: hex) {
            return color
        }
        return Color(hex: store.accentColorHex) ?? NexepTheme.coral
    }

    private var isInList: Bool {
        store.entries.contains { $0.id == entry.id }
            || (entry.tmdbId != nil && store.contains(tmdbId: entry.tmdbId!))
            || (entry.anilistId != nil && store.entries.contains { $0.anilistId == entry.anilistId })
    }

    var body: some View {
        Form {
            headerSection
            tabPickerSection
            if selectedTab == .overview {
                if !isPreview { nextEpisodeSection }
                storySection
                whereToWatchSection
                workInfoSection
                ClaudeOverviewSection(
                    entry: entry, workInfo: workInfo,
                    onShowEpisodes: { selectedTab = .episodes })
                if !isPreview { commentsShortcutSection }
            } else {
                EpisodeCardsSection(entry: entry)
            }
        }
        .nexepBackground()
        .background(alignment: .top) {
            // Poster-colour wash melting into the background.
            LinearGradient(
                colors: [posterColor.opacity(0.38), .clear],
                startPoint: .top, endPoint: .bottom)
                .frame(height: 340)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
        .navigationTitle(entry.preferredTitle(language: store.titleLanguage))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !isPreview {
                Menu {
                    Button {
                        activeSheet = .manage
                    } label: {
                        Label("التتبّع والتقييم والملاحظات",
                              systemImage: "slider.horizontal.3")
                    }
                    Button {
                        activeSheet = .match
                    } label: {
                        Label("تصحيح المطابقة", systemImage: "wand.and.stars")
                    }
                    Button {
                        store.setHidden(entry, hidden: entry.hiddenFromTracking != true)
                    } label: {
                        if entry.hiddenFromTracking == true {
                            Label("إلغاء الإخفاء من التتبع", systemImage: "eye.fill")
                        } else {
                            Label("إخفاء من التتبع", systemImage: "eye.slash.fill")
                        }
                    }
                    if let shareCardImage {
                        ShareLink(
                            item: shareCardImage,
                            preview: SharePreview(
                                entry.preferredTitle(language: store.titleLanguage),
                                image: shareCardImage)) {
                            Label("مشاركة كبطاقة صورة", systemImage: "photo")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        showingDeleteConfirmation = true
                    } label: {
                        Label("حذف من قائمتي", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isPreview {
                Button {
                    if let onAddPreview { onAddPreview() } else { store.addOrUpdate(entry) }
                    addedPreview = true
                } label: {
                    Label(addedPreview || isInList ? "في قائمتك ✓" : "إضافة إلى قائمتي",
                          systemImage: addedPreview || isInList ? "checkmark.circle.fill" : "plus.circle.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .disabled(addedPreview || isInList)
                .padding(.horizontal).padding(.vertical, 10)
                .background(.bar)
            }
        }
        .task {
            shareCardImage = renderNexepShareCard(
                workTitle: "Nexep",
                headline: entry.preferredTitle(language: store.titleLanguage),
                detail: entry.totalEpisodes > 0
                    ? "\(entry.watchedEpisodes) / \(entry.totalEpisodes) حلقة • \(entry.status.label)"
                    : entry.status.label)
            if isPreview {
                await enrichPreview()
            } else {
                await store.enrichEntryDetails(entry)
            }
            await loadProviders()
            await loadWorkInfo()
        }
        .onChange(of: store.entries) { _ in
            if let fresh = store.entry(id: entry.id), fresh != entry {
                entry = fresh
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .match:
                NavigationStack {
                    MatchCorrectionView(entry: entry)
                }
            case .manage:
                manageSheet
            case .comments:
                NavigationStack {
                    Form {
                        TraktCommentsSection(entry: entry)
                    }
                    .navigationTitle("التعليقات")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("تم") { activeSheet = nil }
                        }
                    }
                }
            }
        }
        .onChange(of: entry) { newValue in
            guard !didDelete, !isPreview else { return }
            store.update(newValue)
        }
        .onDisappear {
            guard !didDelete, !isPreview else { return }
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

    /// Preview enrichment (4.2): fill the throwaway entry from TMDB
    /// so overview/episodes are complete before adding. Nothing is
    /// saved to the list here.
    private func enrichPreview() async {
        guard store.hasTMDBKey, let tmdbId = entry.tmdbId,
              let details = try? await TMDBService().details(apiKey: store.tmdbApiKey, id: tmdbId)
        else { return }
        var updated = entry
        if updated.overview.isEmpty { updated.overview = details.overview ?? "" }
        if let total = details.numberOfEpisodes, total > 0 { updated.totalEpisodes = total }
        if !details.seasonInfos.isEmpty { updated.seasons = details.seasonInfos }
        if updated.genres.isEmpty { updated.genres = TMDBService.genreNames(for: details.genres) }
        if updated.episodeRuntimeMinutes == nil { updated.episodeRuntimeMinutes = details.episodeRunTime?.first }
        if updated.firstAirYear == nil { updated.firstAirYear = details.firstAirYear }
        if updated.englishTitle == nil { updated.englishTitle = details.englishName }
        if updated.specialsEpisodeCount == nil { updated.specialsEpisodeCount = details.specialsEpisodeCount }
        entry = updated
    }

    // MARK: - Tabs (Nexep 4.0)

    private var tabPickerSection: some View {
        Section {
            Picker("أقسام العمل", selection: $selectedTab) {
                ForEach(DetailTab.allCases) { tab in
                    Text(tab.label).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    private var commentsShortcutSection: some View {
        Section {
            Button {
                activeSheet = .comments
            } label: {
                Label("التعليقات", systemImage: "bubble.left.and.bubble.right")
            }
        }
    }

    private var manageSheet: some View {
        NavigationStack {
            Form {
                trackingSection
                ratingSection
                notesSection
                historySection
                matchSection
            }
            .navigationTitle("إدارة العمل")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { activeSheet = nil }
                }
            }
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
                    Text(entry.preferredTitle(language: store.titleLanguage))
                        .font(.headline)
                    if let subtitle = entry.displaySubtitle(
                        language: store.titleLanguage) {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    // Status + favorite chips: same height, equal
                    // width, one line each (Nexep 3.0 — the old
                    // favorite button wrapped to two lines and
                    // towered over the status label).
                    HStack(spacing: 8) {
                        headerChip(
                            text: entry.status.label,
                            systemImage: entry.status.systemImage,
                            foreground: Color.accentColor,
                            background: Color.accentColor.opacity(0.14))
                        Button {
                            store.toggleFavorite(entry)
                        } label: {
                            headerChip(
                                text: entry.favorite ? "في المفضلة" : "المفضلة",
                                systemImage: entry.favorite
                                    ? "heart.fill" : "heart",
                                foreground: entry.favorite
                                    ? .pink : .secondary,
                                background: Color.pink.opacity(
                                    entry.favorite ? 0.16 : 0.08))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(entry.favorite
                            ? "إزالة من المفضلة" : "إضافة إلى المفضلة")
                    }
                    if entry.hiddenFromTracking == true {
                        Label("مخفي من التتبع", systemImage: "eye.slash.fill")
                            .font(.caption.bold())
                            .foregroundColor(.gray)
                    }
                    if entry.totalEpisodes > 0 {
                        ProgressView(value: entry.progressFraction)
                            .tint(NexepTheme.teal)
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

    /// One-line header chip with a fixed height; both header
    /// chips share it and split the row width equally.
    private func headerChip(
        text: String,
        systemImage: String,
        foreground: Color,
        background: Color
    ) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundColor(foreground)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .padding(.horizontal, 6)
            .background(background)
            .clipShape(Capsule())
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

    // MARK: - Story («القصة», Nexep 2.7)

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
                TranslatableText(
                    original: entry.overview,
                    font: .body,
                    lineLimit: storyExpanded ? nil : 3)
                if entry.overview.count > 120 {
                    Button(storyExpanded ? "طيّ القصة" : "اقرأ المزيد") {
                        withAnimation { storyExpanded.toggle() }
                    }
                    .font(.footnote.bold())
                }
            }
        }
    }


    // MARK: - Work info («معلومات العمل», Nexep 2.8)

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
                    Text("نجيب معلومات العمل…")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            } else if let info = workInfo {
                // Short version: only the key facts show by default.
                if let date = info.firstAirDate {
                    factRow(icon: "calendar", label: "تاريخ النزول", value: date)
                }
                if let status = info.workStatus {
                    factRow(icon: "antenna.radiowaves.left.and.right",
                            label: "حالة العمل", value: status)
                }
                if let episodes = info.episodeCount {
                    factRow(icon: "play.rectangle", label: "الحلقات",
                            value: "\(episodes)")
                }
                if let studio = info.studios.first {
                    factRow(icon: "building.2", label: "الاستوديو",
                            value: studio.name)
                }
                if info.identityUncertain == true {
                    Label("هوية العمل غير مؤكدة، صحّح المطابقة من القائمة (•••) إذا لاحظت خطأ.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundColor(.orange)
                }

                // Everything else is folded away.
                let hasMore = info.seasonCount != nil
                    || !info.producers.isEmpty
                    || !info.staff.isEmpty
                    || !info.characters.isEmpty
                if hasMore {
                    DisclosureGroup("المزيد عن العمل", isExpanded: $showMoreWorkInfo) {
                        if let seasons = info.seasonCount {
                            factRow(icon: "square.stack.3d.up", label: "المواسم",
                                    value: "\(seasons)")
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
                    }
                    .font(.subheadline)
                }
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

    // MARK: - Where to watch («وين تشاهده», Nexep 2.7)

    private func loadProviders() async {
        guard !providersLoaded, !providersLoading else { return }
        providersLoading = true
        providers = await store.loadWatchProviders(for: entry)
        providersLoading = false
        providersLoaded = true
    }

    @ViewBuilder
    private var whereToWatchSection: some View {
        if let providers, !providers.isEmpty {
            Section("وين تشاهده") {
                providerGroup(title: "اشتراك", providers: providers.flatrate)
                providerGroup(title: "مجاني", providers: providers.free)
                providerGroup(title: "مع إعلانات", providers: providers.ads)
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
        Section {
            if entry.isFinished {
                Label("أنهيت كل الحلقات 🎉", systemImage: "checkmark.seal.fill")
                    .foregroundColor(.green)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label("الحلقة التالية: \(entry.nextEpisodeToWatch ?? 0)",
                          systemImage: "play.circle.fill")
                        .font(.headline)
                        .foregroundColor(Color.accentColor)
                    Text(nextEpisodeStatusText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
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
                    .tint(posterColor)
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
                // Close the manage sheet first, then open the match
                // sheet (SwiftUI can't swap one item sheet for another
                // in a single step).
                activeSheet = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    activeSheet = .match
                }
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
