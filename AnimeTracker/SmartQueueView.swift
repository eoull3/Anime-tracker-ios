import SwiftUI

// MARK: - «ماذا أشاهد الليلة؟» smart queue (Nexep 2.9)
//
// Ranks the next unwatched (and already aired) episode of every
// watching/paused entry by: recent activity, how freshly the
// episode aired, short runtime, favourite, and status. Every
// suggestion carries its reason. «تخطي الليلة» hides an entry
// until tomorrow (persisted), play opens that episode in
// Stremio, and «شاهدتها» marks it watched.

struct SmartQueueItem: Identifiable {
    let entry: AnimeEntry
    let episode: Int
    let score: Double
    let reason: String
    var id: UUID { entry.id }
}

enum SmartQueue {
    private static let skippedKey = "smartQueueSkippedV1"

    static func skippedToday() -> Set<String> {
        let raw = UserDefaults.standard.dictionary(forKey: skippedKey) as? [String: String] ?? [:]
        let today = dayString(Date())
        return Set(raw.filter { $0.value == today }.keys)
    }

    static func skipTonight(_ entry: AnimeEntry) {
        var raw = UserDefaults.standard.dictionary(forKey: skippedKey) as? [String: String] ?? [:]
        raw[entry.id.uuidString] = dayString(Date())
        // Prune old days so the dictionary stays tiny.
        let today = dayString(Date())
        raw = raw.filter { $0.value == today }
        UserDefaults.standard.set(raw, forKey: skippedKey)
    }

    private static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    @MainActor
    static func items(store: Store, limit: Int = 5) -> [SmartQueueItem] {
        let skipped = skippedToday()
        let now = Date()
        var result: [SmartQueueItem] = []

        for entry in store.visibleEntries {
            guard entry.status == .watching || entry.status == .paused else { continue }
            guard !skipped.contains(entry.id.uuidString) else { continue }
            guard let next = entry.nextEpisodeToWatch else { continue }
            // Only suggest episodes that have actually aired.
            if let lastAired = entry.lastEpisodeNumber, lastAired > 0, next > lastAired {
                continue
            }
            if let airDate = entry.nextEpisodeAirDate,
               entry.nextEpisodeNumber == next,
               airDate > now {
                continue
            }

            var score = 0.0
            var reasons: [(weight: Double, text: String)] = []

            // Recent activity: watched in the last 3 days is hot.
            if let lastWatched = entry.lastWatched {
                let days = now.timeIntervalSince(lastWatched) / 86400
                if days < 1 {
                    score += 40
                    reasons.append((40, "شاهدته اليوم، أكمل وانت في الجو"))
                } else if days < 3 {
                    score += 30
                    reasons.append((30, "آخر مشاهدة قبل \(Int(days)) يوم"))
                } else if days < 7 {
                    score += 18
                    reasons.append((18, "تابعتها هالأسبوع"))
                } else if days >= 14 {
                    score += 10
                    reasons.append((10, "متوقف عنها من \(Int(days)) يوم، ارجع لها"))
                }
            }

            // Freshly aired next episode.
            let airDates = (entry.upcomingEpisodes ?? [])
                .filter { $0.episode == next }
                .map(\.airDate)
            let airDate = airDates.first ?? entry.nextEpisodeAirDate
            if let airDate, airDate <= now {
                let days = now.timeIntervalSince(airDate) / 86400
                if days < 2 {
                    score += 35
                    reasons.append((35, "الحلقة نزلت توها"))
                } else if days < 7 {
                    score += 20
                    reasons.append((20, "حلقة جديدة هالأسبوع"))
                }
            }

            // Short runtime fits a weeknight.
            if let runtime = entry.episodeRuntimeMinutes, runtime > 0 {
                if runtime <= 15 {
                    score += 15
                    reasons.append((15, "حلقة قصيرة (\(runtime) دقيقة)"))
                } else if runtime <= 25 {
                    score += 8
                    reasons.append((8, "مدة خفيفة (\(runtime) دقيقة)"))
                }
            }

            if entry.favorite {
                score += 12
                reasons.append((12, "من مفضلاتك"))
            }
            if entry.status == .watching {
                score += 10
            } else {
                score -= 5
                reasons.append((5, "متوقف مؤقتًا، فرصة ترجع له"))
            }
            if entry.rating >= 8 {
                score += 8
                reasons.append((8, "قيّمته \(String(format: "%.1f", entry.rating))"))
            }
            // Almost finished: a small push to close it out.
            if entry.totalEpisodes > 0,
               entry.totalEpisodes - entry.watchedEpisodes <= 3,
               entry.totalEpisodes > entry.watchedEpisodes {
                score += 14
                reasons.append((14, "باقي لك \(entry.totalEpisodes - entry.watchedEpisodes) حلقات وتخلصه"))
            }

            let reason = reasons.max { $0.weight < $1.weight }?.text
                ?? "الحلقة الجاية جاهزة"
            result.append(SmartQueueItem(
                entry: entry, episode: next, score: score, reason: reason))
        }
        return Array(
            result
                .sorted {
                    if $0.score != $1.score { return $0.score > $1.score }
                    return ($0.entry.lastWatched ?? .distantPast)
                        > ($1.entry.lastWatched ?? .distantPast)
                }
                .prefix(limit))
    }
}

