import AuthenticationServices
import PhotosUI
import SwiftUI
import UIKit

// MARK: - Profile (Anitr 3.1)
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

            Text("تسجيل الدخول بـ Apple هنا هوية محلية على جهازك فقط: ما فيه خادم Anitr ولا مزامنة سحابية، وقائمتك ومفضلتك تبقى على جهازك سواء سجّلت أو لا. اسمك وبريدك (إن شاركتهما Apple أول مرة) ينحفظان على الجهاز، ومعرّف Apple في Keychain. بصراحة: قدرة Sign in with Apple تحتاج entitlement في توقيع التطبيق قد لا يدعمه التوقيع المجاني عبر SideStore، فإذا رفض iOS التفويض بيظهر لك السبب وتكمل كضيف بدون ما يتعطل شيء.")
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

// MARK: - Profile page

struct ProfileView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var usernameDraft = ""
    @State private var usernameSavedMessage: String?
    @State private var pickerTarget: ProfileImageTarget?

    private let favoriteColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                usernameSection
                statsSection
                favoritesSection
                appleSection
            }
            .padding(.bottom, 28)
        }
        .ignoresSafeArea(edges: .top)
        .navigationTitle("الملف الشخصي")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    dismiss()
                } label: {
                    Label("إغلاق", systemImage: "xmark.circle.fill")
                }
            }
        }
        .onAppear {
            usernameDraft = store.profileUsername
        }
        .sheet(item: $pickerTarget) { target in
            NavigationStack {
                ProfileImagePickerView(target: target)
                    .environmentObject(store)
            }
        }
    }

    // MARK: Header (banner + avatar + name)

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            ProfileBannerView(height: 250)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .bottom, spacing: 14) {
                    ZStack(alignment: .bottomTrailing) {
                        ProfileAvatarView(size: 96)
                        Button {
                            pickerTarget = .avatar
                        } label: {
                            Image(systemName: "camera.fill")
                                .font(.caption.bold())
                                .foregroundColor(.white)
                                .padding(7)
                                .background(Color.accentColor, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("تغيير صورة الملف الشخصي")
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.profileDisplayName)
                            .font(.title2.bold())
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                        Text(store.appleSignedIn
                             ? "مسجّل بـ Apple • هوية محلية"
                             : "ضيف • كل بياناتك على جهازك")
                            .font(.caption.bold())
                            .foregroundColor(.white.opacity(0.9))
                        Text("\(store.visibleEntries.count) عمل • \(store.favoriteEntries.count) مفضلة • \(completedCount) مكتمل")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.85))
                    }
                    Spacer()
                }

                Button {
                    pickerTarget = .banner
                } label: {
                    Label("تغيير الخلفية", systemImage: "photo.on.rectangle.angled")
                        .font(.footnote.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
    }

    private var completedCount: Int {
        store.visibleEntries.filter { $0.status == .completed || $0.isFinished }.count
    }

    // MARK: Username

    private var usernameSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("اليوزرنيم", systemImage: "person.text.rectangle.fill")
                .font(.title3.bold())
            HStack(spacing: 10) {
                TextField("اكتب اسمك أو يوزرنيمك", text: $usernameDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .submitLabel(.done)
                    .onSubmit { saveUsername() }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background(Color.secondary.opacity(0.12))
                    .cornerRadius(12)
                Button("حفظ") { saveUsername() }
                    .font(.headline)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.accentColor)
            }
            Text("يظهر في رأس الرئيسية والملف الشخصي وينحفظ على جهازك فقط. إذا سجّلت بـ Apple وكان فارغًا، ينعبّى من اسم Apple تلقائيًا.")
                .font(.caption)
                .foregroundColor(.secondary)
            if let usernameSavedMessage {
                Text(usernameSavedMessage)
                    .font(.footnote)
                    .foregroundColor(.green)
            }
        }
        .padding(.horizontal, 16)
    }

    private func saveUsername() {
        let trimmed = usernameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        store.profileUsername = trimmed
        usernameDraft = trimmed
        usernameSavedMessage = trimmed.isEmpty
            ? "مسحنا اليوزرنيم، بيظهر اسم Apple أو «ضيف»."
            : "انحفظ اليوزرنيم «\(trimmed)»."
    }

    // MARK: Stats

    private var watchedEpisodesTotal: Int {
        store.visibleEntries.reduce(0) { $0 + $1.watchedEpisodes }
    }

    private var knownWatchMinutes: Int {
        let runtimeById = Dictionary(
            store.entries.map { ($0.id, $0.episodeRuntimeMinutes) },
            uniquingKeysWith: { first, _ in first })
        return store.watchEvents
            .filter { $0.isHistorical != true }
            .reduce(0) { total, event in
                let duration: Int
                if let known = event.durationMinutes {
                    duration = known
                } else if let runtime = runtimeById[event.entryId] ?? nil {
                    duration = runtime
                } else {
                    duration = 0
                }
                return total + duration
            }
    }

    private var statsSection: some View {
        HStack(spacing: 10) {
            statChip(value: "\(store.visibleEntries.count)", title: "عمل", icon: "play.rectangle.fill")
            statChip(value: "\(watchedEpisodesTotal)", title: "حلقة", icon: "checkmark.circle.fill")
            statChip(
                value: MonthlySummaryData.formatMinutes(knownWatchMinutes),
                title: "مشاهدة معروفة المدة",
                icon: "clock.fill")
            statChip(value: "\(store.currentStreakDays())", title: "يوم سلسلة", icon: "flame.fill")
        }
        .padding(.horizontal, 16)
    }

    private func statChip(value: String, title: String, icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .foregroundColor(Color.accentColor)
            Text(value)
                .font(.subheadline.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.secondary.opacity(0.10))
        .cornerRadius(16)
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

    // MARK: Apple

    private var appleSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("حساب Apple", systemImage: "apple.logo")
                .font(.title3.bold())
            AppleSignInSection()
        }
        .padding(16)
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(18)
        .padding(.horizontal, 16)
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
