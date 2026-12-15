import AuthenticationServices
import PhotosUI
import SwiftUI
import UIKit

// MARK: - Profile (Nexep 3.1)
//
// Local profile: editable username, avatar and a large banner,
// both choosable from the user's own works (posters, backdrops,
// characters from stored/loaded TMDB + AniList data) or from the
// photo library (saved into the app's Documents). Favorites live
// here as part of the account/profile. Sign in with Apple is a
// local identity only — no server, no cloud sync (see
// AppleSignInService for the entitlement honesty note).

/// Avatar image: local photo file first, then the chosen work
/// image URL, then initials on an accent gradient.
struct ProfileAvatarView: View {
    @EnvironmentObject private var store: Store
    var size: CGFloat = 56

    var body: some View {
        Group {
            if let fileURL = store.profileAvatarFileURL,
               let image = UIImage(contentsOfFile: fileURL.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let remoteURL = store.profileAvatarRemoteURL {
                AsyncImage(url: remoteURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure, .empty:
                        initialsView
                    @unknown default:
                        initialsView
                    }
                }
            } else {
                initialsView
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 2))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .accessibilityLabel("صورة الملف الشخصي")
    }

    private var initialsView: some View {
        ZStack {
            LinearGradient(
                colors: [Color.accentColor, Color.accentColor.opacity(0.55)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(store.profileInitials)
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundColor(.white)
        }
    }
}

/// Large banner behind the profile picture: local photo, chosen
/// work backdrop/poster, or an accent gradient, always with a
/// readability gradient at the bottom.
struct ProfileBannerView: View {
    @EnvironmentObject private var store: Store
    var height: CGFloat = 230

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if let fileURL = store.profileBannerFileURL,
                   let image = UIImage(contentsOfFile: fileURL.path) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if let remoteURL = store.profileBannerRemoteURL {
                    AsyncImage(url: remoteURL) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        case .failure, .empty:
                            gradientView
                        @unknown default:
                            gradientView
                        }
                    }
                } else {
                    gradientView
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.55)],
                startPoint: .center,
                endPoint: .bottom
            )
            .frame(height: height)
        }
        .frame(height: height)
    }

    private var gradientView: some View {
        LinearGradient(
            colors: [Color.accentColor, Color.accentColor.opacity(0.45), .black.opacity(0.35)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

/// Sign in with Apple block shared by Profile and Settings:
/// official button, honest local-only explanation, sign-out
/// that clears only the local identity.
struct AppleSignInSection: View {
    @EnvironmentObject private var store: Store
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.appleSignedIn {
                HStack(spacing: 12) {
                    ProfileAvatarView(size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.profileDisplayName)
                            .font(.headline)
                            .lineLimit(1)
                        if let email = store.appleEmail {
                            Text(email)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        Text("مسجّل بـ Apple (هوية محلية)")
                            .font(.caption.bold())
                            .foregroundColor(.green)
                    }
                    Spacer()
                }
                Button(role: .destructive) {
                    store.signOutApple()
                } label: {
                    Label("تسجيل الخروج", systemImage: "rectangle.portrait.and.arrow.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else {
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = [.fullName, .email]
                } onCompletion: { result in
                    store.handleAppleSignInCompletion(result)
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: 50)
                .cornerRadius(12)
            }

            Text("تسجيل الدخول بـ Apple هنا هوية محلية على جهازك فقط: ما فيه خادم Nexep ولا مزامنة سحابية، وقائمتك ومفضلتك تبقى على جهازك سواء سجّلت أو لا. اسمك وبريدك (إن شاركتهما Apple أول مرة) ينحفظان على الجهاز، ومعرّف Apple في Keychain. بصراحة: قدرة Sign in with Apple تحتاج entitlement في توقيع التطبيق قد لا يدعمه التوقيع المجاني عبر SideStore، فإذا رفض iOS التفويض بيظهر لك السبب وتكمل كضيف بدون ما يتعطل شيء.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let message = store.appleMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Profile page (Nexep 3.2)
//
// Rich profile: large banner with circular share/settings
// buttons, overlapping avatar, edit button, name + @username,
// real stats cards, monthly summary card, hexagonal
// achievement badges, favorites grid, and a designed "more"
// link list (stats, lists, friends, news, settings) so no
// plain overflow menu is needed. No followers/following —
// Nexep has no social graph. All numbers come from the
// app's own records only.

private struct HexagonShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width, h = rect.height
        let points = [
            CGPoint(x: w * 0.5, y: 0), CGPoint(x: w, y: h * 0.25),
            CGPoint(x: w, y: h * 0.75), CGPoint(x: w * 0.5, y: h),
            CGPoint(x: 0, y: h * 0.75), CGPoint(x: 0, y: h * 0.25)
        ]
        path.move(to: points[0])
        for point in points.dropFirst() { path.addLine(to: point) }
        path.closeSubpath()
        return path
    }
}

private struct ProfileAchievement: Identifiable {
    let id: String
    let title: String
    let icon: String
    let unlocked: Bool
    let progress: String
}

struct ProfileView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var pickerTarget: ProfileImageTarget?
    @State private var showingEdit = false
    @State private var showingDiscover = false
    /// Set to true (from Home / Discover) to push Settings.
    @Binding private var settingsRequested: Bool

    init(settingsRequested: Binding<Bool> = .constant(false)) {
        _settingsRequested = settingsRequested
    }

    private let favoriteColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                identitySection
                statsCards
                monthlyCard
                myListSection
                achievementsSection
                favoritesSection
            }
            .padding(.bottom, 28)
        }
        .nexepBackground()
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $settingsRequested) {
            SettingsView()
        }
        .sheet(item: $pickerTarget) { target in
            NavigationStack {
                ProfileImagePickerView(target: target)
                    .environmentObject(store)
            }
        }
        .sheet(isPresented: $showingEdit) {
            NavigationStack {
                EditProfileView(pickerTarget: $pickerTarget)
                    .environmentObject(store)
            }
        }
    }

    // MARK: Header (banner + overlapping avatar)

    private var header: some View {
        ZStack(alignment: .topLeading) {
            ProfileBannerView(height: 240)
            HStack(spacing: 10) {
                Spacer()
                ShareLink(item: shareText) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(width: 42, height: 42)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
                .accessibilityLabel("مشاركة ملخص الملف الشخصي")
                NavigationLink {
                    SettingsView()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(width: 42, height: 42)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
                .accessibilityLabel("الإعدادات")
            }
            .padding(.top, 54)
            .padding(.horizontal, 16)
        }
    }

    private var shareText: String {
        "\(store.profileDisplayName) على Nexep: \(watchedEpisodesTotal) حلقة، \(movieCount) فيلم أنمي، \(store.favoriteEntries.count) مفضلة."
    }

    private var identitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 14) {
                ProfileAvatarView(size: 104)
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 4))
                Spacer()
                Button {
                    showingEdit = true
                } label: {
                    Text("تعديل الملف الشخصي")
                        .font(.subheadline.bold())
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Color.secondary.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, -52)

            HStack(spacing: 6) {
                Text(store.profileDisplayName)
                    .font(.title.bold())
                    .lineLimit(1)
                if store.googleSignedIn || store.appleSignedIn {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundColor(Color.accentColor)
                        .accessibilityLabel(store.googleSignedIn
                                          ? "مسجّل بـ Google" : "مسجّل بـ Apple")
                }
            }
            if !store.profileUsername.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("@\(store.profileUsername.trimmingCharacters(in: .whitespaces))")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .environment(\.layoutDirection, .leftToRight)
            }
            HStack(spacing: 14) {
                Label("\(store.visibleEntries.count) عمل", systemImage: "play.rectangle.fill")
                Label("\(completedCount) مكتمل", systemImage: "checkmark.seal.fill")
                if let joinedText {
                    Label(joinedText, systemImage: "calendar")
                }
            }
            .font(.footnote)
            .foregroundColor(.secondary)
            Text(store.googleSignedIn
                 ? "مسجّل بـ Google • هوية محلية على جهازك"
                 : store.appleSignedIn
                 ? "مسجّل بـ Apple • هوية محلية على جهازك"
                 : "ضيف • كل بياناتك على جهازك")
                .font(.caption.bold())
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
    }

    /// Earliest recorded watch, shown as the tracking start.
    /// Omitted when there is no record — never invented.
    private var joinedText: String? {
        guard let first = store.watchEvents.map(\.date).min() else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar")
        formatter.dateFormat = "MMMM yyyy"
        return "يتتبع منذ \(formatter.string(from: first))"
    }

    private var completedCount: Int {
        store.visibleEntries.filter { $0.status == .completed || $0.isFinished }.count
    }

    // MARK: Stats cards (real records only)

    private var movieEntries: [AnimeEntry] {
        store.visibleEntries.filter { $0.isMovie }
    }

    private var movieCount: Int {
        movieEntries.filter { $0.watchedEpisodes > 0 || $0.isFinished }.count
    }

    private var watchedEpisodesTotal: Int {
        store.visibleEntries.filter { !$0.isMovie }
            .reduce(0) { $0 + $1.watchedEpisodes }
    }

    private func knownMinutes(moviesOnly: Bool) -> Int {
        let byId = Dictionary(store.entries.map { ($0.id, $0) },
                              uniquingKeysWith: { first, _ in first })
        var total = 0
        for event in store.watchEvents where event.isHistorical != true {
            guard let entry = byId[event.entryId],
                  entry.isMovie == moviesOnly else { continue }
            if let known = event.durationMinutes {
                total += known
            } else if let runtime = entry.episodeRuntimeMinutes {
                total += runtime
            }
        }
        return total
    }

    private func daysHoursText(_ minutes: Int) -> String {
        if minutes <= 0 { return "غير معروفة" }
        let days = minutes / 1440
        let hours = (minutes % 1440) / 60
        if days > 0 { return "\(days) يوم و\(hours) ساعة" }
        return MonthlySummaryData.formatMinutes(minutes)
    }

    private var statsCards: some View {
        HStack(spacing: 10) {
            statCard(title: "أفلام أنمي", value: "\(movieCount)")
            statCard(title: "وقت الأفلام", value: daysHoursText(knownMinutes(moviesOnly: true)))
            statCard(title: "حلقات", value: "\(watchedEpisodesTotal)")
            statCard(title: "وقت المشاهدة",
                     value: daysHoursText(knownMinutes(moviesOnly: false)
                                          + knownMinutes(moviesOnly: true)))
        }
        .padding(.horizontal, 16)
    }

    private func statCard(title: String, value: String) -> some View {
        VStack(spacing: 5) {
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(value)
                .font(.headline.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 4)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(16)
    }

    // MARK: Monthly summary card

    private var monthlyCard: some View {
        NavigationLink {
            MonthlySummaryView()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "calendar.badge.clock")
                    .font(.title)
                    .foregroundColor(.white)
                VStack(alignment: .leading, spacing: 3) {
                    Text("الملخص الشهري")
                        .font(.caption.bold())
                        .foregroundColor(.white.opacity(0.85))
                    Text("ملخص شهرك الخاص بك")
                        .font(.title3.bold())
                        .foregroundColor(.white)
                    Text("شهرك في بطاقات ومنصة تتويج، جاهز للمشاركة")
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.85))
                }
                Spacer()
                Image(systemName: "chevron.left")
                    .foregroundColor(.white.opacity(0.8))
            }
            .padding(18)
            .background(
                LinearGradient(colors: [Color.accentColor,
                                        Color.accentColor.opacity(0.55),
                                        Color.pink.opacity(0.55)],
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing))
            .cornerRadius(20)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    // MARK: Achievements (hexagonal badges)

    private var achievements: [ProfileAchievement] {
        let activity = store.watchEvents.filter { $0.isHistorical != true }
        let total = activity.count
        let calendar = Calendar.current
        var perDay: [Date: Int] = [:]
        for event in activity {
            perDay[calendar.startOfDay(for: event.date), default: 0] += 1
        }
        let maxDay = perDay.values.max() ?? 0
        let streak = store.currentStreakDays()
        return [
            ProfileAchievement(id: "first", title: "أول حلقة", icon: "play.fill",
                               unlocked: total >= 1, progress: "\(min(total, 1)) / 1"),
            ProfileAchievement(id: "week", title: "أسبوع متواصل", icon: "flame.fill",
                               unlocked: streak >= 7, progress: "\(min(streak, 7)) / 7"),
            ProfileAchievement(id: "marathon", title: "ماراثون", icon: "bolt.fill",
                               unlocked: maxDay >= 10, progress: "\(min(maxDay, 10)) / 10"),
            ProfileAchievement(id: "hundred", title: "مئة حلقة", icon: "trophy.fill",
                               unlocked: total >= 100, progress: "\(min(total, 100)) / 100"),
            ProfileAchievement(id: "finish", title: "إكمال أنمي", icon: "checkmark.seal.fill",
                               unlocked: completedCount >= 1,
                               progress: "\(min(completedCount, 1)) / 1"),
            ProfileAchievement(id: "favorites", title: "عاشق الأنمي", icon: "heart.fill",
                               unlocked: store.favoriteEntries.count >= 10,
                               progress: "\(min(store.favoriteEntries.count, 10)) / 10"),
            ProfileAchievement(id: "movies", title: "محب الأفلام", icon: "film.fill",
                               unlocked: movieCount >= 5,
                               progress: "\(min(movieCount, 5)) / 5"),
            ProfileAchievement(id: "collector", title: "جامع الحلقات", icon: "archivebox.fill",
                               unlocked: total >= 500, progress: "\(min(total, 500)) / 500")
        ]
    }

    private var achievementsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("الإنجازات")
                    .font(.title3.bold())
                Text("\(achievements.filter(\.unlocked).count) / \(achievements.count)")
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
                Spacer()
                NavigationLink {
                    StatsView()
                } label: {
                    Image(systemName: "chevron.left")
                        .foregroundColor(.secondary)
                }
                .accessibilityLabel("كل الإحصائيات والإنجازات")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(achievements) { achievement in
                        VStack(spacing: 6) {
                            ZStack {
                                HexagonShape()
                                    .fill(achievement.unlocked
                                          ? LinearGradient(
                                              colors: [Color.yellow.opacity(0.95),
                                                       Color.orange.opacity(0.85)],
                                              startPoint: .top, endPoint: .bottom)
                                          : LinearGradient(
                                              colors: [Color.gray.opacity(0.45),
                                                       Color.gray.opacity(0.25)],
                                              startPoint: .top, endPoint: .bottom))
                                    .frame(width: 72, height: 80)
                                HexagonShape()
                                    .stroke(Color.white.opacity(0.35), lineWidth: 2)
                                    .frame(width: 60, height: 68)
                                Image(systemName: achievement.icon)
                                    .font(.title2.bold())
                                    .foregroundColor(achievement.unlocked
                                                     ? Color(red: 0.35, green: 0.22, blue: 0)
                                                     : .secondary)
                            }
                            Text(achievement.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Text(achievement.unlocked ? "مفتوح" : achievement.progress)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        .frame(width: 84)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: Favorites

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("المفضلة", systemImage: "heart.fill")
                    .font(.title3.bold())
                    .foregroundColor(.pink)
                Spacer()
                Text("\(store.favoriteEntries.count)")
                    .font(.caption.bold())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.pink.opacity(0.14))
                    .foregroundColor(.pink)
                    .clipShape(Capsule())
            }
            if store.favoriteEntries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "heart")
                        .font(.title)
                        .foregroundColor(.secondary)
                    Text("ما عندك مفضلة للحين. علّم أي عمل بالقلب وبيظهر هنا في ملفك.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
                .background(Color.secondary.opacity(0.08))
                .cornerRadius(16)
            } else {
                LazyVGrid(columns: favoriteColumns, spacing: 16) {
                    ForEach(store.favoriteEntries) { entry in
                        favoriteCard(entry)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func favoriteCard(_ entry: AnimeEntry) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topLeading) {
                NavigationLink {
                    EntryDetailView(entry: entry)
                } label: {
                    AnimePosterView(entry: entry, width: 104, height: 148)
                }
                .buttonStyle(.plain)
                Button {
                    store.toggleFavorite(entry)
                } label: {
                    Image(systemName: "heart.fill")
                        .font(.headline)
                        .foregroundColor(.pink)
                        .padding(7)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(6)
                .accessibilityLabel("إزالة \(entry.title) من المفضلة")
            }
            Text(entry.preferredTitle(language: store.titleLanguage))
                .font(.caption.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(entry.status.label)
                .font(.caption2)
                .foregroundColor(Color.accentColor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func moreLink<Destination: View>(
        title: String, subtitle: String, icon: String, color: Color,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            moreRowLabel(title: title, subtitle: subtitle, icon: icon,
                         color: color, chevron: "chevron.left")
        }
        .buttonStyle(.plain)
    }

    private func moreRowLabel(
        title: String, subtitle: String, icon: String, color: Color,
        chevron: String?
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.headline)
                .foregroundColor(.white)
                .frame(width: 40, height: 40)
                .background(color, in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundColor(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if let chevron {
                Image(systemName: chevron)
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    // MARK: My list (distributed by status, entries inline)

    private var myListSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("قائمتي")
                .font(.title3.bold())
                .padding(.horizontal, 16)
            ForEach(WatchStatus.allCases) { status in
                statusListSection(status)
            }
        }
    }

    private func entries(for status: WatchStatus) -> [AnimeEntry] {
        store.visibleEntries
            .filter { $0.status == status }
            .sorted {
                let left = $0.lastWatched ?? .distantPast
                let right = $1.lastWatched ?? .distantPast
                if left != right { return left > right }
                return $0.preferredTitle(language: store.titleLanguage)
                    .localizedCaseInsensitiveCompare(
                        $1.preferredTitle(language: store.titleLanguage)) == .orderedAscending
            }
    }

    @ViewBuilder
    private func statusListSection(_ status: WatchStatus) -> some View {
        let items = entries(for: status)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: status.systemImage)
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .background(status.color, in: RoundedRectangle(cornerRadius: 10))
                Text(status.label)
                    .font(.headline)
                Spacer()
                Text("\(items.count) عمل")
                    .font(.caption.bold())
                    .foregroundColor(status.color)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(status.color.opacity(0.14), in: Capsule())
            }
            .padding(.horizontal, 16)

            if items.isEmpty {
                Text("ما فيه أعمال هنا للحين.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(items) { entry in
                            statusEntryCard(entry, status: status)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func statusEntryCard(_ entry: AnimeEntry, status: WatchStatus) -> some View {
        NavigationLink {
            EntryDetailView(entry: entry)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                AnimePosterView(entry: entry, width: 104, height: 148)
                    .overlay(alignment: .bottomLeading) {
                        if entry.totalEpisodes > 0 {
                            ProgressView(value: entry.progressFraction)
                                .tint(status.color)
                                .padding(6)
                                .background(Color.black.opacity(0.45), in: Capsule())
                                .padding(6)
                        }
                    }
                Text(entry.preferredTitle(language: store.titleLanguage))
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(entry.totalEpisodes > 0
                     ? "\(entry.watchedEpisodes) / \(entry.totalEpisodes) حلقة"
                     : "\(entry.watchedEpisodes) حلقة")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 104, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.preferredTitle(language: store.titleLanguage))
    }

}

// MARK: - Edit profile

private struct EditProfileView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Binding var pickerTarget: ProfileImageTarget?

    @State private var usernameDraft = ""
    @State private var savedMessage: String?

    var body: some View {
        Form {
            Section("اليوزرنيم") {
                TextField("اكتب اسمك أو يوزرنيمك", text: $usernameDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                Button("حفظ اليوزرنيم") { saveUsername() }
                if let savedMessage {
                    Text(savedMessage)
                        .font(.footnote)
                        .foregroundColor(.green)
                }
            }
            Section("الصور") {
                Button {
                    pickerTarget = .avatar
                } label: {
                    Label("تغيير صورة الملف الشخصي", systemImage: "person.crop.circle.fill")
                }
                Button {
                    pickerTarget = .banner
                } label: {
                    Label("تغيير الخلفية الكبيرة", systemImage: "photo.on.rectangle.angled")
                }
                Text("تقدر تختار من بوسترات وخلفيات وشخصيات أعمالك، أو من مكتبة صورك.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section {
                Text("تسجيل الدخول بـ Google أو Apple صار في الإعدادات ‹ الحساب.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("تعديل الملف الشخصي")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("تم") { dismiss() }
            }
        }
        .onAppear { usernameDraft = store.profileUsername }
        .sheet(item: $pickerTarget) { target in
            NavigationStack {
                ProfileImagePickerView(target: target)
                    .environmentObject(store)
            }
        }
    }

    private func saveUsername() {
        let trimmed = usernameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        store.profileUsername = trimmed
        usernameDraft = trimmed
        savedMessage = trimmed.isEmpty
            ? "مسحنا اليوزرنيم، بيظهر اسم Google أو Apple أو «ضيف»."
            : "انحفظ اليوزرنيم «\(trimmed)»."
    }
}

// MARK: - Image picker (works + photo library)

enum ProfileImageTarget: String, Identifiable {
    case avatar
    case banner

    var id: String { rawValue }
    var title: String { self == .avatar ? "صورة الملف الشخصي" : "خلفية الملف الشخصي" }
}

private struct ProfileImageOption: Identifiable {
    let urlString: String
    let title: String
    var id: String { urlString }
}

/// Chooses an avatar/banner from the user's works — posters
/// (stored), backdrops (TMDB/Cinemeta, loaded on open) and
/// characters (AniList/TMDB work info, loaded on open) — or
/// from the photo library, saved locally in Documents.
struct ProfileImagePickerView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let target: ProfileImageTarget

    @State private var backdropOptions: [ProfileImageOption] = []
    @State private var characterOptions: [ProfileImageOption] = []
    @State private var loadingExtras = false
    @State private var photoItem: PhotosPickerItem?
    @State private var message: String?

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    /// Posters from the list, favorites first, deduplicated.
    private var posterOptions: [ProfileImageOption] {
        var seen: Set<String> = []
        var options: [ProfileImageOption] = []
        let ordered = store.favoriteEntries
            + store.visibleEntries.filter { !$0.favorite }
        for entry in ordered {
            guard let url = entry.posterURL else { continue }
            let key = url.absoluteString
            guard seen.insert(key).inserted else { continue }
            options.append(ProfileImageOption(
                urlString: key,
                title: entry.preferredTitle(language: store.titleLanguage)))
        }
        return Array(options.prefix(60))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("اختر من صور أعمالك في قائمتك ومفضلتك، أو من مكتبة صورك. الاختيار ينحفظ على جهازك فقط.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                PhotosPicker(selection: $photoItem, matching: .images) {
                    Label("اختيار من مكتبة الصور", systemImage: "photo.on.rectangle.angled")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.accentColor)
                        .foregroundColor(.white)
                        .cornerRadius(14)
                }
                .onChange(of: photoItem) { item in
                    Task { await applyPhoto(item) }
                }

                Button(role: .destructive) {
                    if target == .avatar {
                        store.clearProfileAvatar()
                    } else {
                        store.clearProfileBanner()
                    }
                    dismiss()
                } label: {
                    Label("إزالة الصورة الحالية", systemImage: "trash")
                }

                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.orange)
                }

                if loadingExtras {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("نجيب الخلفيات والشخصيات من أعمالك…")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

                optionSection(title: "خلفيات أعمالك", icon: "rectangle.on.rectangle.angled.fill",
                              options: backdropOptions, wide: true)
                optionSection(title: "شخصيات أعمالك", icon: "person.crop.rectangle.fill",
                              options: characterOptions, wide: false)
                optionSection(title: "بوسترات قائمتك ومفضلتك", icon: "photo.stack.fill",
                              options: posterOptions, wide: false)

                if posterOptions.isEmpty, backdropOptions.isEmpty, characterOptions.isEmpty,
                   !loadingExtras {
                    Text("قائمتك فارغة، فما عندنا صور أعمال نعرضها. أضف أعمالًا أو اختر صورة من مكتبتك فوق.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle(target.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("إلغاء") { dismiss() }
            }
        }
        .task { await loadExtras() }
    }

    @ViewBuilder
    private func optionSection(
        title: String, icon: String, options: [ProfileImageOption], wide: Bool
    ) -> some View {
        if !options.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: icon)
                    .font(.headline)
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(options) { option in
                        Button {
                            choose(option)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                AsyncImage(url: URL(string: option.urlString)) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().scaledToFill()
                                    case .failure, .empty:
                                        ZStack {
                                            Color.accentColor.opacity(0.16)
                                            Image(systemName: "photo")
                                                .foregroundColor(Color.accentColor)
                                        }
                                    @unknown default:
                                        Color.accentColor.opacity(0.16)
                                    }
                                }
                                .frame(height: wide ? 72 : 132)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                Text(option.title)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("اختيار صورة \(option.title)")
                    }
                }
            }
        }
    }

    private func choose(_ option: ProfileImageOption) {
        if target == .avatar {
            store.setProfileAvatar(remoteURLString: option.urlString)
        } else {
            store.setProfileBanner(remoteURLString: option.urlString)
        }
        dismiss()
    }

    private func applyPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  !data.isEmpty else {
                message = "تعذّرت قراءة الصورة المختارة. جرّب صورة ثانية."
                return
            }
            let saved = target == .avatar
                ? store.setProfileAvatar(imageData: data)
                : store.setProfileBanner(imageData: data)
            if saved {
                dismiss()
            } else {
                message = "تعذّر حفظ الصورة على الجهاز."
            }
        } catch {
            message = "تعذّرت قراءة الصورة المختارة. جرّب صورة ثانية."
        }
    }

    /// Loads backdrops (TMDB details, Cinemeta background as
    /// fallback) and characters (AniList/TMDB work info) for a
    /// bounded set of works, favorites first. Cached services
    /// make repeat opens cheap; failures just omit that work.
    private func loadExtras() async {
        guard !loadingExtras, backdropOptions.isEmpty, characterOptions.isEmpty else { return }
        loadingExtras = true
        defer { loadingExtras = false }

        let ordered = store.favoriteEntries
            + store.visibleEntries.filter { !$0.favorite }

        var seenBackdrops: Set<String> = []
        var backdrops: [ProfileImageOption] = []
        let tmdb = TMDBService()
        for entry in ordered.prefix(14) {
            var backdropURL: URL?
            if store.hasTMDBKey, let tmdbId = entry.tmdbId {
                let details: TMDBDetails?
                if entry.isMovie {
                    details = try? await tmdb.movieDetails(apiKey: store.tmdbApiKey, id: tmdbId)
                } else {
                    details = try? await tmdb.details(apiKey: store.tmdbApiKey, id: tmdbId)
                }
                backdropURL = details?.backdropURL
            }
            if backdropURL == nil, let imdbId = entry.imdbId, !imdbId.isEmpty,
               let meta = try? await StremioService().fetchCinemeta(
                   imdbId: imdbId, type: entry.isMovie ? "movie" : "series"),
               let background = meta.background {
                backdropURL = URL(string: background)
            }
            if let backdropURL, seenBackdrops.insert(backdropURL.absoluteString).inserted {
                backdrops.append(ProfileImageOption(
                    urlString: backdropURL.absoluteString,
                    title: entry.preferredTitle(language: store.titleLanguage)))
            }
        }
        backdropOptions = backdrops

        var seenCharacters: Set<String> = []
        var characters: [ProfileImageOption] = []
        for entry in ordered.prefix(6) {
            guard let info = await store.loadWorkInfo(for: entry) else { continue }
            for character in info.characters.prefix(8) {
                guard let imageURL = character.imageURL,
                      seenCharacters.insert(imageURL).inserted else { continue }
                characters.append(ProfileImageOption(
                    urlString: imageURL, title: character.name))
            }
        }
        characterOptions = Array(characters.prefix(36))
    }
}