struct SmartQueueSection: View {
    @EnvironmentObject private var store: Store
    @State private var refreshToken = 0

    var body: some View {
        let items = SmartQueue.items(store: store)
        return VStack(alignment: .leading, spacing: 12) {
            Label("ماذا أشاهد الليلة؟", systemImage: "moon.stars.fill")
                .font(.title3.bold())
            if items.isEmpty {
                Text("ما فيه حلقة جاهزة الليلة — كل اللي تتابعه إما مخلص أو حلقته لسى ما نزلت، أو تخطيت الكل.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(items) { item in
                    queueCard(item)
                }
            }
        }
        .id(refreshToken)
    }

    private func queueCard(_ item: SmartQueueItem) -> some View {
        let pair = StremioDeepLink.seasonEpisode(
            forAbsolute: item.episode, in: item.entry.seasons)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                NavigationLink {
                    EntryDetailView(entry: item.entry)
                } label: {
                    HStack(spacing: 12) {
                        AnimePosterView(entry: item.entry, width: 48, height: 68)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.entry.title)
                                .font(.headline)
                                .foregroundColor(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text("S\(pair.season) E\(pair.episode) — الحلقة \(item.episode)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(Color.accentColor)
                            Text(item.reason)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 10) {
                StremioEpisodePlayButton(
                    entry: item.entry,
                    season: pair.season,
                    episodeInSeason: pair.episode,
                    absolute: item.episode)
                Button {
                    store.toggleEpisode(item.entry, episode: item.episode)
                    refreshToken += 1
                } label: {
                    Label("شاهدتها", systemImage: "checkmark.circle")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .tint(.green)
                Button {
                    SmartQueue.skipTonight(item.entry)
                    refreshToken += 1
                } label: {
                    Label("تخطي الليلة", systemImage: "forward.fill")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .tint(.secondary)
                Spacer()
            }
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.08))
        .cornerRadius(16)
    }
}


// MARK: - «خطة الليلة» time-budget plan (Nexep 5.0)
//
// The smart queue above answers "what next?"; this answers
// "I have N minutes tonight — what exactly do I watch?".
// It packs already-aired, unwatched episodes from the ranked
// queue into the chosen budget (30/60/90/120 minutes, saved),
// round-robin so one long backlog does not eat the whole
// night, and shows the total time and the approximate finish
// time. Unknown runtimes count as 24 minutes and are marked
// with «~». Episodes beyond the next one are only planned
// when the aired/total count is actually known, so the plan
// never invents an episode that may not exist yet.

struct TonightPlanItem: Identifiable {
    let entry: AnimeEntry
    let episode: Int
    let minutes: Int
    let estimated: Bool
    let reason: String
    var id: String { "\(entry.id.uuidString)-\(episode)" }
}

enum TonightPlan {
    static let budgets = [30, 60, 90, 120]
    static let defaultMinutes = 24

    /// Highest episode number we may plan for an entry: the
    /// last aired one when known, else the known total, else
    /// just the next episode (ongoing show, unknown count).
    private static func planningCap(for item: SmartQueueItem) -> Int {
        if let lastAired = item.entry.lastEpisodeNumber, lastAired > 0 {
            return lastAired
        }
        if item.entry.totalEpisodes > 0 {
            return item.entry.totalEpisodes
        }
        return item.episode
    }

    @MainActor
    static func build(store: Store, budget: Int, rotation: Int) -> [TonightPlanItem] {
        var ranked = SmartQueue.items(store: store, limit: 12)
        guard !ranked.isEmpty else { return [] }
        if rotation > 0 {
            let shift = rotation % ranked.count
            if shift > 0 {
                ranked = Array(ranked[shift...]) + Array(ranked[..<shift])
            }
        }

        var nextByEntry: [UUID: Int] = [:]
        var plan: [TonightPlanItem] = []
        var used = 0
        var addedInPass = true
        while addedInPass {
            addedInPass = false
            for item in ranked {
                let episode = nextByEntry[item.entry.id] ?? item.episode
                guard episode <= planningCap(for: item) else { continue }
                guard !item.entry.watchedSet.contains(episode) else {
                    // Watched out of order: step past it and keep
                    // scanning (the cap above bounds this loop).
                    nextByEntry[item.entry.id] = episode + 1
                    addedInPass = true
                    continue
                }
                let known = item.entry.episodeRuntimeMinutes
                let minutes = (known != nil && known! > 0) ? known! : defaultMinutes
                guard used + minutes <= budget else { continue }
                plan.append(TonightPlanItem(
                    entry: item.entry,
                    episode: episode,
                    minutes: minutes,
                    estimated: known == nil || known! <= 0,
                    reason: episode == item.episode
                        ? item.reason
                        : "تكملة مباشرة بعد الحلقة اللي قبلها"))
                used += minutes
                nextByEntry[item.entry.id] = episode + 1
                addedInPass = true
            }
        }
        return plan
    }
}

struct TonightPlanSection: View {
    @EnvironmentObject private var store: Store
    @AppStorage("tonightPlanBudget") private var budget = 60
    @State private var rotation = 0

    private var plan: [TonightPlanItem] {
        TonightPlan.build(store: store, budget: budget, rotation: rotation)
    }

    var body: some View {
        let items = plan
        let total = items.reduce(0) { $0 + $1.minutes }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("خطة الليلة", systemImage: "moon.stars.fill")
                    .font(.title3.bold())
                Spacer()
                if items.count > 1 {
                    Button {
                        rotation += 1
                    } label: {
                        Label("بدّل الخطة", systemImage: "shuffle")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("تبديل خطة الليلة بخطة ثانية")
                }
            }

            HStack(spacing: 8) {
                Text("عندي")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.secondary)
                ForEach(TonightPlan.budgets, id: \.self) { option in
                    Button {
                        budget = option
                    } label: {
                        Text(option == 60 ? "ساعة"
                             : option == 120 ? "ساعتين"
                             : "\(option) دقيقة")
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                budget == option
                                    ? Color.accentColor
                                    : Color.secondary.opacity(0.14),
                                in: Capsule())
                            .foregroundColor(budget == option ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("خطة \(option) دقيقة")
                    .accessibilityAddTraits(budget == option ? .isSelected : [])
                }
                Spacer()
            }

            if items.isEmpty {
                Text("ما فيه حلقة نازلة وجاهزة تناسب وقتك الليلة — جرّب وقتًا أطول، أو كل اللي تتابعه مخلص أو حلقته لسى ما نزلت.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "clock.fill")
                        .foregroundColor(Color.accentColor)
                    Text("\(items.count) حلقة • \(total) دقيقة من \(budget)")
                        .font(.subheadline.weight(.semibold))
                    Text("• تخلص تقريبًا \(finishText(total: total))")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                ProgressView(value: Double(total), total: Double(max(budget, 1)))
                    .tint(Color.accentColor)
                    .accessibilityLabel("الخطة تملأ \(total) من \(budget) دقيقة")

                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    planRow(index: index, item: item)
                }
            }
        }
        .padding(16)
        .nexepCard()
    }

    private func finishText(total: Int) -> String {
        let finish = Date().addingTimeInterval(TimeInterval(total * 60))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: finish)
    }

    private func planRow(index: Int, item: TonightPlanItem) -> some View {
        let pair = StremioDeepLink.seasonEpisode(
            forAbsolute: item.episode, in: item.entry.seasons)
        return HStack(spacing: 12) {
            Text("\(index + 1)")
                .font(.headline.bold())
                .foregroundColor(.white)
                .frame(width: 28, height: 28)
                .background(Color.accentColor, in: Circle())
            NavigationLink {
                EntryDetailView(entry: item.entry)
            } label: {
                HStack(spacing: 12) {
                    AnimePosterView(entry: item.entry, width: 44, height: 62)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.entry.preferredTitle(language: store.titleLanguage))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text("S\(pair.season) E\(pair.episode) • \(item.estimated ? "~" : "")\(item.minutes) دقيقة")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(Color.accentColor)
                        Text(item.reason)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer()
            VStack(spacing: 8) {
                StremioEpisodePlayButton(
                    entry: item.entry,
                    season: pair.season,
                    episodeInSeason: pair.episode,
                    absolute: item.episode)
                Button {
                    store.toggleEpisode(item.entry, episode: item.episode)
                } label: {
                    Image(systemName: "checkmark.circle")
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .foregroundColor(.green)
                .accessibilityLabel("تعليم الحلقة \(item.episode) كمشاهدة")
            }
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.07))
        .cornerRadius(16)
    }
}
