import AuthenticationServices
import Foundation

/// Optional built-in OAuth client ids. Empty for now: the user
/// creates their own AniList/MyAnimeList API app and pastes its
/// Client ID in Settings. If these are filled in a future build,
/// login works with one tap and the Client ID fields disappear
/// from Settings. Client ids are not secrets; never put a client
/// secret or token here.
enum EmbeddedClientIDs {
    static let anilist = ""
    static let myAnimeList = ""
}

/// App state: the local anime list, the per-episode watch history,
/// API credentials (Keychain), Stremio sync, AniList/MyAnimeList sync
/// and local notifications. Entries and events persist as JSON in
/// Documents; secrets live only in the Keychain.
@MainActor
final class Store: ObservableObject {
    @Published private(set) var entries: [AnimeEntry] = []
    @Published private(set) var watchEvents: [WatchEvent] = []
    /// Stremio items that could not be matched/imported, with the
    /// reason. Shown in Settings; never skipped silently.
    @Published private(set) var unmatchedItems: [UnmatchedStremioItem] = []
    /// What the last Stremio sync did per item and why (Nexep 2.6),
    /// shown in Settings and copyable. No secrets ever included.
    @Published private(set) var syncDiagnostics: [SyncDiagnosticEntry] = []
    /// Arabic message describing a data recovery, when one happened
    /// while loading (corrupt file quarantined / backup restored).
    @Published var dataRecoveryMessage: String?

    /// User's TMDB API key. Assigning persists it to the Keychain
    /// (an empty value deletes it).
    @Published var tmdbApiKey: String = "" {
        didSet {
            let trimmed = tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                Keychain.delete(account: Self.tmdbKeyAccount)
            } else {
                Keychain.save(trimmed, account: Self.tmdbKeyAccount)
            }
        }
    }

    @Published private(set) var stremioConnected: Bool = false
    @Published private(set) var stremioSyncing: Bool = false
    private var refreshingNextEpisodeInfo = false
    @Published var lastSyncMessage: String?
    @Published private(set) var lastSyncDate: Date?

    @Published private(set) var anilistConnected: Bool = false
    @Published private(set) var anilistSyncing: Bool = false
    @Published private(set) var anilistLoggingIn: Bool = false
    @Published var anilistMessage: String?
    /// AniList OAuth client id. Not a secret; kept in UserDefaults.
    @Published var anilistClientId: String = "" {
        didSet { UserDefaults.standard.set(anilistClientId, forKey: Self.anilistClientIdKey) }
    }

    @Published private(set) var malConnected: Bool = false
    @Published private(set) var malSyncing: Bool = false
    @Published private(set) var malLoggingIn: Bool = false
    @Published var malMessage: String?
    /// MyAnimeList OAuth client id. Not a secret; kept in UserDefaults.
    @Published var malClientId: String = "" {
        didSet { UserDefaults.standard.set(malClientId, forKey: Self.malClientIdKey) }
    }

    @Published private(set) var notificationsAuthorized: Bool = false
    /// Days before the «نسيت أنمي؟» reminder (0 = off, 7/14/30).
    @Published var staleReminderDays: Int = 14 {
        didSet {
            UserDefaults.standard.set(staleReminderDays, forKey: Self.staleReminderDaysKey)
            Task { await refreshNotifications() }
        }
    }
    /// Playback percent (50...100, default 85) at which the current
    /// Stremio episode counts as watched. Passed to
    /// `StremioService.watchedEpisodeSet` and included in the sync
    /// fingerprint, so changing it reprocesses items next sync.
    @Published var watchThresholdPercent: Int = 85 {
        didSet {
            let clamped = min(100, max(50, watchThresholdPercent))
            if clamped != watchThresholdPercent {
                watchThresholdPercent = clamped
            }
            UserDefaults.standard.set(clamped, forKey: Self.watchThresholdPercentKey)
        }
    }
    /// Local hour (0...23, default 20) for new-episode and
    /// «نسيت أنمي؟» notifications.
    @Published var notificationHour: Int = 20 {
        didSet {
            let clamped = min(23, max(0, notificationHour))
            if clamped != notificationHour {
                notificationHour = clamped
            }
            UserDefaults.standard.set(clamped, forKey: Self.notificationHourKey)
            Task { await refreshNotifications() }
        }
    }
    /// Immediate «سجّلنا حلقة» alert (with «تراجع») when Stremio
    /// sync records a genuinely new episode. Default on.
    @Published var trackedEpisodeNotificationsEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(
                trackedEpisodeNotificationsEnabled,
                forKey: Self.trackedEpisodeNotificationsEnabledKey
            )
        }
    }
    /// `watchThresholdPercent` as a 0.5...1.0 fraction.
    var watchThresholdFraction: Double {
        Double(min(100, max(50, watchThresholdPercent))) / 100.0
    }
    /// "system" / "light" / "dark".
    @Published var appearanceMode: String = "system" {
        didSet { UserDefaults.standard.set(appearanceMode, forKey: Self.appearanceModeKey) }
    }
    /// "rtl" (Arabic default) / "ltr".
    @Published var interfaceDirection: String = "rtl" {
        didSet { UserDefaults.standard.set(interfaceDirection, forKey: Self.interfaceDirectionKey) }
    }
    /// Accent colour hex (Nexep 2.7), applied app-wide via tint.
    @Published var accentColorHex: String = AccentTheme.defaultHex {
        didSet { UserDefaults.standard.set(accentColorHex, forKey: Self.accentColorHexKey) }
    }
    /// Region for TMDB watch providers (Nexep 2.7). Saudi default.
    @Published var watchRegion: String = "SA" {
        didSet { UserDefaults.standard.set(watchRegion, forKey: Self.watchRegionKey) }
    }
    /// Display-title language (Nexep 2.8): "english" (default,
    /// the user does not want Japanese titles) / "arabic" /
    /// "original". Changing it re-titles the whole list from the
    /// stored title variants.
    @Published var titleLanguage: String = "english" {
        didSet {
            UserDefaults.standard.set(titleLanguage, forKey: Self.titleLanguageKey)
            applyTitleLanguage()
        }
    }
    /// Home section ids the user hid in Settings (Nexep 2.7).
    @Published var hiddenHomeSections: [String] = [] {
        didSet { UserDefaults.standard.set(hiddenHomeSections, forKey: Self.hiddenHomeSectionsKey) }
    }

    func isHomeSectionVisible(_ id: String) -> Bool {
        !hiddenHomeSections.contains(id)
    }

    func setHomeSection(_ id: String, visible: Bool) {
        if visible {
            hiddenHomeSections.removeAll { $0 == id }
        } else if !hiddenHomeSections.contains(id) {
            hiddenHomeSections.append(id)
        }
    }
    /// Spoiler shield («درع حرق», Nexep 2.9): blur/hide stills,
    /// titles and overviews of unwatched episodes until tapped.
    @Published var spoilerShieldEnabled: Bool = false {
        didSet { UserDefaults.standard.set(spoilerShieldEnabled, forKey: Self.spoilerShieldKey) }
    }
    /// Sequel/new-season alerts via AniList relations (Nexep 2.9).
    @Published var sequelAlertsEnabled: Bool = true {
        didSet { UserDefaults.standard.set(sequelAlertsEnabled, forKey: Self.sequelAlertsKey) }
    }
    /// Trakt comments (Nexep 2.9): user-created API app client id
    /// (not a secret; tokens live in Keychain, no client secret —
    /// PKCE per Trakt's current docs).
    @Published var traktClientId: String = "" {
        didSet { UserDefaults.standard.set(traktClientId, forKey: Self.traktClientIdKey) }
    }
    @Published private(set) var traktConnected: Bool = false
    @Published private(set) var traktLoggingIn: Bool = false
    @Published var traktMessage: String?
    /// Remote-progress conflicts awaiting adopt/keep (Nexep 2.9).
    @Published private(set) var progressConflicts: [ProgressConflict] = []

    // MARK: Sign in with Apple (Nexep 3.1, local identity only)
    /// Apple user identifier is in the Keychain; name/email (only
    /// shared by Apple on first authorization) in UserDefaults.
    /// No server, no cloud sync — see AppleSignInService.
    @Published private(set) var appleSignedIn: Bool = false
    @Published private(set) var appleDisplayName: String?
    @Published private(set) var appleEmail: String?
    @Published var appleMessage: String?
    private let appleSignInService = AppleSignInService()

    // MARK: Sign in with Google (Nexep 3.2, local identity)
    /// Practical alternative to Apple sign-in, whose entitlement
    /// free SideStore signing cannot provision. User-created iOS
    /// OAuth Client ID (not a secret) in UserDefaults; tokens and
    /// the Google user id in Keychain; name/email/picture in
    /// UserDefaults. No server, no cloud sync — see
    /// GoogleSignInService.
    @Published var googleClientId: String = "" {
        didSet { UserDefaults.standard.set(googleClientId, forKey: Self.googleClientIdKey) }
    }
    @Published private(set) var googleSignedIn: Bool = false
    @Published private(set) var googleDisplayName: String?
    @Published private(set) var googleEmail: String?
    @Published private(set) var googlePictureURLString: String?
    @Published private(set) var googleSigningIn: Bool = false
    @Published var googleMessage: String?
    private let googleSignInService = GoogleSignInService()

    var hasGoogleClientId: Bool {
        !googleClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Profile (Nexep 3.1)
    /// Editable username, stored locally. Apple name fills it on
    /// sign-in only when it is still empty.
    @Published var profileUsername: String = "" {
        didSet { UserDefaults.standard.set(profileUsername, forKey: Self.profileUsernameKey) }
    }
    /// Remote image (poster/backdrop/character of a work in the
    /// list) chosen for the avatar/banner. A locally saved photo
    /// (Documents/profile-avatar.jpg / profile-banner.jpg) takes
    /// precedence when present; choosing a remote image clears it.
    @Published private(set) var profileAvatarURLString: String?
    @Published private(set) var profileBannerURLString: String?
    /// Bumped whenever a local profile image file changes, so
    /// views re-read it from disk.
    @Published private(set) var profileImageRevision: Int = 0

    /// Name shown in the home profile header («ضيف» as guest).
    var profileDisplayName: String {
        let username = profileUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        if !username.isEmpty { return username }
        if let googleDisplayName, !googleDisplayName.isEmpty { return googleDisplayName }
        if let googleEmail, let prefix = googleEmail.split(separator: "@").first,
           !prefix.isEmpty {
            return String(prefix)
        }
        if let appleDisplayName, !appleDisplayName.isEmpty { return appleDisplayName }
        if let appleEmail, let prefix = appleEmail.split(separator: "@").first,
           !prefix.isEmpty {
            return String(prefix)
        }
        return "ضيف"
    }

    /// Initials for the profile avatar (first letters of the
    /// first two name words, or «ض» for guest).
    var profileInitials: String {
        let words = profileDisplayName
            .split(separator: " ")
            .map(String.init)
            .filter { !$0.isEmpty }
        guard let first = words.first, let firstLetter = first.first else { return "ض" }
        if words.count > 1, let secondLetter = words[1].first {
            return "\(firstLetter)\(secondLetter)"
        }
        return String(firstLetter)
    }

    @Published private(set) var savedFriendList: SharedListExport?

    /// Smart recommendations («مقترح لك», Nexep 2.5), cached 24h.
    @Published private(set) var recommendations: [Recommendation] = []
    @Published private(set) var recommendationsLoading: Bool = false
    @Published var recommendationsMessage: String?
    private var dismissedRecommendationIds: Set<String> = []

    /// Trending/seasonal anime for the home row (Nexep 2.7),
    /// from TMDB discover; empty without a TMDB key.
    @Published private(set) var trendingAnime: [TMDBShow] = []
    @Published private(set) var trendingLoading: Bool = false

    /// Last time a background refresh ran (nil if never).
    @Published private(set) var lastBackgroundRefreshDate: Date?

    /// The AniList client id actually used for login: the built-in
    /// one when present, otherwise the one saved in Settings.
    var effectiveAniListClientId: String {
        EmbeddedClientIDs.anilist.isEmpty ? anilistClientId : EmbeddedClientIDs.anilist
    }

    var hasEmbeddedAniListClientId: Bool { !EmbeddedClientIDs.anilist.isEmpty }

    var effectiveMALClientId: String {
        EmbeddedClientIDs.myAnimeList.isEmpty ? malClientId : EmbeddedClientIDs.myAnimeList
    }

    var hasEmbeddedMALClientId: Bool { !EmbeddedClientIDs.myAnimeList.isEmpty }

    private static let tmdbKeyAccount = "tmdbApiKey"
    private static let stremioAuthAccount = "stremioAuthKey"
    private static let anilistTokenAccount = "anilistAccessToken"
    private static let malTokenAccount = "malAccessToken"
    private static let malRefreshTokenAccount = "malRefreshToken"
    private static let malTokenExpiryAccount = "malTokenExpiry"
    private static let anilistClientIdKey = "anilistClientId"
    private static let malClientIdKey = "malClientId"
    private static let lastSyncDateKey = "lastStremioSyncDate"
    private static let lastBackgroundRefreshDateKey = "lastBackgroundRefreshDate"
    private static let staleReminderDaysKey = "staleReminderDays"
    private static let watchThresholdPercentKey = "watchThresholdPercent"
    private static let notificationHourKey = "notificationHour"
    private static let trackedEpisodeNotificationsEnabledKey = "trackedEpisodeNotificationsEnabled"
    private static let appearanceModeKey = "appearanceMode"
    private static let interfaceDirectionKey = "interfaceDirection"
    private static let accentColorHexKey = "accentColorHex"
    private static let watchRegionKey = "watchRegion"
    private static let titleLanguageKey = "titleLanguage"
    private static let hiddenHomeSectionsKey = "hiddenHomeSections"
    private static let recommendationsCacheKey = "recommendationsCacheV1"
    private static let recommendationsCacheDateKey = "recommendationsCacheDateV1"
    private static let recommendationsFingerprintKey = "recommendationsFingerprintV1"
    private static let dismissedRecommendationsKey = "dismissedRecommendationsV1"
    private static let syncDiagnosticsKey = "syncDiagnosticsV1"
    private static let spoilerShieldKey = "spoilerShieldEnabledV1"
    private static let sequelAlertsKey = "sequelAlertsEnabledV1"
    private static let traktClientIdKey = "traktClientIdV1"
    private static let traktTokenAccount = "traktAccessToken"
    private static let traktRefreshTokenAccount = "traktRefreshToken"
    private static let traktTokenExpiryAccount = "traktTokenExpiry"
    private static let dismissedConflictsKey = "dismissedProgressConflictsV1"
    private static let googleClientIdKey = "googleClientIdV1"
    private static let googleUserIdAccount = "googleUserID"
    private static let googleAccessTokenAccount = "googleAccessToken"
    private static let googleRefreshTokenAccount = "googleRefreshToken"
    private static let googleTokenExpiryAccount = "googleTokenExpiry"
    private static let googleNameKey = "googleDisplayNameV1"
    private static let googleEmailKey = "googleEmailV1"
    private static let googlePictureKey = "googlePictureURLV1"
    private static let appleUserIdAccount = "appleUserID"
    private static let appleNameKey = "appleDisplayNameV1"
    private static let appleEmailKey = "appleEmailV1"
    private static let profileUsernameKey = "profileUsernameV1"
    private static let profileAvatarURLKey = "profileAvatarURLV1"
    private static let profileBannerURLKey = "profileBannerURLV1"

    private let tmdbService = TMDBService()
    private let stremioService = StremioService()
    private let externalSyncService = ExternalSyncService()
    private let externalImportService = ExternalImportService()
    private let oauthService = OAuthService()

    init() {
        let loadedEntries = Self.loadSafely([AnimeEntry].self, from: Self.entriesFileURL, label: "قائمتك")
        entries = loadedEntries.values
        let loadedEvents = Self.loadSafely([WatchEvent].self, from: Self.watchEventsFileURL, label: "سجل المشاهدة")
        watchEvents = loadedEvents.values
        let loadedUnmatched = Self.loadSafely(
            [UnmatchedStremioItem].self, from: Self.unmatchedFileURL, label: "العناصر غير المطابقة")
        unmatchedItems = loadedUnmatched.values
        if let data = UserDefaults.standard.data(forKey: Self.syncDiagnosticsKey),
           let decoded = try? JSONDecoder().decode([SyncDiagnosticEntry].self, from: data) {
            syncDiagnostics = decoded
        }
        let recoveryMessages = [loadedEntries.message, loadedEvents.message, loadedUnmatched.message]
            .compactMap { $0 }
        dataRecoveryMessage = recoveryMessages.isEmpty ? nil : recoveryMessages.joined(separator: "\n")
        // didSet does not fire during initialization, so loading the
        // saved key here does not rewrite the Keychain.
        tmdbApiKey = Keychain.load(account: Self.tmdbKeyAccount) ?? ""
        stremioConnected = Keychain.load(account: Self.stremioAuthAccount) != nil
        anilistConnected = Keychain.load(account: Self.anilistTokenAccount) != nil
        malConnected = Keychain.load(account: Self.malTokenAccount) != nil
        anilistClientId = UserDefaults.standard.string(forKey: Self.anilistClientIdKey) ?? ""
        malClientId = UserDefaults.standard.string(forKey: Self.malClientIdKey) ?? ""
        let storedDate = UserDefaults.standard.double(forKey: Self.lastSyncDateKey)
        lastSyncDate = storedDate > 0 ? Date(timeIntervalSince1970: storedDate) : nil
        let storedBackgroundDate = UserDefaults.standard.double(forKey: Self.lastBackgroundRefreshDateKey)
        lastBackgroundRefreshDate = storedBackgroundDate > 0
            ? Date(timeIntervalSince1970: storedBackgroundDate) : nil
        if UserDefaults.standard.object(forKey: Self.staleReminderDaysKey) != nil {
            staleReminderDays = UserDefaults.standard.integer(forKey: Self.staleReminderDaysKey)
        }
        if UserDefaults.standard.object(forKey: Self.watchThresholdPercentKey) != nil {
            watchThresholdPercent = min(100, max(50,
                UserDefaults.standard.integer(forKey: Self.watchThresholdPercentKey)))
        }
        if UserDefaults.standard.object(forKey: Self.notificationHourKey) != nil {
            notificationHour = min(23, max(0,
                UserDefaults.standard.integer(forKey: Self.notificationHourKey)))
        }
        if UserDefaults.standard.object(forKey: Self.trackedEpisodeNotificationsEnabledKey) != nil {
            trackedEpisodeNotificationsEnabled = UserDefaults.standard.bool(
                forKey: Self.trackedEpisodeNotificationsEnabledKey)
        }
        appearanceMode = UserDefaults.standard.string(forKey: Self.appearanceModeKey) ?? "system"
        interfaceDirection = UserDefaults.standard.string(forKey: Self.interfaceDirectionKey) ?? "rtl"
        accentColorHex = UserDefaults.standard.string(forKey: Self.accentColorHexKey)
            ?? AccentTheme.defaultHex
        watchRegion = UserDefaults.standard.string(forKey: Self.watchRegionKey) ?? "SA"
        titleLanguage = UserDefaults.standard.string(forKey: Self.titleLanguageKey) ?? "english"
        // 4.6: calmer home by default (continue + recommendations
        // + top 10 + weekly). Only when the user never saved a
        // choice; saved choices are respected untouched.
        hiddenHomeSections = UserDefaults.standard.stringArray(
            forKey: Self.hiddenHomeSectionsKey)
            ?? ["stats", "trending", "popular", "fresh"]
        if UserDefaults.standard.object(forKey: Self.spoilerShieldKey) != nil {
            spoilerShieldEnabled = UserDefaults.standard.bool(forKey: Self.spoilerShieldKey)
        }
        if UserDefaults.standard.object(forKey: Self.sequelAlertsKey) != nil {
            sequelAlertsEnabled = UserDefaults.standard.bool(forKey: Self.sequelAlertsKey)
        }
        traktClientId = UserDefaults.standard.string(forKey: Self.traktClientIdKey) ?? ""
        traktConnected = Keychain.load(account: Self.traktTokenAccount) != nil
        googleClientId = UserDefaults.standard.string(forKey: Self.googleClientIdKey) ?? ""
        googleSignedIn = Keychain.load(account: Self.googleUserIdAccount) != nil
            && Keychain.load(account: Self.googleAccessTokenAccount) != nil
        googleDisplayName = UserDefaults.standard.string(forKey: Self.googleNameKey)
        googleEmail = UserDefaults.standard.string(forKey: Self.googleEmailKey)
        googlePictureURLString = UserDefaults.standard.string(forKey: Self.googlePictureKey)
        appleSignedIn = Keychain.load(account: Self.appleUserIdAccount) != nil
        appleDisplayName = UserDefaults.standard.string(forKey: Self.appleNameKey)
        appleEmail = UserDefaults.standard.string(forKey: Self.appleEmailKey)
        profileUsername = UserDefaults.standard.string(forKey: Self.profileUsernameKey) ?? ""
        profileAvatarURLString = UserDefaults.standard.string(forKey: Self.profileAvatarURLKey)
        profileBannerURLString = UserDefaults.standard.string(forKey: Self.profileBannerURLKey)
        savedFriendList = Self.loadFriendList()
        dismissedRecommendationIds = Set(
            UserDefaults.standard.stringArray(forKey: Self.dismissedRecommendationsKey) ?? []
        )
        if let data = UserDefaults.standard.data(forKey: Self.recommendationsCacheKey),
           let cached = try? JSONDecoder().decode([Recommendation].self, from: data) {
            recommendations = cached
        }
        pruneRecommendations()
        // Tracked-episode «تراجع» action (Nexep 2.4): register the
        // category/delegate and route undo taps back into the store.
        NotificationService.registerCategoriesAndDelegate()
        NotificationService.onUndoTracked = { [weak self] entryId, episode in
            Task { @MainActor in
                self?.undoTrackedEpisode(entryId: entryId, episode: episode)
            }
        }
        // Existing Japanese titles become English on first 2.8
        // launch when an English variant is already stored.
        applyTitleLanguage()
        updateWidgetSummary()
        Task { await refreshNotificationStatus() }
    }

    // MARK: - Sign in with Apple (local identity)

    /// Programmatic flow (home profile header) via
    /// ASAuthorizationController, requesting name + email.
    func signInWithApple() {
        appleMessage = nil
        appleSignInService.onResult = { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let identity):
                self.applyAppleIdentity(identity)
            case .failure(let failure):
                self.appleMessage = failure.message
            }
        }
        appleSignInService.signIn()
    }

    /// Completion of the official SignInWithAppleButton in
    /// Settings (its onRequest sets the same name/email scopes).
    func handleAppleSignInCompletion(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            if let identity = AppleSignInService.identity(from: authorization.credential) {
                applyAppleIdentity(identity)
            } else {
                appleMessage = "وصلنا رد غير متوقع من Apple، فما سجّلنا دخول. أكمل كضيف، قائمتك ما تتأثر."
            }
        case .failure(let error):
            appleMessage = AppleSignInService.failureMessage(for: error)
        }
    }

    private func applyAppleIdentity(_ identity: AppleIdentity) {
        Keychain.save(identity.userID, account: Self.appleUserIdAccount)
        // Apple shares name/email only on the first authorization;
        // never overwrite a stored value with an absent one.
        if let name = identity.name {
            appleDisplayName = name
            UserDefaults.standard.set(name, forKey: Self.appleNameKey)
        }
        if let email = identity.email {
            appleEmail = email
            UserDefaults.standard.set(email, forKey: Self.appleEmailKey)
        }
        appleSignedIn = true
        if profileUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let name = identity.name {
            profileUsername = name
        }
        appleMessage = "تم تسجيل الدخول بـ Apple. هذي هوية محلية على جهازك فقط: ما فيه خادم ولا مزامنة سحابية، وقائمتك تبقى على جهازك."
    }

    /// Signs out locally only: clears the stored Apple identity.
    /// The list, history and every other connection are untouched,
    /// and Apple itself is not contacted.
    func signOutApple() {
        Keychain.delete(account: Self.appleUserIdAccount)
        UserDefaults.standard.removeObject(forKey: Self.appleNameKey)
        UserDefaults.standard.removeObject(forKey: Self.appleEmailKey)
        appleSignedIn = false
        appleDisplayName = nil
        appleEmail = nil
        appleMessage = "تم تسجيل الخروج محليًا. قائمتك وتقدمك ما تغيّروا."
    }

    /// Checks the stored Apple credential state when the app
    /// opens / returns to foreground. A revoked or unknown
    /// credential clears the local identity so the header never
    /// shows a stale name.
    func refreshAppleCredentialState() {
        guard let userID = Keychain.load(account: Self.appleUserIdAccount) else {
            if appleSignedIn { appleSignedIn = false }
            return
        }
        AppleSignInService.credentialState(forUserID: userID) { [weak self] state in
            guard let self else { return }
            switch state {
            case .authorized:
                self.appleSignedIn = true
            case .revoked, .notFound:
                self.signOutApple()
                self.appleMessage = "تسجيل دخول Apple ما عاد صالح (أُلغي أو حُذف)، فمسحنا الهوية المحلية. قائمتك ما تأثرت وتقدر تسجّل من جديد أو تكمل كضيف."
            default:
                // Transferred/unknown states: keep the local
                // identity rather than guessing.
                break
            }
        }
    }

    // MARK: - Sign in with Google (local identity)

    /// Authorization code + PKCE through Google's official page;
    /// the app never sees the password. On success the profile
    /// (name/email/picture) fills the local profile.
    func signInWithGoogle() async {
        guard !googleSigningIn else { return }
        googleMessage = nil
        guard hasGoogleClientId else {
            googleMessage = GoogleSignInError.missingClientId.errorDescription
            return
        }
        googleSigningIn = true
        defer { googleSigningIn = false }
        do {
            let result = try await googleSignInService.signIn(clientId: googleClientId)
            saveGoogleTokens(result.tokens)
            applyGoogleIdentity(result.identity)
            googleMessage = "تم تسجيل الدخول بـ Google. هذي هوية محلية على جهازك فقط: ما فيه خادم Nexep ولا مزامنة سحابية، وقائمتك ومفضلتك تبقى على جهازك."
        } catch {
            googleMessage = (error as? LocalizedError)?.errorDescription
                ?? "تعذّر تسجيل الدخول بـ Google. أكمل كضيف، قائمتك ما تتأثر."
        }
    }

    /// Refreshes the Google profile when the app opens: renews
    /// the access token first when it expired (or is about to),
    /// then re-reads userinfo. A revoked grant clears the local
    /// identity with a clear message; a network failure keeps it.
    func refreshGoogleProfile() async {
        guard googleSignedIn else { return }
        guard hasGoogleClientId else { return }
        do {
            let accessToken = try await validGoogleAccessToken()
            let identity = try await googleSignInService.fetchUserInfo(
                accessToken: accessToken)
            applyGoogleIdentity(identity)
        } catch let error as GoogleSignInError {
            if case .network = error { return }
            signOutGoogle(revoke: false)
            googleMessage = "تسجيل دخول Google ما عاد صالح، فمسحنا الهوية المحلية. قائمتك ما تأثرت وتقدر تسجّل من جديد أو تكمل كضيف."
        } catch {
            // Unknown failure: keep the local identity.
        }
    }

    private func validGoogleAccessToken() async throws -> String {
        let expiry = Keychain.load(account: Self.googleTokenExpiryAccount)
            .flatMap(Double.init)
            .map { Date(timeIntervalSince1970: $0) }
        if let token = Keychain.load(account: Self.googleAccessTokenAccount),
           let expiry, expiry.timeIntervalSinceNow > 300 {
            return token
        }
        guard let refreshToken = Keychain.load(account: Self.googleRefreshTokenAccount) else {
            if let token = Keychain.load(account: Self.googleAccessTokenAccount) {
                return token
            }
            throw GoogleSignInError.invalidCallback
        }
        let tokens = try await googleSignInService.refresh(
            clientId: googleClientId, refreshToken: refreshToken)
        saveGoogleTokens(tokens)
        return tokens.accessToken
    }

    private func saveGoogleTokens(_ tokens: GoogleTokens) {
        Keychain.save(tokens.accessToken, account: Self.googleAccessTokenAccount)
        // Google does not always return a new refresh token;
        // never overwrite the stored one with an absent value.
        if let refreshToken = tokens.refreshToken, !refreshToken.isEmpty {
            Keychain.save(refreshToken, account: Self.googleRefreshTokenAccount)
        }
        if let expiresAt = tokens.expiresAt {
            Keychain.save(
                String(expiresAt.timeIntervalSince1970),
                account: Self.googleTokenExpiryAccount)
        }
    }

    private func applyGoogleIdentity(_ identity: GoogleIdentity) {
        Keychain.save(identity.userID, account: Self.googleUserIdAccount)
        if let name = identity.name {
            googleDisplayName = name
            UserDefaults.standard.set(name, forKey: Self.googleNameKey)
        }
        if let email = identity.email {
            googleEmail = email
            UserDefaults.standard.set(email, forKey: Self.googleEmailKey)
        }
        if let picture = identity.pictureURLString {
            googlePictureURLString = picture
            UserDefaults.standard.set(picture, forKey: Self.googlePictureKey)
        }
        googleSignedIn = true
        if profileUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let name = identity.name {
            profileUsername = name
        }
        profileImageRevision += 1
    }

    /// Signs out: best-effort token revocation at Google, then
    /// clears the local identity and tokens. The Client ID, the
    /// list, favorites and every other connection stay untouched.
    func signOutGoogle(revoke: Bool = true) {
        let tokenToRevoke = Keychain.load(account: Self.googleRefreshTokenAccount)
            ?? Keychain.load(account: Self.googleAccessTokenAccount)
        Keychain.delete(account: Self.googleUserIdAccount)
        Keychain.delete(account: Self.googleAccessTokenAccount)
        Keychain.delete(account: Self.googleRefreshTokenAccount)
        Keychain.delete(account: Self.googleTokenExpiryAccount)
        UserDefaults.standard.removeObject(forKey: Self.googleNameKey)
        UserDefaults.standard.removeObject(forKey: Self.googleEmailKey)
        UserDefaults.standard.removeObject(forKey: Self.googlePictureKey)
        googleSignedIn = false
        googleDisplayName = nil
        googleEmail = nil
        googlePictureURLString = nil
        profileImageRevision += 1
        googleMessage = "تم تسجيل الخروج من Google محليًا. قائمتك وتقدمك ما تغيّروا."
        if revoke, let tokenToRevoke {
            Task { await googleSignInService.revoke(token: tokenToRevoke) }
        }
    }

    // MARK: - Profile images (avatar + banner)

    private static var profileAvatarFileURL: URL {
        documentsURL.appendingPathComponent("profile-avatar.jpg")
    }

    private static var profileBannerFileURL: URL {
        documentsURL.appendingPathComponent("profile-banner.jpg")
    }

    /// Local photo file for the avatar, if the user picked one
    /// from the photo library.
    var profileAvatarFileURL: URL? {
        _ = profileImageRevision
        let url = Self.profileAvatarFileURL
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var profileBannerFileURL: URL? {
        _ = profileImageRevision
        let url = Self.profileBannerFileURL
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var profileAvatarRemoteURL: URL? {
        // A work image the user chose wins; otherwise the Google
        // account picture shows when signed in with Google.
        if let chosen = profileAvatarURLString.flatMap(URL.init(string:)) {
            return chosen
        }
        return googlePictureURLString.flatMap(URL.init(string:))
    }

    var profileBannerRemoteURL: URL? {
        profileBannerURLString.flatMap(URL.init(string:))
    }

    /// Chooses a work image (poster/backdrop/character URL) as
    /// the avatar. Clears any local photo so the choice shows.
    func setProfileAvatar(remoteURLString: String) {
        try? FileManager.default.removeItem(at: Self.profileAvatarFileURL)
        profileAvatarURLString = remoteURLString
        UserDefaults.standard.set(remoteURLString, forKey: Self.profileAvatarURLKey)
        profileImageRevision += 1
    }

    func setProfileBanner(remoteURLString: String) {
        try? FileManager.default.removeItem(at: Self.profileBannerFileURL)
        profileBannerURLString = remoteURLString
        UserDefaults.standard.set(remoteURLString, forKey: Self.profileBannerURLKey)
        profileImageRevision += 1
    }

    /// Saves a photo-library image into the app's Documents.
    /// Returns false when the data could not be written.
    @discardableResult
    func setProfileAvatar(imageData: Data) -> Bool {
        guard (try? imageData.write(to: Self.profileAvatarFileURL, options: [.atomic])) != nil
        else { return false }
        profileAvatarURLString = nil
        UserDefaults.standard.removeObject(forKey: Self.profileAvatarURLKey)
        profileImageRevision += 1
        return true
    }

    @discardableResult
    func setProfileBanner(imageData: Data) -> Bool {
        guard (try? imageData.write(to: Self.profileBannerFileURL, options: [.atomic])) != nil
        else { return false }
        profileBannerURLString = nil
        UserDefaults.standard.removeObject(forKey: Self.profileBannerURLKey)
        profileImageRevision += 1
        return true
    }

    func clearProfileAvatar() {
        try? FileManager.default.removeItem(at: Self.profileAvatarFileURL)
        profileAvatarURLString = nil
        UserDefaults.standard.removeObject(forKey: Self.profileAvatarURLKey)
        profileImageRevision += 1
    }

    func clearProfileBanner() {
        try? FileManager.default.removeItem(at: Self.profileBannerFileURL)
        profileBannerURLString = nil
        UserDefaults.standard.removeObject(forKey: Self.profileBannerURLKey)
        profileImageRevision += 1
    }

    /// Favorite works for the profile page, most recently
    /// watched first. Hidden entries are excluded, as elsewhere.
    var favoriteEntries: [AnimeEntry] {
        visibleEntries
            .filter { $0.favorite }
            .sorted { ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast) }
    }

    var hasTMDBKey: Bool {
        !tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Re-titles every entry from its stored variants according
    /// to `titleLanguage` (Nexep 2.8). Manual match corrections
    /// keep their identity; only the display title changes, and
    /// only when a variant for the chosen language is known.
    func applyTitleLanguage() {
        var changed = false
        for index in entries.indices {
            let before = entries[index]
            // Capture the current display title into its variant
            // slot first, so switching language back never loses
            // the Arabic/English name (Nexep 3.0).
            normalizeTitle(of: &entries[index])
            if entries[index] != before { changed = true }
        }
        if changed { saveEntries() }
    }

    /// Normalizes one entry's title variants and display title:
    /// captures an Arabic title before it is replaced, and in
    /// English mode never leaves a Japanese display title when an
    /// English/Latin variant is known.
    func normalizeTitle(of entry: inout AnimeEntry) {
        if entry.arabicTitle == nil, AnimeEntry.looksArabic(entry.title) {
            entry.arabicTitle = entry.title
        }
        // Drop a polluted englishTitle (Arabic/Japanese stored as
        // "English" by older sync paths) and capture a Latin
        // display title as the English variant.
        if let english = entry.englishTitle,
           AnimeEntry.looksArabic(english) || AnimeEntry.looksJapanese(english) {
            if entry.arabicTitle == nil, AnimeEntry.looksArabic(english) {
                entry.arabicTitle = english
            }
            entry.englishTitle = nil
        }
        if (entry.englishTitle ?? "").isEmpty,
           !AnimeEntry.looksArabic(entry.title),
           !AnimeEntry.looksJapanese(entry.title),
           !entry.title.trimmingCharacters(in: .whitespaces).isEmpty {
            entry.englishTitle = entry.title
        }
        entry.title = entry.preferredTitle(language: titleLanguage)
    }

    // MARK: - Persistence

    private static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    private static var entriesFileURL: URL {
        documentsURL.appendingPathComponent("anime-list.json")
    }

    private static var watchEventsFileURL: URL {
        documentsURL.appendingPathComponent("watch-events.json")
    }

    private static var unmatchedFileURL: URL {
        documentsURL.appendingPathComponent("unmatched-stremio.json")
    }

    private static var friendListFileURL: URL {
        documentsURL.appendingPathComponent("friend-list.json")
    }

    private static func loadFriendList() -> SharedListExport? {
        guard let data = try? Data(contentsOf: friendListFileURL) else { return nil }
        return try? makeDecoder().decode(SharedListExport.self, from: data)
    }

    /// Persists the last imported friend list (name + date +
    /// entries) so comparison survives closing the app.
    func saveFriendList(_ export: SharedListExport) {
        savedFriendList = export
        if let data = try? Self.makeEncoder().encode(export) {
            Self.rotateBackups(for: Self.friendListFileURL, newData: data)
            try? data.write(to: Self.friendListFileURL, options: [.atomic])
        }
    }

    func clearFriendList() {
        savedFriendList = nil
        try? FileManager.default.removeItem(at: Self.friendListFileURL)
    }

    private static func backupURL(for url: URL, slot: Int) -> URL {
        url.deletingPathExtension()
            .appendingPathExtension("backup-\(slot).json")
    }

    /// Result of a safe load: recovered values plus an Arabic
    /// explanation when anything unusual happened.
    private struct LoadResult<T> {
        var values: [T]
        var message: String?
    }

    /// Lossy array decoding: valid elements survive even when a few
    /// elements are corrupt; the skipped count is reported.
    private struct LossyArray<T: Decodable>: Decodable {
        var values: [T] = []
        var skipped: Int = 0

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            while !container.isAtEnd {
                if let value = try? container.decode(T.self) {
                    values.append(value)
                } else {
                    skipped += 1
                    // Consume the broken element so decoding can continue.
                    _ = try? container.decode(AnyDecodablePlaceholder.self)
                }
            }
        }
    }

    private struct AnyDecodablePlaceholder: Decodable {
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() { return }
            if (try? container.decode(Bool.self)) != nil { return }
            if (try? container.decode(Double.self)) != nil { return }
            if (try? container.decode(String.self)) != nil { return }
            if (try? container.decode([AnyDecodablePlaceholder].self)) != nil { return }
            _ = try? container.decode([String: AnyDecodablePlaceholder].self)
        }
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    /// Loads a JSON array file without ever turning a decode
    /// failure into an empty, overwritable list:
    /// 1. Normal decode.
    /// 2. Lossy decode (keep valid elements, count skipped).
    /// 3. Quarantine the corrupt file with a timestamped name and
    ///    restore the newest valid rotating backup.
    /// A missing file is a fresh install: empty, no message.
    private static func loadSafely<T: Codable>(
        _ type: [T].Type,
        from url: URL,
        label: String
    ) -> LoadResult<T> {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return LoadResult(values: [], message: nil)
        }
        let decoder = makeDecoder()
        if let values = try? decoder.decode([T].self, from: data) {
            return LoadResult(values: values, message: nil)
        }
        if let lossy = try? decoder.decode(LossyArray<T>.self, from: data),
           !lossy.values.isEmpty {
            quarantine(url)
            writeAtomically(lossy.values, to: url)
            return LoadResult(
                values: lossy.values,
                message: "وجدنا \(lossy.skipped) عنصرًا تالفًا في \(label) وتجاوزناه، وبقية بياناتك سليمة. حُفظ الملف الأصلي جانبًا للمراجعة."
            )
        }
        quarantine(url)
        for slot in 1...3 {
            let backup = backupURL(for: url, slot: slot)
            guard let backupData = try? Data(contentsOf: backup),
                  let values = try? decoder.decode([T].self, from: backupData)
            else {
                continue
            }
            writeAtomically(values, to: url)
            return LoadResult(
                values: values,
                message: "تعذّرت قراءة ملف \(label)، فاسترجعنا أحدث نسخة احتياطية سليمة (\(values.count) عنصر). الملف التالف محفوظ جانبًا ولم يُحذف."
            )
        }
        return LoadResult(
            values: [],
            message: "تعذّرت قراءة ملف \(label) ولم نجد نسخة احتياطية سليمة. الملف التالف محفوظ جانبًا باسم مؤرخ ولم يُكتب فوقه."
        )
    }

    private static func quarantine(_ url: URL) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let destination = url.deletingPathExtension()
            .appendingPathExtension("corrupt-\(stamp).json")
        try? FileManager.default.moveItem(at: url, to: destination)
    }

    @discardableResult
    private static func writeAtomically<T: Encodable>(_ values: [T], to url: URL) -> Bool {
        guard let data = try? makeEncoder().encode(values) else { return false }
        do {
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    /// Rotates backups (current -> backup-1 -> backup-2 -> backup-3)
    /// when the on-disk content is about to change.
    private static func rotateBackups(for url: URL, newData: Data) {
        guard let existing = try? Data(contentsOf: url),
              !existing.isEmpty,
              existing != newData
        else {
            return
        }
        let fileManager = FileManager.default
        for slot in stride(from: 3, through: 2, by: -1) {
            let source = backupURL(for: url, slot: slot - 1)
            let destination = backupURL(for: url, slot: slot)
            if fileManager.fileExists(atPath: source.path) {
                try? fileManager.removeItem(at: destination)
                try? fileManager.copyItem(at: source, to: destination)
            }
        }
        let first = backupURL(for: url, slot: 1)
        try? fileManager.removeItem(at: first)
        try? existing.write(to: first, options: [.atomic])
    }

    /// Saves with rotating backups and an empty-overwrite guard: an
    /// empty list never replaces existing non-empty data unless the
    /// caller explicitly allows it (user deleted everything).
    private func saveSafely<T: Codable>(_ values: [T], to url: URL, allowEmpty: Bool) {
        guard let data = try? Self.makeEncoder().encode(values) else { return }
        if values.isEmpty, !allowEmpty,
           let existing = try? Data(contentsOf: url), !existing.isEmpty,
           let decoded = try? Self.makeDecoder().decode([T].self, from: existing),
           !decoded.isEmpty {
            dataRecoveryMessage = "منعنا حفظ قائمة فارغة فوق بيانات موجودة حمايةً لقائمتك. إذا كنت تريد حذف كل شيء فعلًا، احذف العناصر بنفسك من القائمة."
            return
        }
        Self.rotateBackups(for: url, newData: data)
        try? data.write(to: url, options: [.atomic])
    }

    private func saveEntries(allowEmpty: Bool = false) {
        saveSafely(entries, to: Self.entriesFileURL, allowEmpty: allowEmpty)
        updateWidgetSummary()
    }

    private func saveWatchEvents(allowEmpty: Bool = false) {
        saveSafely(watchEvents, to: Self.watchEventsFileURL, allowEmpty: allowEmpty)
    }

    private func saveUnmatchedItems(allowEmpty: Bool = false) {
        saveSafely(unmatchedItems, to: Self.unmatchedFileURL, allowEmpty: allowEmpty)
    }

    // MARK: - Watch history

    /// Events for one entry, newest first.
    func events(for entry: AnimeEntry) -> [WatchEvent] {
        watchEvents
            .filter { $0.entryId == entry.id }
            .sorted { $0.date > $1.date }
    }

    /// Records one event per newly watched episode in `episodes`,
    /// skipping episodes that already have an event (no duplicates
    /// when the same progress is reported twice).
    private func recordEvents(
        entryId: UUID,
        episodes: Set<Int>,
        date: Date,
        source: WatchSource,
        durationMinutes: Int?,
        isHistorical: Bool = false
    ) {
        guard !episodes.isEmpty else { return }
        var added = false
        for episode in episodes.sorted() where episode > 0 {
            let exists = watchEvents.contains {
                $0.entryId == entryId && $0.episode == episode
            }
            if !exists {
                watchEvents.append(WatchEvent(
                    entryId: entryId,
                    episode: episode,
                    date: date,
                    source: source,
                    durationMinutes: durationMinutes,
                    isHistorical: isHistorical ? true : nil
                ))
                added = true
            }
        }
        if added {
            saveWatchEvents()
        }
    }

    /// Compatibility wrapper: events for (from, to].
    private func recordEvents(
        entryId: UUID,
        from oldCount: Int,
        to newCount: Int,
        date: Date,
        source: WatchSource,
        durationMinutes: Int?
    ) {
        guard newCount > oldCount else { return }
        recordEvents(
            entryId: entryId,
            episodes: Set((oldCount + 1)...newCount),
            date: date,
            source: source,
            durationMinutes: durationMinutes
        )
    }

    /// Removes history events for episodes no longer watched.
    private func removeEvents(entryId: UUID, episodes: Set<Int>) {
        guard !episodes.isEmpty else { return }
        let before = watchEvents.count
        watchEvents.removeAll { $0.entryId == entryId && episodes.contains($0.episode) }
        if watchEvents.count != before {
            saveWatchEvents(allowEmpty: true)
        }
    }

    /// Drops history events above a corrected (lower) progress value.
    private func trimEvents(entryId: UUID, to count: Int) {
        let before = watchEvents.count
        watchEvents.removeAll { $0.entryId == entryId && $0.episode > count }
        if watchEvents.count != before {
            saveWatchEvents(allowEmpty: true)
        }
    }

    /// Reconciles history with an exact watched-set change:
    /// events added for newly watched, removed for unwatched.
    private func reconcileEvents(
        entryId: UUID,
        oldSet: Set<Int>,
        newSet: Set<Int>,
        date: Date,
        source: WatchSource,
        durationMinutes: Int?
    ) {
        recordEvents(
            entryId: entryId,
            episodes: newSet.subtracting(oldSet),
            date: date,
            source: source,
            durationMinutes: durationMinutes
        )
        removeEvents(entryId: entryId, episodes: oldSet.subtracting(newSet))
    }

    // MARK: - Entry lookup

    func contains(tmdbId: Int) -> Bool {
        entries.contains { $0.tmdbId == tmdbId }
    }

    /// Kind-aware TMDB lookup (Nexep 3.1): TMDB TV and movie id
    /// spaces overlap, so a film and a series can share an id.
    func contains(tmdbId: Int, kind: MediaKind, isFilmFormat: Bool) -> Bool {
        entries.contains {
            $0.tmdbId == tmdbId
                && $0.effectiveKind == kind
                && $0.isMovie == isFilmFormat
        }
    }

    /// Quick rating from the home «بانتظار تقييمك» card: saves
    /// immediately, preserving everything else on the entry.
    func setRating(_ entry: AnimeEntry, rating: Double) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].rating = min(10, max(0, rating))
        saveEntries()
    }

    func entry(tmdbId: Int) -> AnimeEntry? {
        entries.first { $0.tmdbId == tmdbId }
    }

    func entry(id: UUID) -> AnimeEntry? {
        entries.first { $0.id == id }
    }

    /// Entries not hidden from tracking. Most UI lists, stats and
    /// syncs should use this instead of `entries`.
    var visibleEntries: [AnimeEntry] {
        entries.filter { !$0.isHiddenFromTracking }
    }

    /// Entries the user hid from tracking (for a «المخفية» section).
    var hiddenEntries: [AnimeEntry] {
        entries.filter { $0.isHiddenFromTracking }
    }

    /// Hides/unhides an entry from tracking. Hidden entries keep
    /// their progress untouched and are excluded from stale
    /// reminders, notifications, automatic Stremio/AniList/MAL
    /// sync, next-episode refresh and the widget summary. While
    /// hidden, Stremio sync only advances the baseline/fingerprint,
    /// so unhiding never makes progress jump by the episodes
    /// watched in the meantime (they stay unrecorded until a
    /// genuinely new episode appears after unhiding).
    func setHidden(_ entry: AnimeEntry, hidden: Bool) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].hiddenFromTracking = hidden ? true : nil
        if !hidden {
            // Episodes watched while hidden advanced the baseline
            // without being applied; rewind it to what is actually
            // counted locally so the next sync picks them up
            // (manually removed episodes stay removed). Nexep 2.6.
            let counted = entries[index].watchedSet
            entries[index].lastSyncedStremioEpisodeNumbers =
                entries[index].lastSyncedStremioEpisodeNumbers?
                    .filter { counted.contains($0) }
            entries[index].lastStremioFingerprint = nil
        }
        saveEntries()
        Task { await refreshNotifications() }
    }

    /// «تراجع» from a tracked-episode notification: removes the
    /// episode from the watched set and the history, then
    /// reschedules notifications. The Stremio baseline is left
    /// as-is, so re-syncing the same Stremio state will not
    /// re-add (or re-notify) the episode.
    func undoTrackedEpisode(entryId: UUID, episode: Int) {
        guard episode > 0,
              let index = entries.firstIndex(where: { $0.id == entryId })
        else { return }
        var updated = entries[index]
        var newSet = updated.watchedSet
        guard newSet.contains(episode) else { return }
        newSet.remove(episode)
        updated.setWatchedSet(newSet)
        var removed = Set(updated.manuallyRemovedEpisodeNumbers ?? [])
        removed.insert(episode)
        updated.manuallyRemovedEpisodeNumbers = removed.sorted()
        if updated.status == .completed {
            updated.status = newSet.isEmpty ? .plan : .watching
        }
        removeEvents(entryId: entryId, episodes: [episode])
        if newSet.isEmpty {
            updated.lastWatched = nil
        } else if let latest = watchEvents
            .filter({ $0.entryId == entryId })
            .map(\.date)
            .max() {
            updated.lastWatched = latest
        }
        entries[index] = updated
        saveEntries()
        Task { await refreshNotifications() }
    }

    private func index(matching candidate: AnimeEntry) -> Int? {
        if let tmdbId = candidate.tmdbId,
           let index = entries.firstIndex(where: { $0.tmdbId == tmdbId }) {
            return index
        }
        if let malId = candidate.malId,
           let index = entries.firstIndex(where: { $0.malId == malId }) {
            return index
        }
        if let anilistId = candidate.anilistId,
           let index = entries.firstIndex(where: { $0.anilistId == anilistId }) {
            return index
        }
        if let imdbId = candidate.imdbId, !imdbId.isEmpty,
           let index = entries.firstIndex(where: { $0.imdbId == imdbId }) {
            return index
        }
        if let stremioId = candidate.stremioId, !stremioId.isEmpty,
           let index = entries.firstIndex(where: { $0.stremioId == stremioId }) {
            return index
        }
        // Match on any title variant, so a display-title language
        // change (2.8) never creates a duplicate entry.
        let candidateTitles = Set(
            [candidate.title, candidate.originalTitle,
             candidate.englishTitle ?? "", candidate.arabicTitle ?? ""]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty })
        if !candidateTitles.isEmpty,
           let index = entries.firstIndex(where: { entry in
               let titles = [entry.title, entry.originalTitle,
                             entry.englishTitle ?? "", entry.arabicTitle ?? ""]
               return titles.contains {
                   candidateTitles.contains(
                       $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
               }
           }) {
            return index
        }
        return nil
    }

    // MARK: - Entry mutations

    /// Inserts a new entry or merges into the existing one (matched by
    /// TMDB / MAL / AniList / IMDb / Stremio id, then title).
    ///
    /// Merge rules (Nexep 2.3):
    /// - Rating, favorite, notes and watch history are preserved.
    /// - A manually set status (`statusManuallySet`) is never
    ///   overwritten by sync/import, except genuine completion:
    ///   every known episode watched moves it to `.completed`.
    /// - Stremio candidates carry `lastSyncedStremioEpisodeNumbers`
    ///   as the remote set. Only episodes new relative to the
    ///   previously synced baseline are added, so a manual
    ///   correction 8 -> {1,2,3} survives re-syncing Stremio {1...8}
    ///   (no change, no new events), and a later Stremio {1...9}
    ///   adds only episode 9 -> {1,2,3,9}.
    /// - Manual/import candidates (Discover, Friends) never lower
    ///   or raise existing progress and never change its status.
    @discardableResult
    func addOrUpdate(
        _ candidate: AnimeEntry,
        source: WatchSource = .manual,
        historicalImport: Bool = false,
        forceStremioReconcile: Bool = false
    ) -> AnimeEntry {
        guard let index = index(matching: candidate) else {
            var inserted = candidate
            normalizeTitle(of: &inserted)
            inserted.normalizeProgress()
            entries.append(inserted)
            sortEntries()
            saveEntries()
            // First import of existing progress is historical: it
            // must not inflate this week's stats or the streak.
            let historical = historicalImport || source == .stremio
            recordEvents(
                entryId: inserted.id,
                episodes: inserted.watchedSet,
                date: inserted.lastWatched ?? Date(),
                source: historical ? .imported : source,
                durationMinutes: inserted.episodeRuntimeMinutes,
                isHistorical: historical
            )
            return inserted
        }

        let existing = entries[index]
        if source == .stremio, existing.isHiddenFromTracking {
            // Hidden from tracking: automatic Stremio sync must not
            // touch progress/status/history. Only the baseline and
            // fingerprint advance, so unhiding later does not make
            // progress jump by episodes watched while hidden.
            var updated = existing
            updated.lastSyncedStremioEpisodeNumbers =
                candidate.lastSyncedStremioEpisodeNumbers
                ?? existing.lastSyncedStremioEpisodeNumbers
            updated.lastStremioFingerprint =
                candidate.lastStremioFingerprint ?? existing.lastStremioFingerprint
            if updated != existing {
                entries[index] = updated
                saveEntries()
            }
            return updated
        }

        var merged = candidate
        merged.id = existing.id
        merged.rating = existing.rating
        merged.favorite = existing.favorite
        merged.notes = existing.notes
        merged.tmdbId = candidate.tmdbId ?? existing.tmdbId
        merged.imdbId = candidate.imdbId ?? existing.imdbId
        merged.stremioId = candidate.stremioId ?? existing.stremioId
        merged.anilistId = candidate.anilistId ?? existing.anilistId
        merged.malId = candidate.malId ?? existing.malId
        merged.nextEpisodeNumber = candidate.nextEpisodeNumber ?? existing.nextEpisodeNumber
        merged.nextEpisodeAirDate = candidate.nextEpisodeAirDate ?? existing.nextEpisodeAirDate
        merged.lastEpisodeNumber = candidate.lastEpisodeNumber ?? existing.lastEpisodeNumber
        merged.lastEpisodeAirDate = candidate.lastEpisodeAirDate ?? existing.lastEpisodeAirDate
        merged.episodeRuntimeMinutes = candidate.episodeRuntimeMinutes ?? existing.episodeRuntimeMinutes
        merged.reminderSnoozedUntil = existing.reminderSnoozedUntil
        merged.seasons = candidate.seasons ?? existing.seasons
        merged.externalSeasonMappings = existing.externalSeasonMappings
        merged.mediaKind = candidate.mediaKind ?? existing.mediaKind
        merged.isFilmFormat = candidate.isFilmFormat ?? existing.isFilmFormat
        merged.firstAirYear = candidate.firstAirYear ?? existing.firstAirYear
        merged.englishTitle = candidate.englishTitle ?? existing.englishTitle
        merged.statusManuallySet = existing.statusManuallySet
        merged.matchManuallyCorrected = existing.matchManuallyCorrected
        merged.lastAniListUploadFingerprint = existing.lastAniListUploadFingerprint
        merged.lastMALUploadFingerprint = existing.lastMALUploadFingerprint
        merged.hiddenFromTracking = existing.hiddenFromTracking
        merged.manuallyRemovedEpisodeNumbers = existing.manuallyRemovedEpisodeNumbers
        merged.upcomingEpisodes = candidate.upcomingEpisodes ?? existing.upcomingEpisodes
        merged.specialsEpisodeCount = candidate.specialsEpisodeCount ?? existing.specialsEpisodeCount
        if existing.matchManuallyCorrected == true {
            // User corrected this match by hand: sync updates
            // progress only, never identity metadata.
            merged.tmdbId = existing.tmdbId
            merged.title = existing.title
            merged.originalTitle = existing.originalTitle
            merged.posterPath = existing.posterPath
            merged.overview = existing.overview
            merged.genres = existing.genres
            merged.seasons = existing.seasons
            merged.firstAirYear = existing.firstAirYear
            merged.englishTitle = existing.englishTitle
            if existing.totalEpisodes > 0 {
                merged.totalEpisodes = existing.totalEpisodes
            }
        }
        if merged.arabicTitle == nil { merged.arabicTitle = existing.arabicTitle }
        normalizeTitle(of: &merged)
        if merged.originalTitle.isEmpty { merged.originalTitle = existing.originalTitle }
        if merged.posterPath == nil { merged.posterPath = existing.posterPath }
        if merged.overview.isEmpty { merged.overview = existing.overview }
        if merged.totalEpisodes == 0 { merged.totalEpisodes = existing.totalEpisodes }
        if merged.genres.isEmpty { merged.genres = existing.genres }
        if merged.lastWatched == nil { merged.lastWatched = existing.lastWatched }

        let oldSet = existing.watchedSet
        var newSet = oldSet
        if source == .stremio {
            let remoteSet = Set(candidate.lastSyncedStremioEpisodeNumbers ?? [])
            let manuallyRemoved = Set(existing.manuallyRemovedEpisodeNumbers ?? [])
            if let baseline = existing.lastSyncedStremioEpisodeNumbers,
               !forceStremioReconcile {
                // Only genuinely new remote episodes are applied,
                // and never ones the user un-watched by hand.
                newSet.formUnion(
                    remoteSet.subtracting(Set(baseline)).subtracting(manuallyRemoved))
            } else {
                // No baseline yet (first sync, entry added manually
                // or from the unmatched list, legacy pre-2.3 entry)
                // or an explicit full resync: apply everything
                // Stremio says is watched, except manual removals.
                // The old behaviour adopted the remote set as the
                // baseline without applying it when local progress
                // was non-empty, which silently lost episodes
                // forever (JoJo S1E2, Nexep 2.6 fix).
                newSet.formUnion(remoteSet.subtracting(manuallyRemoved))
            }
            merged.lastSyncedStremioEpisodeNumbers = remoteSet.sorted()
            merged.lastStremioFingerprint = candidate.lastStremioFingerprint
                ?? existing.lastStremioFingerprint
        } else {
            merged.lastSyncedStremioEpisodeNumbers = existing.lastSyncedStremioEpisodeNumbers
            merged.lastStremioFingerprint = existing.lastStremioFingerprint
        }
        merged.setWatchedSet(newSet)

        // Status: manual status wins; otherwise derive from progress.
        if existing.statusManuallySet == true {
            merged.status = existing.status
            if merged.totalEpisodes > 0,
               (1...merged.totalEpisodes).allSatisfy({ merged.watchedSet.contains($0) }) {
                merged.status = .completed
            }
        } else if source == .stremio {
            merged.status = Self.derivedStatus(for: merged)
        } else {
            merged.status = existing.status
        }

        entries[index] = merged
        sortEntries()
        saveEntries()
        reconcileEvents(
            entryId: merged.id,
            oldSet: oldSet,
            newSet: merged.watchedSet,
            date: candidate.lastWatched ?? Date(),
            source: source,
            durationMinutes: merged.episodeRuntimeMinutes
        )
        return merged
    }

    /// Status implied by progress alone (used when the user has not
    /// set a status manually, and by «إعادة الحالة تلقائية»).
    static func derivedStatus(for entry: AnimeEntry) -> WatchStatus {
        if entry.totalEpisodes > 0,
           (1...entry.totalEpisodes).allSatisfy({ entry.watchedSet.contains($0) }) {
            return .completed
        }
        if !entry.watchedSet.isEmpty || entry.lastWatched != nil {
            return .watching
        }
        return .plan
    }

    /// «إعادة الحالة تلقائية»: clears the manual flag and derives
    /// the status from progress again.
    func resetStatusToAutomatic(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].statusManuallySet = false
        entries[index].status = Self.derivedStatus(for: entries[index])
        saveEntries()
        Task { await refreshNotifications() }
    }

    /// Explicit manual status change from the detail screen.
    func setStatusManually(_ entry: AnimeEntry, status: WatchStatus) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].status = status
        entries[index].statusManuallySet = true
        saveEntries()
        Task { await refreshNotifications() }
    }

    /// Saves edits from the detail screen. A status change made
    /// here is manual and sync will not overwrite it. Progress is
    /// reconciled per episode against the watch history.
    func update(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let old = entries[index]
        var updated = entry
        updated.rating = min(10, max(0, updated.rating))
        updated.totalEpisodes = max(0, updated.totalEpisodes)
        updated.normalizeProgress()
        if updated.status != old.status {
            updated.statusManuallySet = true
        }
        // Dedicated APIs own these (setHidden / episode refresh);
        // a stale detail-screen copy must not wipe them.
        if updated.hiddenFromTracking == nil {
            updated.hiddenFromTracking = old.hiddenFromTracking
        }
        if updated.upcomingEpisodes == nil {
            updated.upcomingEpisodes = old.upcomingEpisodes
        }
        // Episode ratings are manual state (4.6); a stale detail
        // copy must not wipe them. Clearing goes through
        // setEpisodeRating, which writes entries directly.
        if updated.episodeRatings == nil {
            updated.episodeRatings = old.episodeRatings
        }
        if updated.watchedSet != old.watchedSet {
            var removed = Set(old.manuallyRemovedEpisodeNumbers ?? [])
            removed.formUnion(old.watchedSet.subtracting(updated.watchedSet))
            removed.subtract(updated.watchedSet.subtracting(old.watchedSet))
            updated.manuallyRemovedEpisodeNumbers =
                removed.isEmpty ? nil : removed.sorted()
        } else if updated.manuallyRemovedEpisodeNumbers == nil {
            updated.manuallyRemovedEpisodeNumbers = old.manuallyRemovedEpisodeNumbers
        }
        entries[index] = updated
        saveEntries()
        reconcileEvents(
            entryId: updated.id,
            oldSet: old.watchedSet,
            newSet: updated.watchedSet,
            date: Date(),
            source: .manual,
            durationMinutes: updated.episodeRuntimeMinutes
        )
        Task { await refreshNotifications() }
    }

    /// One-tap episode rating (Nexep 4.6). Manual state: sync
    /// merges never read or overwrite episodeRatings.
    func setEpisodeRating(_ entry: AnimeEntry, episode: Int, rating: Double) {
        guard episode > 0,
              let index = entries.firstIndex(where: { $0.id == entry.id })
        else { return }
        var ratings = entries[index].episodeRatings ?? [:]
        if rating <= 0 {
            ratings.removeValue(forKey: String(episode))
        } else {
            ratings[String(episode)] = min(10, max(0, rating))
        }
        entries[index].episodeRatings = ratings.isEmpty ? nil : ratings
        saveEntries()
    }

    /// Toggles one episode in the grid: watched {1,2,5} is kept
    /// exactly, gaps and all.
    func toggleEpisode(_ entry: AnimeEntry, episode: Int) {
        guard episode > 0,
              let index = entries.firstIndex(where: { $0.id == entry.id })
        else { return }
        var updated = entries[index]
        if updated.totalEpisodes > 0, episode > updated.totalEpisodes { return }
        let oldSet = updated.watchedSet
        var newSet = oldSet
        if newSet.contains(episode) {
            newSet.remove(episode)
        } else {
            newSet.insert(episode)
        }
        applyManualProgress(&updated, oldSet: oldSet, newSet: newSet)
        entries[index] = updated
        saveEntries()
        reconcileEvents(
            entryId: updated.id,
            oldSet: oldSet,
            newSet: updated.watchedSet,
            date: Date(),
            source: .manual,
            durationMinutes: updated.episodeRuntimeMinutes
        )
        Task { await refreshNotifications() }
    }

    /// Shared manual-progress bookkeeping: lastWatched, status
    /// transitions (never fighting a manual status except genuine
    /// completion), and clearing the stale snooze on new progress.
    private func applyManualProgress(
        _ updated: inout AnimeEntry,
        oldSet: Set<Int>,
        newSet: Set<Int>
    ) {
        updated.setWatchedSet(newSet)
        // Remember explicit un-watching so sync never re-adds it;
        // re-watching by hand clears the mark (Nexep 2.6).
        var removed = Set(updated.manuallyRemovedEpisodeNumbers ?? [])
        removed.formUnion(oldSet.subtracting(newSet))
        removed.subtract(newSet.subtracting(oldSet))
        updated.manuallyRemovedEpisodeNumbers = removed.isEmpty ? nil : removed.sorted()
        let gained = !newSet.subtracting(oldSet).isEmpty
        if gained {
            updated.lastWatched = Date()
            updated.reminderSnoozedUntil = nil
        }
        let allWatched = updated.totalEpisodes > 0
            && (1...updated.totalEpisodes).allSatisfy { updated.watchedSet.contains($0) }
        if allWatched {
            updated.status = .completed
        } else if updated.statusManuallySet == true {
            if updated.status == .completed, !newSet.isEmpty {
                // Un-watching an episode of a manually completed
                // entry keeps the manual flag but not "completed".
                updated.status = .watching
            }
        } else if gained {
            updated.status = .watching
        } else if updated.status == .completed {
            updated.status = newSet.isEmpty ? .plan : .watching
        }
    }

    /// Sets progress to exactly episodes 1...target (legacy
    /// contiguous behaviour, kept for any caller that wants it;
    /// the grid now toggles single episodes instead).
    func setProgress(_ entry: AnimeEntry, to episode: Int) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entries[index]
        var target = max(0, episode)
        if updated.totalEpisodes > 0 {
            target = min(target, updated.totalEpisodes)
        }
        let oldSet = updated.watchedSet
        let newSet: Set<Int> = target > 0 ? Set(1...target) : []
        applyManualProgress(&updated, oldSet: oldSet, newSet: newSet)
        entries[index] = updated
        saveEntries()
        reconcileEvents(
            entryId: updated.id,
            oldSet: oldSet,
            newSet: updated.watchedSet,
            date: Date(),
            source: .manual,
            durationMinutes: updated.episodeRuntimeMinutes
        )
        Task { await refreshNotifications() }
    }

    func delete(_ entry: AnimeEntry) {
        entries.removeAll { $0.id == entry.id }
        watchEvents.removeAll { $0.entryId == entry.id }
        saveEntries(allowEmpty: true)
        saveWatchEvents(allowEmpty: true)
        Task { await refreshNotifications() }
    }

    func delete(atOffsets offsets: IndexSet, in list: [AnimeEntry]) {
        let ids = offsets.map { list[$0].id }
        entries.removeAll { ids.contains($0.id) }
        watchEvents.removeAll { ids.contains($0.entryId) }
        saveEntries(allowEmpty: true)
        saveWatchEvents(allowEmpty: true)
        Task { await refreshNotifications() }
    }

    /// «شاهدت حلقة ✓»: marks the smallest unwatched episode, so
    /// gaps ({1,2,5} -> next is 3) fill in order.
    func incrementEpisode(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entries[index]
        guard let next = updated.nextEpisodeToWatch else { return }
        // Cap: never count past the last aired episode we know of.
        if let lastAired = updated.lastEpisodeNumber, lastAired > 0, next > lastAired {
            return
        }
        let oldSet = updated.watchedSet
        var newSet = oldSet
        newSet.insert(next)
        applyManualProgress(&updated, oldSet: oldSet, newSet: newSet)
        entries[index] = updated
        saveEntries()
        reconcileEvents(
            entryId: updated.id,
            oldSet: oldSet,
            newSet: updated.watchedSet,
            date: Date(),
            source: .manual,
            durationMinutes: updated.episodeRuntimeMinutes
        )
        Task { await refreshNotifications() }
    }

    /// Why +1 is unavailable, or nil when it can be used. Unknown
    /// totals are allowed (the UI shows a small warning instead).
    func incrementBlockReason(for entry: AnimeEntry) -> String? {
        guard let next = entry.nextEpisodeToWatch else {
            return "وصلت آخر حلقة معروفة"
        }
        if let lastAired = entry.lastEpisodeNumber, lastAired > 0, next > lastAired {
            return "الحلقة \(next) لسى ما نزلت"
        }
        return nil
    }

    func toggleFavorite(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].favorite.toggle()
        saveEntries()
    }

    private func sortEntries() {
        entries.sort {
            let leftDate = $0.lastWatched ?? .distantPast
            let rightDate = $1.lastWatched ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    // MARK: - Stale anime ("توقفت عنها من فترة")

    /// Watching entries with no activity for 14+ days, stalest first.
    var staleEntries: [AnimeEntry] {
        visibleEntries
            .filter { $0.isStale(afterDays: staleReminderDays) }
            .sorted {
                ($0.lastActivityDate ?? .distantPast) < ($1.lastActivityDate ?? .distantPast)
            }
    }

    func moveToPaused(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].status = .paused
        entries[index].statusManuallySet = true
        saveEntries()
        Task { await refreshNotifications() }
    }

    /// "لسى أتابعها": snoozes the stale reminder for another 14 days.
    func snoozeStaleReminder(_ entry: AnimeEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].reminderSnoozedUntil = Date()
        saveEntries()
        Task { await refreshNotifications() }
    }

    // MARK: - Match correction

    /// Points an entry at a different TMDB show chosen by the user,
    /// keeping progress, rating, favorite, notes and watch history.
    func correctMatch(entryId: UUID, show: TMDBShow, details: TMDBDetails?) async {
        guard let index = entries.firstIndex(where: { $0.id == entryId }) else { return }
        var updated = entries[index]
        let oldSet = updated.watchedSet
        updated.tmdbId = show.id
        // A different show means old external ids/mappings are wrong.
        updated.anilistId = nil
        updated.malId = nil
        updated.externalSeasonMappings = nil
        updated.mediaKind = MediaKind.anime.rawValue
        updated.isFilmFormat = false
        updated.matchManuallyCorrected = true
        updated.firstAirYear = details?.firstAirYear
        updated.englishTitle = details?.englishName ?? updated.englishTitle
        if let arabic = [details?.name, show.name].compactMap({ $0 }).first(where: { AnimeEntry.looksArabic($0) }) {
            updated.arabicTitle = arabic
        }
        updated.title = details?.displayTitle ?? show.displayTitle
        normalizeTitle(of: &updated)
        let original = details?.originalName ?? show.originalName ?? ""
        if !original.isEmpty { updated.originalTitle = original }
        if let poster = details?.posterPath ?? show.posterPath {
            updated.posterPath = poster
        }
        if let overview = details?.overview ?? show.overview, !overview.isEmpty {
            updated.overview = overview
        }
        if let total = details?.numberOfEpisodes, total > 0 {
            updated.totalEpisodes = total
        }
        if let seasons = details?.seasonInfos, !seasons.isEmpty {
            updated.seasons = seasons
        }
        updated.normalizeProgress()
        var genres = TMDBService.genreNames(for: details?.genres)
        if genres.isEmpty {
            genres = TMDBService.genreNames(for: show.genreIds)
        }
        if !genres.isEmpty { updated.genres = genres }
        if let details {
            applyEpisodeInfo(details, to: &updated)
        }
        entries[index] = updated
        saveEntries()
        removeEvents(entryId: updated.id, episodes: oldSet.subtracting(updated.watchedSet))
        await refreshNotifications()
    }

    // MARK: - Next episode info

    /// Absolute (series-wide) number for a TMDB episode object,
    /// whose `episodeNumber` is per-season. Falls back to the raw
    /// number when the season map cannot resolve it.
    private static func absoluteNumber(
        for episode: TMDBEpisode,
        seasons: [SeasonInfo]
    ) -> Int? {
        guard let number = episode.episodeNumber, number > 0 else { return nil }
        return StremioService.absoluteEpisode(
            season: episode.seasonNumber, episode: number, videos: [], seasons: seasons
        ) ?? number
    }

    private func applyEpisodeInfo(_ details: TMDBDetails, to entry: inout AnimeEntry) {
        // Season map first: next/last numbers below are converted
        // to absolute numbering with it (TMDB reports per-season).
        let detailSeasons = details.seasonInfos
        let seasonsForAbsolute = detailSeasons.isEmpty ? (entry.seasons ?? []) : detailSeasons
        var upcoming: [UpcomingEpisode] = []
        if let next = details.nextEpisodeToAir,
           let airDate = next.airDateValue, airDate > Date() {
            entry.nextEpisodeNumber = Self.absoluteNumber(for: next, seasons: seasonsForAbsolute)
            entry.nextEpisodeAirDate = airDate
            if let number = entry.nextEpisodeNumber {
                upcoming.append(UpcomingEpisode(episode: number, airDate: airDate))
            }
        } else {
            entry.nextEpisodeNumber = nil
            entry.nextEpisodeAirDate = nil
        }
        if let last = details.lastEpisodeToAir {
            entry.lastEpisodeNumber = Self.absoluteNumber(for: last, seasons: seasonsForAbsolute)
            entry.lastEpisodeAirDate = last.airDateValue
            if let number = entry.lastEpisodeNumber, let date = last.airDateValue {
                upcoming.append(UpcomingEpisode(episode: number, airDate: date))
            }
        }
        // Sorted/deduplicated by normalizeProgress() below. Nil
        // when TMDB reports neither next nor last, so stale dates
        // never linger.
        entry.upcomingEpisodes = upcoming.isEmpty ? nil : upcoming
        if let runtime = details.episodeRunTime?.first, runtime > 0 {
            entry.episodeRuntimeMinutes = runtime
        }
        if let total = details.numberOfEpisodes, total > 0, entry.totalEpisodes == 0 {
            entry.totalEpisodes = total
        }
        let seasons = details.seasonInfos
        // Entries with an IMDb id keep Stremio's (Cinemeta's) season
        // numbering once it is set, so TMDB never re-splits them.
        if !seasons.isEmpty,
           (entry.imdbId ?? "").isEmpty || (entry.seasons ?? []).isEmpty {
            entry.seasons = seasons
        }
        if let specials = details.specialsEpisodeCount {
            entry.specialsEpisodeCount = specials
        }
        if let year = details.firstAirYear {
            entry.firstAirYear = year
        }
        if let english = details.englishName, !english.isEmpty {
            entry.englishTitle = english
        }
        if entry.mediaKind == nil {
            entry.mediaKind = MediaKind.anime.rawValue
            if entry.isFilmFormat == nil { entry.isFilmFormat = false }
        }
        entry.normalizeProgress()
    }

    /// Refreshes next/last episode air dates and season maps from
    /// TMDB for entries being watched or planned (bounded parallel
    /// fetches, cached responses), then reschedules notifications.
    func refreshNextEpisodeInfo() async {
        guard !refreshingNextEpisodeInfo else { return }
        refreshingNextEpisodeInfo = true
        defer { refreshingNextEpisodeInfo = false }
        guard hasTMDBKey else {
            await refreshNextEpisodeInfoFromCinemeta()
            await refreshNotifications()
            return
        }
        let targets: [(UUID, Int)] = entries.compactMap { entry in
            guard !entry.isHiddenFromTracking,
                  entry.status == .watching || entry.status == .plan,
                  !entry.isMovie,
                  let tmdbId = entry.tmdbId else { return nil }
            return (entry.id, tmdbId)
        }
        let apiKey = tmdbApiKey
        let service = tmdbService
        var detailsByEntry: [UUID: TMDBDetails] = [:]
        await withTaskGroup(of: (UUID, TMDBDetails?).self) { group in
            var iterator = targets.makeIterator()
            var running = 0
            while running < 5, let target = iterator.next() {
                group.addTask {
                    (target.0, try? await service.details(apiKey: apiKey, id: target.1))
                }
                running += 1
            }
            for await (entryId, details) in group {
                if let details {
                    detailsByEntry[entryId] = details
                }
                if let target = iterator.next() {
                    group.addTask {
                        (target.0, try? await service.details(apiKey: apiKey, id: target.1))
                    }
                }
            }
        }
        var changed = false
        for index in entries.indices {
            guard let details = detailsByEntry[entries[index].id] else { continue }
            var updated = entries[index]
            applyEpisodeInfo(details, to: &updated)
            if updated != entries[index] {
                entries[index] = updated
                changed = true
            }
        }
        if changed {
            saveEntries()
        }
        await refreshNotifications()
    }

    /// Next-episode dates from Cinemeta `videos[].released` when
    /// there is no TMDB key, so new-episode notifications still work.
    private func refreshNextEpisodeInfoFromCinemeta() async {
        var changed = false
        for index in entries.indices {
            let entry = entries[index]
            guard !entry.isHiddenFromTracking,
                  entry.status == .watching || entry.status == .plan,
                  !entry.isMovie,
                  let imdbId = entry.imdbId, !imdbId.isEmpty,
                  let meta = try? await stremioService.fetchCinemeta(imdbId: imdbId)
            else { continue }
            var updated = entries[index]
            Self.applyCinemetaNextEpisode(meta, to: &updated)
            if updated != entries[index] {
                entries[index] = updated
                changed = true
            }
        }
        if changed {
            saveEntries()
        }
    }

    /// Future/near episodes from Cinemeta `videos[].released`
    /// (absolute numbering, sorted, at most 8): released within
    /// the last 2 days or later, so a just-aired episode still
    /// shows. Empty when Cinemeta has no dated future episodes.
    static func cinemetaUpcomingEpisodes(
        _ meta: CinemetaMeta,
        seasons: [SeasonInfo]
    ) -> [UpcomingEpisode] {
        let videos = StremioService.sortedVideos(meta.videos ?? [])
            .filter { ($0.season ?? 1) > 0 }
        let cutoff = Date().addingTimeInterval(-2 * 24 * 60 * 60)
        var result: [UpcomingEpisode] = []
        for video in videos {
            guard let season = video.season, let episode = video.episodeNumber,
                  let absolute = StremioService.absoluteEpisode(
                      season: season, episode: episode, videos: videos, seasons: seasons
                  ),
                  let released = video.released,
                  let date = ISO8601DateParser.parse(released),
                  date >= cutoff
            else { continue }
            result.append(UpcomingEpisode(episode: absolute, airDate: date))
        }
        let normalized = AnimeEntry.normalizedUpcoming(result) ?? []
        return Array(normalized.prefix(8))
    }

    /// Records next/last episode info from Cinemeta: the smallest
    /// unwatched episode and its release date as next (or the
    /// first future episode when everything known is watched),
    /// the latest already-released episode as last, and the
    /// future/near list as `upcomingEpisodes`.
    static func applyCinemetaNextEpisode(_ meta: CinemetaMeta, to entry: inout AnimeEntry) {
        let videos = StremioService.sortedVideos(meta.videos ?? [])
            .filter { ($0.season ?? 1) > 0 }
        guard !videos.isEmpty else { return }
        if entry.totalEpisodes == 0 {
            entry.totalEpisodes = videos.count
        }
        let seasons = entry.seasons ?? []
        var dateByAbsolute: [Int: Date] = [:]
        for video in videos {
            guard let season = video.season, let episode = video.episodeNumber,
                  let absolute = StremioService.absoluteEpisode(
                      season: season, episode: episode, videos: videos, seasons: seasons
                  ),
                  let released = video.released,
                  let date = ISO8601DateParser.parse(released)
            else { continue }
            if dateByAbsolute[absolute] == nil {
                dateByAbsolute[absolute] = date
            }
        }
        let now = Date()
        if let last = dateByAbsolute
            .filter({ $0.value <= now })
            .max(by: { $0.value < $1.value }) {
            entry.lastEpisodeNumber = last.key
            entry.lastEpisodeAirDate = last.value
        }
        let upcoming = cinemetaUpcomingEpisodes(meta, seasons: seasons)
        entry.upcomingEpisodes = upcoming.isEmpty ? nil : upcoming
        if let firstFuture = upcoming.first(where: { $0.airDate > now }),
           !entry.watchedSet.contains(firstFuture.episode) {
            // Only a genuinely future episode is "next to air";
            // the user's next unwatched old episode must never
            // become a new-episode notification (4.2).
            entry.nextEpisodeNumber = firstFuture.episode
            entry.nextEpisodeAirDate = firstFuture.airDate
        } else if false, let firstFuture = upcoming.first(where: { $0.airDate > now }) {
            entry.nextEpisodeNumber = firstFuture.episode
            entry.nextEpisodeAirDate = firstFuture.airDate
        } else {
            entry.nextEpisodeNumber = nil
            entry.nextEpisodeAirDate = nil
        }
        entry.normalizeProgress()
    }

    // MARK: - Notifications

    func refreshNotificationStatus() async {
        notificationsAuthorized = await NotificationService.isAuthorized()
    }

    func requestNotificationPermission() async {
        notificationsAuthorized = await NotificationService.requestAuthorization()
        if notificationsAuthorized {
            await refreshNotifications()
        }
    }

    func refreshNotifications() async {
        updateWidgetSummary()
        await NotificationService.refresh(
            entries: entries,
            staleDays: staleReminderDays,
            notificationHour: notificationHour
        )
    }

    // MARK: - Widget summary

    /// App Group suite shared with a future widget extension.
    /// NOTE: reading/writing this suite from a widget requires the
    /// App Groups entitlement (`group.com.ghazoul.animetracker`)
    /// on both the app and the widget extension; without it the
    /// suite is app-local only, which is why the same JSON is also
    /// mirrored to `UserDefaults.standard`. Nothing breaks either
    /// way.
    static let widgetAppGroupSuite = "group.com.ghazoul.animetracker"
    static let widgetNextEpisodeKey = "widgetNextEpisodeJSON"

    /// Writes the soonest upcoming episode (visible watching/
    /// planned entries) as `WidgetNextEpisodeSummary` JSON under
    /// `widgetNextEpisodeJSON`, or removes the key when there is
    /// none. Called after every entry save and notification
    /// refresh, so syncs keep it current.
    func updateWidgetSummary() {
        let now = Date()
        let cutoff = Calendar.current.startOfDay(for: now)
        var best: (entry: AnimeEntry, episode: Int?, airDate: Date)?
        for entry in visibleEntries
        where entry.status == .watching || entry.status == .plan {
            var candidates: [(episode: Int?, airDate: Date)] = []
            for upcoming in entry.upcomingEpisodes ?? [] where upcoming.airDate >= cutoff {
                candidates.append((upcoming.episode, upcoming.airDate))
            }
            if let airDate = entry.nextEpisodeAirDate, airDate >= cutoff {
                candidates.append((entry.nextEpisodeNumber, airDate))
            }
            guard let soonest = candidates.min(by: { $0.airDate < $1.airDate }) else { continue }
            if best == nil || soonest.airDate < best!.airDate {
                best = (entry, soonest.episode, soonest.airDate)
            }
        }
        let defaultsList: [UserDefaults] = [
            UserDefaults(suiteName: Self.widgetAppGroupSuite),
            UserDefaults.standard
        ].compactMap { $0 }
        guard let best else {
            // No upcoming air date: still publish «أكمل المشاهدة»
            // so a widget has something honest to show (2.9).
            let continueEntry = visibleEntries
                .filter { $0.status == .watching && $0.nextEpisodeToWatch != nil }
                .sorted { ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast) }
                .first
            guard let continueEntry else {
                for defaults in defaultsList {
                    defaults.removeObject(forKey: Self.widgetNextEpisodeKey)
                }
                return
            }
            let summary = WidgetNextEpisodeSummary(
                entryId: continueEntry.id.uuidString,
                title: continueEntry.title,
                episode: continueEntry.nextEpisodeToWatch,
                airDate: nil,
                posterPath: continueEntry.posterPath,
                posterURL: continueEntry.posterURL?.absoluteString,
                updatedAt: now,
                continueTitle: continueEntry.title,
                continueEpisode: continueEntry.nextEpisodeToWatch,
                streakDays: currentStreakDays()
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            guard let data = try? encoder.encode(summary),
                  let json = String(data: data, encoding: .utf8) else { return }
            for defaults in defaultsList {
                defaults.set(json, forKey: Self.widgetNextEpisodeKey)
            }
            return
        }
        let continueEntry = visibleEntries
            .filter { $0.status == .watching && $0.nextEpisodeToWatch != nil }
            .sorted { ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast) }
            .first
        let summary = WidgetNextEpisodeSummary(
            entryId: best.entry.id.uuidString,
            title: best.entry.title,
            episode: best.episode,
            airDate: best.airDate,
            posterPath: best.entry.posterPath,
            posterURL: best.entry.posterURL?.absoluteString,
            updatedAt: now,
            continueTitle: continueEntry?.title,
            continueEpisode: continueEntry?.nextEpisodeToWatch,
            streakDays: currentStreakDays()
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(summary),
              let json = String(data: data, encoding: .utf8) else { return }
        for defaults in defaultsList {
            defaults.set(json, forKey: Self.widgetNextEpisodeKey)
        }
    }

    // MARK: - Export

    /// JSON of the whole list, for sharing with friends. Safe by
    /// default: private notes and ratings are stripped unless the
    /// user explicitly opts in; sync internals (baselines,
    /// fingerprints, manual flags) never leave the device. Only
    /// ids needed for matching are kept.
    func exportData(includeNotes: Bool = false, includeRatings: Bool = false) -> Data? {
        // Hidden-from-tracking entries are private: never shared.
        let cleaned = visibleEntries.map { entry -> AnimeEntry in
            var copy = entry
            if !includeNotes { copy.notes = "" }
            if !includeRatings { copy.rating = 0 }
            copy.lastSyncedStremioEpisodeNumbers = nil
            copy.lastStremioFingerprint = nil
            copy.lastAniListUploadFingerprint = nil
            copy.lastMALUploadFingerprint = nil
            copy.statusManuallySet = nil
            copy.matchManuallyCorrected = nil
            copy.reminderSnoozedUntil = nil
            copy.hiddenFromTracking = nil
            return copy
        }
        let export = SharedListExport(version: 1, exportedAt: Date(), entries: cleaned)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(export)
    }

    // MARK: - Backup / restore

    /// Full private backup JSON (`BackupFile`): every entry
    /// (including hidden ones, ratings and sync baselines) plus
    /// the watch-event history. Notes are stripped when
    /// `includeNotes` is false. This file is for the user's own
    /// restore, not for sharing with friends (use `exportData`).
    func backupData(includeNotes: Bool) -> Data? {
        var backupEntries = entries
        if !includeNotes {
            for index in backupEntries.indices {
                backupEntries[index].notes = ""
            }
        }
        let backup = BackupFile(entries: backupEntries, watchEvents: watchEvents)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(backup)
    }

    /// Restores from backup data, returning an Arabic result or
    /// error message (never nil in practice; the optional matches
    /// the UI's alert binding).
    ///
    /// - Nexep backup (`BackupFile`, or any file carrying
    ///   `watchEvents`): replaces entries and history wholesale.
    /// - `SharedListExport` / bare entry array: merged into the
    ///   current list via `addOrUpdate` (existing progress, notes
    ///   and ratings are preserved; imported progress is
    ///   historical), so restoring a friend's list cannot wipe
    ///   the user's own.
    ///
    /// Before a wholesale replace, the current files are rotated
    /// into the existing backup slots (`anime-list.backup-1.json`
    /// etc.) through the normal save mechanisms, and the new data
    /// is written with the same rotating-backup/atomic save.
    /// Invalid or empty data changes nothing.
    @discardableResult
    func restoreBackup(from data: Data) -> String? {
        guard !data.isEmpty else {
            return "الملف فارغ، ما استعدنا شيء."
        }
        let decoder = Self.makeDecoder()
        let backup = try? decoder.decode(BackupFile.self, from: data)
        let bareEntries = backup == nil
            ? try? decoder.decode([AnimeEntry].self, from: data)
            : nil
        let restoredEntries = backup?.entries ?? bareEntries ?? []
        guard !restoredEntries.isEmpty else {
            return "ما قدرنا نقرأ النسخة الاحتياطية أو إنها فارغة، فما غيّرنا قائمتك."
        }
        // Dedupe by id (keep first) and normalize each entry.
        var seenIds: Set<UUID> = []
        var cleanedEntries: [AnimeEntry] = []
        for var entry in restoredEntries where !seenIds.contains(entry.id) {
            seenIds.insert(entry.id)
            entry.normalizeProgress()
            cleanedEntries.append(entry)
        }

        let isFullBackup = backup?.kind == "anitr-backup" || backup?.watchEvents != nil
        if isFullBackup, let backup {
            // Snapshot current data into the rotating backup slots
            // before replacing, via the existing rotation mechanism.
            Self.rotateBackups(for: Self.entriesFileURL, newData: Data([0]))
            Self.rotateBackups(for: Self.watchEventsFileURL, newData: Data([0]))
            let validIds = Set(cleanedEntries.map(\.id))
            var seenEvents: Set<String> = []
            let cleanedEvents = (backup.watchEvents ?? []).filter { event in
                guard validIds.contains(event.entryId), event.episode > 0 else { return false }
                let key = "\(event.entryId.uuidString)-\(event.episode)"
                return seenEvents.insert(key).inserted
            }
            entries = cleanedEntries
            sortEntries()
            watchEvents = cleanedEvents
            saveEntries(allowEmpty: true)
            saveWatchEvents(allowEmpty: true)
            Task { await refreshNotifications() }
            return "تمت الاستعادة: \(cleanedEntries.count) أنمي و\(cleanedEvents.count) سجل مشاهدة. قائمتك السابقة محفوظة في النسخ الاحتياطية الداخلية لو احتجتها."
        }

        // Shared list: merge, never replace.
        for entry in cleanedEntries {
            addOrUpdate(entry, source: .manual, historicalImport: true)
        }
        Task { await refreshNotifications() }
        return "دمجنا \(cleanedEntries.count) أنمي من الملف في قائمتك الحالية بدون حذف أي شيء منها."
    }

    // MARK: - Credentials

    func saveTMDBKey(_ key: String) {
        tmdbApiKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func clearTMDBKey() {
        tmdbApiKey = ""
    }

    func connectStremio(authKey: String) {
        Keychain.save(authKey, account: Self.stremioAuthAccount)
        stremioConnected = true
    }

    func disconnectStremio() {
        Keychain.delete(account: Self.stremioAuthAccount)
        stremioConnected = false
        lastSyncMessage = "تم فصل حساب Stremio."
    }

    func saveAniListToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            Keychain.delete(account: Self.anilistTokenAccount)
            anilistConnected = false
        } else {
            Keychain.save(trimmed, account: Self.anilistTokenAccount)
            anilistConnected = true
        }
    }

    func disconnectAniList() {
        Keychain.delete(account: Self.anilistTokenAccount)
        anilistConnected = false
        anilistMessage = "تم فصل حساب AniList."
    }

    /// In-app AniList login (implicit grant through the anitr://
    /// scheme). The token lands in the Keychain; no password or
    /// manual token pasting involved.
    func loginAniList() async {
        guard !anilistLoggingIn else { return }
        anilistClientId = anilistClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !effectiveAniListClientId.isEmpty else {
            anilistMessage = "أدخل Client ID الخاص بـ AniList أولًا."
            return
        }
        anilistLoggingIn = true
        anilistMessage = "جارٍ تسجيل الدخول إلى AniList…"
        defer { anilistLoggingIn = false }
        do {
            let token = try await oauthService.loginAniList(clientId: effectiveAniListClientId)
            saveAniListToken(token)
            anilistMessage = "تم تسجيل الدخول إلى AniList بنجاح. اضغط مزامنة لرفع قائمتك."
        } catch let error as OAuthError {
            anilistMessage = error.errorDescription
        } catch {
            anilistMessage = "تعذّر تسجيل الدخول إلى AniList. حاول مرة أخرى."
        }
    }

    func saveMALToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        // A manually pasted token has no refresh token or known
        // expiry, so drop any left over from an OAuth login.
        Keychain.delete(account: Self.malRefreshTokenAccount)
        Keychain.delete(account: Self.malTokenExpiryAccount)
        if trimmed.isEmpty {
            Keychain.delete(account: Self.malTokenAccount)
            malConnected = false
        } else {
            Keychain.save(trimmed, account: Self.malTokenAccount)
            malConnected = true
        }
    }

    private func saveMALTokens(_ tokens: MALTokens) {
        Keychain.save(tokens.accessToken, account: Self.malTokenAccount)
        if let refreshToken = tokens.refreshToken, !refreshToken.isEmpty {
            Keychain.save(refreshToken, account: Self.malRefreshTokenAccount)
        } else {
            Keychain.delete(account: Self.malRefreshTokenAccount)
        }
        if let expiresAt = tokens.expiresAt {
            Keychain.save(String(expiresAt.timeIntervalSince1970), account: Self.malTokenExpiryAccount)
        } else {
            Keychain.delete(account: Self.malTokenExpiryAccount)
        }
        malConnected = true
    }

    func disconnectMAL() {
        Keychain.delete(account: Self.malTokenAccount)
        Keychain.delete(account: Self.malRefreshTokenAccount)
        Keychain.delete(account: Self.malTokenExpiryAccount)
        malConnected = false
        malMessage = "تم فصل حساب MyAnimeList."
    }

    /// In-app MyAnimeList login (authorization code + plain PKCE,
    /// no client secret). Access/refresh tokens and expiry land in
    /// the Keychain and are refreshed automatically before sync.
    func loginMyAnimeList() async {
        guard !malLoggingIn else { return }
        malClientId = malClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !effectiveMALClientId.isEmpty else {
            malMessage = "أدخل Client ID الخاص بـ MyAnimeList أولًا."
            return
        }
        malLoggingIn = true
        malMessage = "جارٍ تسجيل الدخول إلى MyAnimeList…"
        defer { malLoggingIn = false }
        do {
            let tokens = try await oauthService.loginMyAnimeList(clientId: effectiveMALClientId)
            saveMALTokens(tokens)
            malMessage = "تم تسجيل الدخول إلى MyAnimeList بنجاح. اضغط مزامنة لرفع قائمتك."
        } catch let error as OAuthError {
            malMessage = error.errorDescription
        } catch {
            malMessage = "تعذّر تسجيل الدخول إلى MyAnimeList. حاول مرة أخرى."
        }
    }

    /// Returns a usable MAL access token, refreshing it first when
    /// it has expired or is about to. Sets `malMessage` and returns
    /// nil when the user needs to log in again.
    private func freshMALToken() async -> String? {
        guard let token = Keychain.load(account: Self.malTokenAccount) else {
            malConnected = false
            malMessage = "سجّل الدخول إلى MyAnimeList أولًا."
            return nil
        }
        let expiry = Double(Keychain.load(account: Self.malTokenExpiryAccount) ?? "") ?? 0
        // Unknown expiry (manually pasted token): use it as-is.
        guard expiry > 0, expiry <= Date().addingTimeInterval(300).timeIntervalSince1970 else {
            return token
        }
        guard let refreshToken = Keychain.load(account: Self.malRefreshTokenAccount),
              !effectiveMALClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            malMessage = "انتهت جلسة MyAnimeList. سجّل الدخول من جديد."
            return nil
        }
        do {
            let tokens = try await oauthService.refreshMyAnimeList(
                clientId: effectiveMALClientId,
                refreshToken: refreshToken
            )
            // MAL may rotate the refresh token; keep the old one if
            // the response did not include a new one.
            saveMALTokens(MALTokens(
                accessToken: tokens.accessToken,
                refreshToken: tokens.refreshToken ?? refreshToken,
                expiresAt: tokens.expiresAt
            ))
            return tokens.accessToken
        } catch {
            malMessage = "انتهت جلسة MyAnimeList وتعذّر تجديدها. سجّل الدخول من جديد."
            return nil
        }
    }

    // MARK: - AniList / MyAnimeList sync

    /// Pushes progress, status and rating for the whole list to
    /// AniList. Newly found AniList ids are stored on the entries.
    func syncAniList() async {
        guard !anilistSyncing else { return }
        guard let token = Keychain.load(account: Self.anilistTokenAccount) else {
            anilistConnected = false
            anilistMessage = "سجّل الدخول إلى AniList أولًا."
            return
        }
        anilistSyncing = true
        defer { anilistSyncing = false }

        let outcome = await externalSyncService.syncAniList(token: token, entries: visibleEntries)
        applyExternalIds(outcome)
        await refreshNotifications()
        anilistMessage = Self.externalMessage(service: "AniList", outcome: outcome)
    }

    /// Pushes progress, status and rating for the whole list to
    /// MyAnimeList. Newly found MAL ids are stored on the entries.
    func syncMyAnimeList() async {
        guard !malSyncing else { return }
        guard let token = await freshMALToken() else { return }
        malSyncing = true
        defer { malSyncing = false }

        let outcome = await externalSyncService.syncMyAnimeList(token: token, entries: visibleEntries)
        applyExternalIds(outcome)
        await refreshNotifications()
        malMessage = Self.externalMessage(service: "MyAnimeList", outcome: outcome)
    }

    private func applyExternalIds(_ outcome: ExternalSyncOutcome) {
        // Surface remote-higher progress for an explicit decision
        // (Nexep 2.9), unless the user already chose «إبقاء المحلي»
        // for exactly this remote value.
        let dismissed = Set(
            UserDefaults.standard.stringArray(forKey: Self.dismissedConflictsKey) ?? [])
        for conflict in outcome.conflicts where !dismissed.contains(conflict.id) {
            progressConflicts.removeAll {
                $0.entryId == conflict.entryId && $0.service == conflict.service
            }
            progressConflicts.append(conflict)
        }
        var changed = false
        for index in entries.indices {
            let entryId = entries[index].id
            if let anilistId = outcome.anilistIds[entryId],
               entries[index].anilistId != anilistId {
                entries[index].anilistId = anilistId
                changed = true
            }
            if let malId = outcome.malIds[entryId],
               entries[index].malId != malId {
                entries[index].malId = malId
                changed = true
            }
            if let fingerprint = outcome.anilistFingerprints[entryId],
               entries[index].lastAniListUploadFingerprint != fingerprint {
                entries[index].lastAniListUploadFingerprint = fingerprint
                changed = true
            }
            if let fingerprint = outcome.malFingerprints[entryId],
               entries[index].lastMALUploadFingerprint != fingerprint {
                entries[index].lastMALUploadFingerprint = fingerprint
                changed = true
            }
            if let mappings = outcome.seasonMappings[entryId], !mappings.isEmpty {
                var merged = entries[index].externalSeasonMappings ?? []
                for mapping in mappings {
                    if let existingIndex = merged.firstIndex(where: {
                        $0.segmentIndex == mapping.segmentIndex
                    }) {
                        if let anilistId = mapping.anilistId {
                            merged[existingIndex].anilistId = anilistId
                        }
                        if let malId = mapping.malId {
                            merged[existingIndex].malId = malId
                        }
                        if let count = mapping.episodeCount {
                            merged[existingIndex].episodeCount = count
                        }
                    } else {
                        merged.append(mapping)
                    }
                }
                merged.sort { $0.segmentIndex < $1.segmentIndex }
                if merged != (entries[index].externalSeasonMappings ?? []) {
                    entries[index].externalSeasonMappings = merged
                    changed = true
                }
            }
        }
        if changed {
            saveEntries()
        }
    }

    private static func externalMessage(service: String, outcome: ExternalSyncOutcome) -> String {
        var message = "تمت مزامنة \(outcome.updated) أنمي (\(outcome.updatedSegments) موسم) مع \(service)، وتُخطّي \(outcome.skippedUnchanged) بدون تغيير."
        if outcome.skippedNonAnime > 0 {
            message += " وتُخطّي \(outcome.skippedNonAnime) عمل غير أنمي لأن \(service) للأنمي فقط."
        }
        if !outcome.warnings.isEmpty {
            message += "\nتنبيهات: " + outcome.warnings.joined(separator: "؛ ") + "."
        }
        if !outcome.failures.isEmpty {
            message += "\nتعذّرت مزامنة: " + outcome.failures.joined(separator: "، ") + "."
        }
        return message
    }

    // MARK: - AniList / MyAnimeList import (Nexep 2.5)

    /// Pulls the full AniList list and merges it in: new entries are
    /// created, existing ones only gain progress/ids (never lose
    /// anything, manual status and hidden flag are preserved).
    func importAniList() async {
        guard !anilistSyncing else { return }
        guard let token = Keychain.load(account: Self.anilistTokenAccount) else {
            anilistConnected = false
            anilistMessage = "سجّل الدخول إلى AniList أولًا."
            return
        }
        anilistSyncing = true
        defer { anilistSyncing = false }
        anilistMessage = "جارٍ استيراد قائمتك من AniList…"
        let outcome = await externalImportService.fetchAniListList(token: token)
        anilistMessage = applyImport(outcome, service: "AniList", useAniListIds: true)
        await refreshNotifications()
    }

    /// Same as `importAniList`, from MyAnimeList.
    func importMyAnimeList() async {
        guard !malSyncing else { return }
        guard let token = await freshMALToken() else { return }
        malSyncing = true
        defer { malSyncing = false }
        malMessage = "جارٍ استيراد قائمتك من MyAnimeList…"
        let outcome = await externalImportService.fetchMyAnimeListList(token: token)
        malMessage = applyImport(outcome, service: "MyAnimeList", useAniListIds: false)
        await refreshNotifications()
    }

    /// Groups imported per-season entries back into sequel chains
    /// (AniList/MAL split seasons; Nexep keeps one absolute entry),
    /// then merges each chain. Returns an Arabic report.
    private func applyImport(
        _ outcome: ExternalImportOutcome,
        service: String,
        useAniListIds: Bool
    ) -> String {
        guard !outcome.items.isEmpty else {
            if outcome.failures.isEmpty {
                return "ما لقينا أي أنمي في قائمتك على \(service) لاستيراده."
            }
            return "تعذّر الاستيراد من \(service): " + outcome.failures.joined(separator: "؛ ")
        }
        let groups = Self.groupImportedChains(outcome.items, useAniListIds: useAniListIds)
        var created = 0
        var updated = 0
        var skipped = 0
        for group in groups {
            switch mergeImportedGroup(group) {
            case .created: created += 1
            case .updated: updated += 1
            case .skipped: skipped += 1
            }
        }
        sortEntries()
        saveEntries()
        pruneRecommendations()
        var message = "استوردنا من \(service): \(created) أنمي جديد، وحدّثنا \(updated)، وتخطينا \(skipped) بدون تغيير."
        if !outcome.failures.isEmpty {
            message += "\nتنبيهات: " + outcome.failures.joined(separator: "؛ ")
        }
        return message
    }

    private enum ImportMergeResult { case created, updated, skipped }

    /// Union-find over sequel/prequel links, then each chain is
    /// ordered prequel-first so absolute offsets line up.
    private static func groupImportedChains(
        _ items: [ImportedAnime],
        useAniListIds: Bool
    ) -> [[ImportedAnime]] {
        func externalId(_ item: ImportedAnime) -> Int? {
            useAniListIds ? item.anilistId : item.malId
        }
        var indexByExternalId: [Int: Int] = [:]
        for (index, item) in items.enumerated() {
            if let id = externalId(item) { indexByExternalId[id] = index }
        }
        var parent = Array(items.indices)
        func find(_ value: Int) -> Int {
            var root = value
            while parent[root] != root { root = parent[root] }
            var current = value
            while parent[current] != root {
                let next = parent[current]
                parent[current] = root
                current = next
            }
            return root
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            if ra != rb { parent[rb] = ra }
        }
        for (index, item) in items.enumerated() {
            for linked in item.sequelExternalIds + item.prequelExternalIds {
                if let other = indexByExternalId[linked] {
                    union(index, other)
                }
            }
        }
        var grouped: [Int: [ImportedAnime]] = [:]
        for (index, item) in items.enumerated() {
            grouped[find(index), default: []].append(item)
        }
        return grouped.values.map { group in
            orderImportedChain(group, useAniListIds: useAniListIds)
        }
    }

    private static func orderImportedChain(
        _ group: [ImportedAnime],
        useAniListIds: Bool
    ) -> [ImportedAnime] {
        func externalId(_ item: ImportedAnime) -> Int? {
            useAniListIds ? item.anilistId : item.malId
        }
        let groupIds = Set(group.compactMap(externalId))
        var remaining = group
        var ordered: [ImportedAnime] = []
        var placedIds: Set<Int> = []
        while !remaining.isEmpty {
            // Next segment: its in-group prequels are all placed.
            let nextIndex = remaining.firstIndex { item in
                item.prequelExternalIds
                    .filter { groupIds.contains($0) }
                    .allSatisfy { placedIds.contains($0) }
            } ?? remaining.indices.min { a, b in
                (remaining[a].year ?? Int.max) < (remaining[b].year ?? Int.max)
            } ?? 0
            let next = remaining.remove(at: nextIndex)
            ordered.append(next)
            if let id = externalId(next) { placedIds.insert(id) }
        }
        return ordered
    }

    private func mergeImportedGroup(_ group: [ImportedAnime]) -> ImportMergeResult {
        guard let first = group.first,
              !first.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .skipped }

        // Absolute watched set + totals across the chain.
        var watched: Set<Int> = []
        var offset = 0
        var knownTotal = 0
        var allTotalsKnown = true
        var mappings: [ExternalSeasonMapping] = []
        for (segmentIndex, item) in group.enumerated() {
            let segmentTotal = max(0, item.totalEpisodes)
            let progress = segmentTotal > 0
                ? min(max(0, item.progress), segmentTotal)
                : max(0, item.progress)
            if progress > 0 {
                for episode in 1...progress {
                    watched.insert(offset + episode)
                }
            }
            mappings.append(ExternalSeasonMapping(
                segmentIndex: segmentIndex,
                anilistId: item.anilistId,
                malId: item.malId,
                episodeCount: segmentTotal > 0 ? segmentTotal : nil
            ))
            if segmentTotal > 0 {
                knownTotal += segmentTotal
                offset += segmentTotal
            } else {
                allTotalsKnown = false
                offset += progress
            }
        }
        let totalEpisodes = allTotalsKnown ? knownTotal : 0
        let rated = group.map(\.rating).filter { $0 > 0 }
        let combinedRating = rated.isEmpty
            ? 0
            : min(10, rated.reduce(0, +) / Double(rated.count))
        let combinedStatus: WatchStatus = {
            if group.allSatisfy({ $0.status == .completed }) { return .completed }
            if group.contains(where: { $0.status == .watching }) { return .watching }
            if group.contains(where: { $0.status == .paused }) { return .paused }
            if group.allSatisfy({ $0.status == .dropped }) { return .dropped }
            return watched.isEmpty ? .plan : .watching
        }()
        var genres: [String] = []
        for genre in group.flatMap(\.genres) where !genres.contains(genre) {
            genres.append(genre)
        }

        guard let index = index(matchingImportedGroup: group) else {
            var entry = AnimeEntry(
                title: first.title,
                originalTitle: first.originalTitle,
                posterPath: first.posterURLString,
                overview: group.first(where: { !$0.overview.isEmpty })?.overview ?? "",
                totalEpisodes: totalEpisodes,
                status: combinedStatus,
                rating: combinedRating,
                genres: genres,
                anilistId: first.anilistId,
                malId: first.malId,
                mediaKind: MediaKind.anime.rawValue,
                isFilmFormat: group.count == 1 ? first.isFilmFormat : false,
                firstAirYear: first.year,
                englishTitle: first.englishTitle
            )
            entry.externalSeasonMappings = mappings
            entry.setWatchedSet(watched)
            entries.append(entry)
            // Imported progress is historical: it must not inflate
            // this week's stats or the streak.
            recordEvents(
                entryId: entry.id,
                episodes: watched,
                date: Date(),
                source: .imported,
                durationMinutes: nil,
                isHistorical: true
            )
            return .created
        }

        let existing = entries[index]
        var merged = existing
        // Identity metadata: fill gaps only; a hand-corrected match
        // keeps its title/poster/overview untouched.
        if merged.anilistId == nil { merged.anilistId = first.anilistId }
        if merged.malId == nil { merged.malId = first.malId }
        if existing.matchManuallyCorrected != true {
            if merged.posterPath == nil { merged.posterPath = first.posterURLString }
            if merged.overview.isEmpty {
                merged.overview = group.first(where: { !$0.overview.isEmpty })?.overview ?? ""
            }
            if merged.genres.isEmpty { merged.genres = genres }
            if merged.englishTitle == nil { merged.englishTitle = first.englishTitle }
            if merged.firstAirYear == nil { merged.firstAirYear = first.year }
            if merged.mediaKind == nil {
                merged.mediaKind = MediaKind.anime.rawValue
                merged.isFilmFormat = group.count == 1 ? first.isFilmFormat : false
            }
        }
        merged.totalEpisodes = max(existing.totalEpisodes, totalEpisodes)
        if merged.rating == 0 { merged.rating = combinedRating }
        // Merge season mappings by segment, filling missing ids.
        var mergedMappings = existing.externalSeasonMappings ?? []
        for mapping in mappings {
            if let existingIndex = mergedMappings.firstIndex(where: {
                $0.segmentIndex == mapping.segmentIndex
            }) {
                if mergedMappings[existingIndex].anilistId == nil {
                    mergedMappings[existingIndex].anilistId = mapping.anilistId
                }
                if mergedMappings[existingIndex].malId == nil {
                    mergedMappings[existingIndex].malId = mapping.malId
                }
                if mergedMappings[existingIndex].episodeCount == nil {
                    mergedMappings[existingIndex].episodeCount = mapping.episodeCount
                }
            } else {
                mergedMappings.append(mapping)
            }
        }
        mergedMappings.sort { $0.segmentIndex < $1.segmentIndex }
        merged.externalSeasonMappings = mergedMappings

        let oldSet = existing.watchedSet
        let newSet = oldSet.union(watched)
        merged.setWatchedSet(newSet)

        // Status: a manual status (متروك/متوقف/…) always wins,
        // except genuine completion. Otherwise take the more
        // advanced of local/imported; import never downgrades.
        if existing.statusManuallySet == true {
            merged.status = existing.status
            if merged.totalEpisodes > 0,
               (1...merged.totalEpisodes).allSatisfy({ merged.watchedSet.contains($0) }) {
                merged.status = .completed
            }
        } else {
            merged.status = Self.moreAdvancedStatus(existing.status, combinedStatus)
            if merged.status == .plan, !merged.watchedSet.isEmpty {
                merged.status = .watching
            }
        }
        // hiddenFromTracking is preserved as-is on `merged`.

        guard merged != existing else { return .skipped }
        entries[index] = merged
        recordEvents(
            entryId: merged.id,
            episodes: newSet.subtracting(oldSet),
            date: Date(),
            source: .imported,
            durationMinutes: merged.episodeRuntimeMinutes,
            isHistorical: true
        )
        return .updated
    }

    private static func moreAdvancedStatus(
        _ a: WatchStatus,
        _ b: WatchStatus
    ) -> WatchStatus {
        func rank(_ status: WatchStatus) -> Int {
            switch status {
            case .completed: return 4
            case .watching: return 3
            case .paused: return 2
            case .plan: return 1
            case .dropped: return 0
            }
        }
        return rank(a) >= rank(b) ? a : b
    }

    /// Match an imported chain to a local entry: any segment id
    /// (entry id or cached season mapping) first, then exact
    /// normalized title/original/English title.
    private func index(matchingImportedGroup group: [ImportedAnime]) -> Int? {
        let anilistIds = Set(group.compactMap(\.anilistId))
        let malIds = Set(group.compactMap(\.malId))
        if let index = entries.firstIndex(where: { entry in
            if let id = entry.anilistId, anilistIds.contains(id) { return true }
            if let id = entry.malId, malIds.contains(id) { return true }
            for mapping in entry.externalSeasonMappings ?? [] {
                if let id = mapping.anilistId, anilistIds.contains(id) { return true }
                if let id = mapping.malId, malIds.contains(id) { return true }
            }
            return false
        }) {
            return index
        }
        let importedTitles = Set(group.flatMap { item in
            [item.title, item.originalTitle, item.englishTitle ?? ""]
                .map(Self.normalizedTitle)
                .filter { !$0.isEmpty }
        })
        guard !importedTitles.isEmpty else { return nil }
        return entries.firstIndex { entry in
            [entry.title, entry.originalTitle, entry.englishTitle ?? ""]
                .map(Self.normalizedTitle)
                .contains { importedTitles.contains($0) }
        }
    }

    private static func normalizedTitle(_ title: String) -> String {
        title.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // MARK: - Smart recommendations (Nexep 2.5)

    /// Loads «مقترح لك»: TMDB recommendations seeded by the user's
    /// highest-rated anime (AniList recommendations when there is
    /// no TMDB key but AniList is linked). Cached for 24 hours;
    /// `force` bypasses the cache. Excludes everything already in
    /// the list (including hidden/dropped) and «مو مهتم» titles.
    func loadRecommendations(force: Bool = false) async {
        guard !recommendationsLoading else { return }
        let seeds = recommendationSeeds()
        let fingerprint = seeds
            .map { "\($0.id.uuidString):\($0.rating)" }
            .joined(separator: ",")
        if !force,
           UserDefaults.standard.string(forKey: Self.recommendationsFingerprintKey) == fingerprint {
            let cachedAt = UserDefaults.standard.double(forKey: Self.recommendationsCacheDateKey)
            if cachedAt > 0, Date().timeIntervalSince1970 - cachedAt < 24 * 60 * 60 {
                pruneRecommendations()
                return
            }
        }
        guard hasTMDBKey || anilistConnected else {
            recommendations = []
            recommendationsMessage = "عشان نقترح لك أنميات على ذوقك، أضف مفتاح TMDB أو اربط AniList من الإعدادات."
            return
        }
        guard !seeds.isEmpty else {
            recommendations = []
            recommendationsMessage = "قيّم كم أنمي عجبك (٧ وفوق) أو علّمه كمفضلة، وبنقترح لك أعمال تشبه ذوقك."
            return
        }
        recommendationsLoading = true
        defer { recommendationsLoading = false }

        let genreAffinity = favoriteGenreAffinity()
        var collected: [String: Recommendation] = [:]

        if hasTMDBKey {
            for seed in seeds {
                guard let tmdbId = seed.tmdbId, !seed.isMovie else { continue }
                guard let shows = try? await tmdbService.recommendations(
                    apiKey: tmdbApiKey, id: tmdbId
                ) else { continue }
                for show in shows {
                    let key = "tmdb:\(show.id)"
                    let showGenres = TMDBService.genreNames(for: show.genreIds)
                    let affinity = showGenres.reduce(0.0) { $0 + (genreAffinity[$1] ?? 0) }
                    let score = seed.rating + (show.voteAverage ?? 0) / 2 + affinity
                    var reason = seed.rating >= 7
                        ? "لأنك قيّمت «\(seed.title)» \(Self.ratingText(seed.rating))/10"
                        : "لأنه يشبه «\(seed.title)» من قائمتك"
                    if let topGenre = showGenres.max(by: {
                        (genreAffinity[$0] ?? 0) < (genreAffinity[$1] ?? 0)
                    }), (genreAffinity[topGenre] ?? 0) >= 2 {
                        reason += " ويشبه ذوقك في \(topGenre)"
                    }
                    let candidate = Recommendation(
                        id: key,
                        tmdbId: show.id,
                        anilistId: nil,
                        malId: nil,
                        title: show.displayTitle,
                        originalTitle: show.originalName ?? "",
                        englishTitle: nil,
                        posterPath: show.posterPath,
                        overview: show.overview ?? "",
                        genres: showGenres,
                        year: show.year.flatMap(Int.init),
                        voteAverage: show.voteAverage,
                        totalEpisodes: 0,
                        mediaKind: MediaKind.anime.rawValue,
                        isFilmFormat: false,
                        reason: reason,
                        score: score
                    )
                    if let existing = collected[key] {
                        if candidate.score > existing.score {
                            collected[key] = candidate
                        }
                    } else {
                        collected[key] = candidate
                    }
                }
            }
        }

        if collected.isEmpty, anilistConnected,
           let token = Keychain.load(account: Self.anilistTokenAccount) {
            let seedIds = seeds.compactMap(\.anilistId)
            if !seedIds.isEmpty {
                let items = await externalImportService.fetchAniListRecommendations(
                    token: token, seedAniListIds: seedIds
                )
                let seedTitle = seeds.first?.title ?? "قائمتك"
                for item in items {
                    guard let anilistId = item.anilistId else { continue }
                    let key = "anilist:\(anilistId)"
                    let affinity = item.genres.reduce(0.0) { $0 + (genreAffinity[$1] ?? 0) }
                    collected[key] = Recommendation(
                        id: key,
                        tmdbId: nil,
                        anilistId: anilistId,
                        malId: item.malId,
                        title: item.title,
                        originalTitle: item.originalTitle,
                        englishTitle: item.englishTitle,
                        posterPath: item.posterURLString,
                        overview: item.overview,
                        genres: item.genres,
                        year: item.year,
                        voteAverage: nil,
                        totalEpisodes: item.totalEpisodes,
                        mediaKind: MediaKind.anime.rawValue,
                        isFilmFormat: item.isFilmFormat,
                        reason: "مقترح من AniList بناءً على «\(seedTitle)» وذوقك",
                        score: 8 + affinity
                    )
                }
            }
        }

        recommendations = Array(collected.values)
            .filter { isRecommendable($0) }
            .sorted { $0.score > $1.score }
            .prefix(12)
            .map { $0 }
        recommendationsMessage = recommendations.isEmpty
            ? "ما لقينا اقتراحات جديدة الحين. قيّم أنميات أكثر أو حدّث بعدين."
            : nil
        if let data = try? JSONEncoder().encode(recommendations) {
            UserDefaults.standard.set(data, forKey: Self.recommendationsCacheKey)
            UserDefaults.standard.set(
                Date().timeIntervalSince1970, forKey: Self.recommendationsCacheDateKey
            )
            UserDefaults.standard.set(fingerprint, forKey: Self.recommendationsFingerprintKey)
        }
    }

    private func recommendationSeeds() -> [AnimeEntry] {
        let visible = visibleEntries.filter { $0.status != .dropped }
        let highlyRated = visible
            .filter { $0.rating >= 7 && ($0.tmdbId != nil || $0.anilistId != nil) }
            .sorted { $0.rating > $1.rating }
        if !highlyRated.isEmpty {
            return Array(highlyRated.prefix(5))
        }
        let favorites = visible
            .filter { $0.favorite && ($0.tmdbId != nil || $0.anilistId != nil) }
        if !favorites.isEmpty {
            return Array(favorites.prefix(5))
        }
        return Array(visible
            .filter { $0.tmdbId != nil || $0.anilistId != nil }
            .sorted {
                ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast)
            }
            .prefix(3))
    }

    /// Genre weights from highly rated / favorite entries.
    private func favoriteGenreAffinity() -> [String: Double] {
        var affinity: [String: Double] = [:]
        for entry in visibleEntries where entry.status != .dropped {
            let weight: Double
            if entry.rating >= 7 {
                weight = entry.rating - 6
            } else if entry.favorite {
                weight = 1
            } else {
                continue
            }
            for genre in entry.genres {
                affinity[genre, default: 0] += weight
            }
        }
        return affinity
    }

    private func isRecommendable(_ recommendation: Recommendation) -> Bool {
        if dismissedRecommendationIds.contains(recommendation.id) { return false }
        // Anything already in the list — hidden and dropped
        // included — is never suggested again.
        if let tmdbId = recommendation.tmdbId,
           entries.contains(where: { $0.tmdbId == tmdbId }) {
            return false
        }
        if let anilistId = recommendation.anilistId,
           entries.contains(where: { entry in
               entry.anilistId == anilistId
                   || (entry.externalSeasonMappings ?? []).contains {
                       $0.anilistId == anilistId
                   }
           }) {
            return false
        }
        if let malId = recommendation.malId,
           entries.contains(where: { $0.malId == malId }) {
            return false
        }
        let title = Self.normalizedTitle(recommendation.title)
        if !title.isEmpty,
           entries.contains(where: {
               Self.normalizedTitle($0.title) == title
                   || Self.normalizedTitle($0.originalTitle) == title
           }) {
            return false
        }
        return true
    }

    private func pruneRecommendations() {
        recommendations = recommendations.filter { isRecommendable($0) }
    }

    /// Adds a recommendation to «مخطط» and removes it from the row.
    func addRecommendationToPlan(_ recommendation: Recommendation) {
        let entry = AnimeEntry(
            tmdbId: recommendation.tmdbId,
            title: recommendation.title,
            originalTitle: recommendation.originalTitle,
            posterPath: recommendation.posterPath,
            overview: recommendation.overview,
            totalEpisodes: recommendation.totalEpisodes,
            status: .plan,
            genres: recommendation.genres,
            anilistId: recommendation.anilistId,
            malId: recommendation.malId,
            // Cached pre-3.1 recommendations stored format
            // ("series"/"movie") for anime; all recommendations
            // are anime, so only the film flag carries over.
            mediaKind: MediaKind.anime.rawValue,
            isFilmFormat: recommendation.isFilmFormat
                ?? (recommendation.mediaKind == "movie"),
            firstAirYear: recommendation.year,
            englishTitle: recommendation.englishTitle
        )
        addOrUpdate(entry)
        recommendations.removeAll { $0.id == recommendation.id }
    }

    /// «مو مهتم»: remembers the dismissal across launches.
    func dismissRecommendation(_ recommendation: Recommendation) {
        dismissedRecommendationIds.insert(recommendation.id)
        UserDefaults.standard.set(
            Array(dismissedRecommendationIds),
            forKey: Self.dismissedRecommendationsKey
        )
        recommendations.removeAll { $0.id == recommendation.id }
    }

    private static func ratingText(_ rating: Double) -> String {
        rating.truncatingRemainder(dividingBy: 1) == 0
            ? String(Int(rating))
            : String(format: "%.1f", rating)
    }


    // MARK: - Nexep 2.7 (trending, seasons, providers, story)

    /// Trending/seasonal anime row for Home, from TMDB discover
    /// (popularity order). No-op without a TMDB key; titles already
    /// in the list are filtered out by the view.
    func loadTrendingAnime() async {
        guard hasTMDBKey, !trendingLoading else { return }
        trendingLoading = true
        defer { trendingLoading = false }
        if let response = try? await tmdbService.discoverAnime(
            apiKey: tmdbApiKey, page: 1) {
            trendingAnime = response.results
        }
    }

    /// Adds a trending TMDB title to «مخطط» (details fetched for
    /// episode count/seasons, list data as fallback).
    func addTrendingToPlan(_ show: TMDBShow) async {
        guard !contains(tmdbId: show.id) else { return }
        let details = try? await tmdbService.details(apiKey: tmdbApiKey, id: show.id)
        var genres = TMDBService.genreNames(for: details?.genres)
        if genres.isEmpty {
            genres = TMDBService.genreNames(for: show.genreIds)
        }
        let entry = AnimeEntry(
            tmdbId: show.id,
            title: details?.displayTitle ?? show.displayTitle,
            originalTitle: details?.originalName ?? show.originalName ?? "",
            posterPath: details?.posterPath ?? show.posterPath,
            overview: details?.overview ?? show.overview ?? "",
            totalEpisodes: details?.numberOfEpisodes ?? 0,
            status: .plan,
            genres: genres,
            episodeRuntimeMinutes: details?.episodeRunTime?.first,
            seasons: (details?.seasonInfos.isEmpty ?? true) ? nil : details?.seasonInfos,
            mediaKind: MediaKind.anime.rawValue,
            isFilmFormat: false,
            firstAirYear: details?.firstAirYear,
            englishTitle: details?.englishName,
            specialsEpisodeCount: details?.specialsEpisodeCount
        )
        addOrUpdate(entry)
    }

    /// Marks a whole season's episodes watched/unwatched at once
    /// (detail screen, Nexep 2.7), with the same manual-progress
    /// bookkeeping as single-episode toggles: un-watching is
    /// remembered so sync never re-adds it.
    func setEpisodesWatched(_ entry: AnimeEntry, episodes: Set<Int>, watched: Bool) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entries[index]
        let oldSet = updated.watchedSet
        var newSet = oldSet
        if watched {
            newSet.formUnion(episodes.filter { $0 > 0 })
        } else {
            newSet.subtract(episodes)
        }
        if updated.totalEpisodes > 0 {
            newSet = newSet.filter { $0 <= updated.totalEpisodes }
        }
        guard newSet != oldSet else { return }
        applyManualProgress(&updated, oldSet: oldSet, newSet: newSet)
        entries[index] = updated
        saveEntries()
        reconcileEvents(
            entryId: updated.id,
            oldSet: oldSet,
            newSet: updated.watchedSet,
            date: Date(),
            source: .manual,
            durationMinutes: updated.episodeRuntimeMinutes
        )
        Task { await refreshNotifications() }
    }

    /// «وين تشاهده»: TMDB watch providers for the chosen region.
    /// Nil when there is no key/TMDB id or TMDB has no data for
    /// the region; the view explains which.
    func loadWatchProviders(for entry: AnimeEntry) async -> TMDBWatchRegion? {
        guard hasTMDBKey, let tmdbId = entry.tmdbId else { return nil }
        return try? await tmdbService.watchProviders(
            apiKey: tmdbApiKey,
            id: tmdbId,
            isMovie: entry.isMovie,
            region: watchRegion
        )
    }

    /// Best Stremio id for an entry, enriching imdbId from TMDB
    /// external_ids when missing (Nexep 2.8). Falls back to
    /// anilist:/mal: provider ids; nil only when the entry truly
    /// has no identifier, which is the only search case.
    func resolveStremioId(for entry: AnimeEntry) async -> String? {
        if let imdbId = entry.imdbId, imdbId.hasPrefix("tt") { return imdbId }
        if let stremioId = entry.stremioId,
           !stremioId.lowercased().hasPrefix("temp"), !stremioId.isEmpty {
            return stremioId
        }
        if hasTMDBKey, let tmdbId = entry.tmdbId {
            let fetched: String? = try? await tmdbService.imdbId(
                apiKey: tmdbApiKey, id: tmdbId, isMovie: entry.isMovie)
            if let imdbId = fetched {
                if let index = entries.firstIndex(where: { $0.id == entry.id }) {
                    entries[index].imdbId = imdbId
                    saveEntries()
                }
                return imdbId
            }
        }
        if let anilistId = entry.anilistId { return "anilist:\(anilistId)" }
        if let malId = entry.malId { return "mal:\(malId)" }
        return nil
    }

    /// «معلومات العمل» (Nexep 2.8): studio/producers, characters
    /// with Japanese voice actors, director/original creator,
    /// release date and work status. AniList public data loads
    /// even without a TMDB key; cached 7 days in the service.
    func loadWorkInfo(for entry: AnimeEntry) async -> WorkInfo? {
        await WorkInfoService().load(for: entry, tmdbApiKey: tmdbApiKey)
    }

    /// Season map in Stremio's (Cinemeta's) numbering, so season N
    /// here is season N in Stremio. TMDB names/dates are kept for
    /// seasons that match exactly. Episode numbers stay absolute.
    static func stremioSeasonInfos(
        from videos: [CinemetaVideo],
        keeping old: [SeasonInfo]
    ) -> [SeasonInfo]? {
        var counts: [Int: Int] = [:]
        for video in videos {
            let season = video.season ?? 1
            if season > 0 { counts[season, default: 0] += 1 }
        }
        guard !counts.isEmpty else { return nil }
        return counts.keys.sorted().map { season in
            let count = counts[season] ?? 0
            let match = old.first {
                $0.seasonNumber == season && $0.episodeCount == count
            }
            return SeasonInfo(
                seasonNumber: season,
                episodeCount: count,
                name: match?.name,
                airDate: match?.airDate)
        }
    }

    /// Aligns an existing entry's season breakdown with Stremio's
    /// numbering (Cinemeta responses are cached by the service).
    func alignSeasonsWithStremio(_ entry: AnimeEntry) async {
        guard !entry.isMovie,
              let imdbId = entry.imdbId, !imdbId.isEmpty,
              let meta = try? await stremioService.fetchCinemeta(imdbId: imdbId),
              let derived = Self.stremioSeasonInfos(
                from: meta.videos ?? [], keeping: entry.seasons ?? []),
              let index = entries.firstIndex(where: { $0.id == entry.id }),
              entries[index].seasons != derived
        else { return }
        entries[index].seasons = derived
        entries[index].normalizeProgress()
        saveEntries()
    }

    /// Fills a missing story/season breakdown on demand when the
    /// detail screen opens (Nexep 2.7): TMDB first (Arabic story,
    /// English fallback inside TMDBService), then Cinemeta, then
    /// AniList. Identity fields are never overwritten, so a manual
    /// match correction is respected; only empty fields fill in,
    /// except the season map/specials which refresh from the
    /// (possibly corrected) TMDB id.
    func enrichEntryDetails(_ entry: AnimeEntry) async {
        await alignSeasonsWithStremio(entry)
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var updated = entries[index]
        let needsOverview = updated.overview.trimmingCharacters(
            in: .whitespacesAndNewlines).isEmpty
        let needsSeasons = (updated.seasons ?? []).isEmpty && !updated.isMovie
        // Nexep 3.0: an Arabic display title with no stored
        // English variant also needs the English fetch — before,
        // only Japanese titles triggered it, so JoJo stayed
        // «مغامرات جوجو العجيبة» in English mode forever.
        let englishMissing = (updated.englishTitle ?? "").isEmpty
            || AnimeEntry.looksArabic(updated.englishTitle ?? "")
            || AnimeEntry.looksJapanese(updated.englishTitle ?? "")
        let needsEnglishTitle = englishMissing
            && (AnimeEntry.looksJapanese(updated.title)
                || AnimeEntry.looksArabic(updated.title))
        let needsArabicTitle = titleLanguage == "arabic"
            && (updated.arabicTitle ?? "").isEmpty
            && !AnimeEntry.looksArabic(updated.title)
        guard needsOverview || needsSeasons || updated.specialsEpisodeCount == nil
            || needsEnglishTitle || needsArabicTitle else {
            return
        }

        if hasTMDBKey, let tmdbId = updated.tmdbId {
            let details: TMDBDetails?
            if updated.isMovie {
                details = try? await tmdbService.movieDetails(apiKey: tmdbApiKey, id: tmdbId)
            } else {
                details = try? await tmdbService.details(apiKey: tmdbApiKey, id: tmdbId)
            }
            if let details {
                if let english = details.englishName, !english.isEmpty {
                    updated.englishTitle = english
                }
                if updated.arabicTitle == nil,
                   let arabic = [details.name, details.title].compactMap({ $0 })
                       .first(where: { AnimeEntry.looksArabic($0) }) {
                    updated.arabicTitle = arabic
                }
                normalizeTitle(of: &updated)
                if needsOverview, let overview = details.overview, !overview.isEmpty {
                    updated.overview = overview
                }
                if !details.seasonInfos.isEmpty {
                    updated.seasons = details.seasonInfos
                }
                if let specials = details.specialsEpisodeCount {
                    updated.specialsEpisodeCount = specials
                }
                if updated.genres.isEmpty {
                    updated.genres = TMDBService.genreNames(for: details.genres)
                }
                if updated.totalEpisodes == 0, let total = details.numberOfEpisodes {
                    updated.totalEpisodes = total
                }
                if updated.episodeRuntimeMinutes == nil {
                    updated.episodeRuntimeMinutes = details.episodeRunTime?.first
                        ?? details.runtime
                }
            }
        }

        let stillNeedsOverview = updated.overview.trimmingCharacters(
            in: .whitespacesAndNewlines).isEmpty
        let stillNeedsSeasons = (updated.seasons ?? []).isEmpty && !updated.isMovie
        if (stillNeedsOverview || stillNeedsSeasons), let imdbId = updated.imdbId,
           let meta = try? await stremioService.fetchCinemeta(
               imdbId: imdbId, type: updated.isMovie ? "movie" : "series") {
            if stillNeedsOverview, let description = meta.description,
               !description.isEmpty {
                updated.overview = description
            }
            if stillNeedsSeasons {
                var counts: [Int: Int] = [:]
                var specials = 0
                for video in meta.videos ?? [] {
                    let season = video.season ?? 1
                    if season == 0 {
                        specials += 1
                    } else {
                        counts[season, default: 0] += 1
                    }
                }
                let derived = counts.keys.sorted().map { season in
                    SeasonInfo(
                        seasonNumber: season,
                        episodeCount: counts[season] ?? 0,
                        name: nil,
                        airDate: nil
                    )
                }
                if !derived.isEmpty {
                    updated.seasons = derived
                }
                if specials > 0, updated.specialsEpisodeCount == nil {
                    updated.specialsEpisodeCount = specials
                }
                if updated.totalEpisodes == 0 {
                    updated.totalEpisodes = counts.values.reduce(0, +)
                }
            }
            if updated.genres.isEmpty, let genres = meta.genres {
                updated.genres = genres
            }
        }

        // English title fallback (Nexep 3.0): no TMDB key/id, but
        // a stored AniList/MAL id still yields title.english.
        if needsEnglishTitle,
           (updated.englishTitle ?? "").isEmpty,
           updated.anilistId != nil || updated.malId != nil,
           let english = await Self.fetchAniListEnglishTitle(
               anilistId: updated.anilistId, malId: updated.malId) {
            updated.englishTitle = english
            normalizeTitle(of: &updated)
        }

        if updated.overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let anilistId = updated.anilistId,
           let story = await Self.fetchAniListStory(id: anilistId) {
            updated.overview = story
        }

        updated.normalizeProgress()
        // Re-resolve the index: sync may have reordered entries
        // while we were fetching.
        guard let freshIndex = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var merged = entries[freshIndex]
        if merged.overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.overview = updated.overview
        }
        if (merged.seasons ?? []).isEmpty {
            merged.seasons = updated.seasons
        }
        if merged.specialsEpisodeCount == nil {
            merged.specialsEpisodeCount = updated.specialsEpisodeCount
        }
        if merged.genres.isEmpty { merged.genres = updated.genres }
        if merged.totalEpisodes == 0 { merged.totalEpisodes = updated.totalEpisodes }
        if merged.episodeRuntimeMinutes == nil {
            merged.episodeRuntimeMinutes = updated.episodeRuntimeMinutes
        }
        if (merged.englishTitle ?? "").isEmpty {
            merged.englishTitle = updated.englishTitle
        }
        if merged.arabicTitle == nil {
            merged.arabicTitle = updated.arabicTitle
        }
        normalizeTitle(of: &merged)
        merged.normalizeProgress()
        if merged != entries[freshIndex] {
            entries[freshIndex] = merged
            saveEntries()
        }
    }

    /// Public AniList English title by stored id (no token).
    private static func fetchAniListEnglishTitle(
        anilistId: Int?, malId: Int?
    ) async -> String? {
        let query: String
        var variables: [String: Any] = [:]
        if let anilistId {
            query = "query ($id: Int) { Media(id: $id, type: ANIME) { title { english romaji } } }"
            variables["id"] = anilistId
        } else if let malId {
            query = "query ($id: Int) { Media(idMal: $id, type: ANIME) { title { english romaji } } }"
            variables["id"] = malId
        } else {
            return nil
        }
        let payload: [String: Any] = ["query": query, "variables": variables]
        guard let url = URL(string: "https://graphql.anilist.co"),
              let body = try? JSONSerialization.data(withJSONObject: payload)
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObject = json["data"] as? [String: Any],
              let media = dataObject["Media"] as? [String: Any],
              let title = media["title"] as? [String: Any]
        else { return nil }
        for key in ["english", "romaji"] {
            if let value = title[key] as? String,
               !value.trimmingCharacters(in: .whitespaces).isEmpty,
               !AnimeEntry.looksJapanese(value),
               !AnimeEntry.looksArabic(value) {
                return value
            }
        }
        return nil
    }

    /// Public AniList story lookup (no token needed), HTML stripped.
    private static func fetchAniListStory(id: Int) async -> String? {
        let query = "query ($id: Int) { Media(id: $id, type: ANIME) { description(asHtml: false) } }"
        let payload: [String: Any] = [
            "query": query,
            "variables": ["id": id]
        ]
        guard let url = URL(string: "https://graphql.anilist.co"),
              let body = try? JSONSerialization.data(withJSONObject: payload)
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObject = json["data"] as? [String: Any],
              let media = dataObject["Media"] as? [String: Any],
              let description = media["description"] as? String
        else { return nil }
        var text = description
        text = text.replacingOccurrences(of: "<br>", with: "\n")
        text = text.replacingOccurrences(of: "<br/>", with: "\n")
        text = text.replacingOccurrences(of: "<br />", with: "\n")
        if let regex = try? NSRegularExpression(pattern: "<[^>]+>") {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(
                in: text, range: range, withTemplate: "")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Background refresh

    /// Work performed by the BGAppRefreshTask: Stremio sync when
    /// linked (which also refreshes TMDB air dates), otherwise just
    /// TMDB air dates, then a full notification reschedule (which
    /// also resets the day-6 signing reminder). Returns false only
    /// when the system expired the task mid-run.
    func performBackgroundRefresh() async -> Bool {
        var succeeded = true
        if stremioConnected {
            succeeded = await syncStremio()
        } else {
            await refreshNextEpisodeInfo()
        }
        if Task.isCancelled { return false }
        await refreshNotifications()
        await checkSequels()
        if Task.isCancelled { return false }
        guard succeeded else { return false }
        lastBackgroundRefreshDate = Date()
        if let lastBackgroundRefreshDate {
            UserDefaults.standard.set(
                lastBackgroundRefreshDate.timeIntervalSince1970,
                forKey: Self.lastBackgroundRefreshDateKey
            )
        }
        return true
    }

    // MARK: - Stremio sync

    /// Fire-and-forget sync used on launch and when returning to foreground.
    func syncStremioIfConnected() {
        guard stremioConnected, !stremioSyncing else { return }
        Task { await syncStremio() }
    }

    private enum StremioItemOutcome {
        case entry(AnimeEntry)
        case unmatched(UnmatchedStremioItem)
        /// Confirmed non-anime (Cinemeta/TMDB say so): legitimately
        /// not imported, not an error.
        case nonAnime
    }

    /// Fingerprint of everything about a Stremio item that can
    /// change its import result. Unchanged items are skipped
    /// without any metadata request.
    private func fingerprint(for item: StremioLibraryItem) -> String {
        let state = item.state
        let ratioBucket: String
        if let duration = state?.duration, duration > 0, let offset = state?.timeOffset {
            ratioBucket = offset / duration >= watchThresholdFraction ? "done" : "partial"
        } else {
            ratioBucket = "none"
        }
        var parts: [String] = []
        parts.append(item.id)
        parts.append(item.type ?? "")
        parts.append(item.name ?? "")
        parts.append(item.poster ?? "")
        parts.append(state?.lastWatched ?? "")
        parts.append(state?.videoId ?? "")
        parts.append(state?.watched ?? "")
        parts.append(state?.flaggedWatched == true ? "flagged" : "")
        parts.append(state?.timeWatched.map { String(Int($0)) } ?? "")
        parts.append(state?.overallTimeWatched.map { String(Int($0)) } ?? "")
        parts.append(state?.timesWatched.map(String.init) ?? "")
        parts.append(ratioBucket)
        parts.append("thr" + String(watchThresholdPercent))
        parts.append(hasTMDBKey ? "tmdb" : "notmdb")
        return parts.joined(separator: "|")
    }

    /// Imports anime series and films from the Stremio library.
    /// Existing entries update in place; manual status/progress
    /// corrections survive (baseline-delta merge in `addOrUpdate`);
    /// entries missing from Stremio are never deleted. Unchanged
    /// items are skipped by fingerprint, metadata comes from cache
    /// when possible, items process with bounded parallelism, and
    /// anything that cannot be matched lands in `unmatchedItems`
    /// with a reason instead of being skipped silently.
    /// - Parameter forceFullResync: «إعادة فحص كاملة» — reprocess
    ///   every item bypassing the unchanged fingerprint and apply
    ///   everything Stremio marks watched (except episodes the
    ///   user un-watched by hand), recovering episodes a previous
    ///   baseline adopted without applying.
    @discardableResult
    func syncStremio(forceFullResync: Bool = false) async -> Bool {
        guard !stremioSyncing else { return false }
        guard let authKey = Keychain.load(account: Self.stremioAuthAccount) else {
            stremioConnected = false
            lastSyncMessage = "اربط حساب Stremio من الإعدادات أولًا."
            return false
        }

        stremioSyncing = true
        defer { stremioSyncing = false }

        do {
            let library = try await stremioService.fetchLibrary(authKey: authKey)
            let candidates = library.filter {
                ($0.type == "series" || $0.type == "movie" || $0.type == "anime")
                    && $0.removed != true && $0.temp != true
            }

            var toProcess: [StremioLibraryItem] = []
            var skippedUnchanged = 0
            var diagnostics: [SyncDiagnosticEntry] = []
            let syncDate = Date()
            func diagnose(_ title: String, _ message: String) {
                diagnostics.append(SyncDiagnosticEntry(
                    date: syncDate, title: title, message: message))
            }
            for item in candidates {
                let print = fingerprint(for: item)
                let existing = entries.first(where: { $0.stremioId == item.id })
                // Never fingerprint-skip an entry whose baseline
                // contains episodes not counted locally (and not
                // manually removed): that is exactly how a watched
                // episode stayed lost (Nexep 2.6).
                let baselineGap: Bool = {
                    guard let existing,
                          let baseline = existing.lastSyncedStremioEpisodeNumbers
                    else { return false }
                    let removed = Set(existing.manuallyRemovedEpisodeNumbers ?? [])
                    return !Set(baseline).subtracting(existing.watchedSet)
                        .subtracting(removed).isEmpty
                }()
                if !forceFullResync,
                   let existing,
                   existing.lastStremioFingerprint == print,
                   existing.lastSyncedStremioEpisodeNumbers != nil,
                   !baselineGap,
                   existing.totalEpisodes > 0 || existing.isMovie,
                   existing.seasons != nil || !hasTMDBKey || existing.tmdbId == nil {
                    skippedUnchanged += 1
                    diagnose(existing.title,
                             "لم يتغيّر في Stremio منذ آخر مزامنة، فتخطّيناه.")
                } else {
                    toProcess.append(item)
                }
            }

            // Bounded parallelism (5) for metadata; merging stays
            // serial on the main actor so events cannot duplicate.
            var outcomes: [StremioItemOutcome] = []
            await withTaskGroup(of: StremioItemOutcome.self) { group in
                var iterator = toProcess.makeIterator()
                var running = 0
                while running < 5, let item = iterator.next() {
                    group.addTask { await self.makeOutcome(from: item) }
                    running += 1
                }
                for await outcome in group {
                    outcomes.append(outcome)
                    if let item = iterator.next() {
                        group.addTask { await self.makeOutcome(from: item) }
                    }
                }
            }

            var updatedCount = 0
            var nonAnimeCount = 0
            var newUnmatched: [UnmatchedStremioItem] = []
            // Genuinely new, non-historical episodes recorded by
            // this sync, for the «سجّلنا حلقة» alert. A brand-new
            // entry (first import) and an entry with no Stremio
            // baseline yet are historical and never notify; hidden
            // entries record nothing, so they never appear here.
            var newlyTracked: [(entryId: UUID, title: String, episode: Int)] = []
            for outcome in outcomes {
                if Task.isCancelled { break }
                switch outcome {
                case .entry(let entry):
                    let existingIndex = index(matching: entry)
                    let existingEntry = existingIndex.map { entries[$0] }
                    let oldSet = existingEntry?.watchedSet ?? []
                    let hadBaseline = existingEntry?
                        .lastSyncedStremioEpisodeNumbers != nil
                    let merged = addOrUpdate(
                        entry, source: .stremio,
                        forceStremioReconcile: forceFullResync)
                    diagnoseStremioOutcome(
                        candidate: entry, existing: existingEntry,
                        merged: merged, forceFullResync: forceFullResync,
                        diagnose: diagnose)
                    if existingIndex != nil, hadBaseline, !merged.isHiddenFromTracking {
                        for episode in merged.watchedSet.subtracting(oldSet).sorted() {
                            newlyTracked.append(
                                (entryId: merged.id, title: merged.title, episode: episode))
                        }
                    }
                    updatedCount += 1
                case .unmatched(let item):
                    newUnmatched.append(item)
                    diagnose(item.name, "لم يُطابق: \(item.reason)")
                case .nonAnime:
                    nonAnimeCount += 1
                }
            }
            mergeUnmatched(newUnmatched, seenIds: Set(candidates.map { $0.id }))
            syncDiagnostics = Array(diagnostics.prefix(300))
            if let data = try? JSONEncoder().encode(syncDiagnostics) {
                UserDefaults.standard.set(data, forKey: Self.syncDiagnosticsKey)
            }

            lastSyncDate = Date()
            if let lastSyncDate {
                UserDefaults.standard.set(lastSyncDate.timeIntervalSince1970, forKey: Self.lastSyncDateKey)
            }
            var message = "مزامنة Stremio: حُدّث \(updatedCount)، تُخطّي \(skippedUnchanged) بدون تغيير"
            if !newUnmatched.isEmpty {
                message += "، و\(newUnmatched.count) عنصر لم يُطابق (شوف الإعدادات)"
            }
            if nonAnimeCount > 0 {
                message += "، وتجاهلنا \(nonAnimeCount) مو أنمي"
            }
            message += "."
            lastSyncMessage = message
            await refreshNextEpisodeInfo()
            await notifyNewlyTracked(newlyTracked)
            return !Task.isCancelled
        } catch StremioError.reconnectNeeded {
            Keychain.delete(account: Self.stremioAuthAccount)
            stremioConnected = false
            lastSyncMessage = StremioError.reconnectNeeded.errorDescription
            return false
        } catch {
            lastSyncMessage = (error as? LocalizedError)?.errorDescription
                ?? "تعذّرت المزامنة مع Stremio."
            return false
        }
    }

    /// Fires the tracked-episode alert(s) for one Stremio sync:
    /// up to 3 new episodes get an individual alert each with a
    /// «تراجع» action; more than 3 collapse into one summary
    /// alert without undo (safer than a stack of undo buttons).
    /// Respects `trackedEpisodeNotificationsEnabled`; authorization
    /// is checked inside NotificationService.
    private func notifyNewlyTracked(
        _ newlyTracked: [(entryId: UUID, title: String, episode: Int)]
    ) async {
        guard trackedEpisodeNotificationsEnabled, !newlyTracked.isEmpty else { return }
        if newlyTracked.count <= 3 {
            for item in newlyTracked {
                await NotificationService.notifyTrackedEpisode(
                    entryId: item.entryId, title: item.title, episode: item.episode)
            }
        } else {
            await NotificationService.notifyTrackedSummary(
                episodeCount: newlyTracked.count,
                entryCount: Set(newlyTracked.map(\.entryId)).count
            )
        }
    }

    /// Plain-Arabic explanation of one Stremio item's sync outcome
    /// for the diagnostic log (Nexep 2.6). No ids/secrets included.
    private func diagnoseStremioOutcome(
        candidate: AnimeEntry,
        existing: AnimeEntry?,
        merged: AnimeEntry,
        forceFullResync: Bool,
        diagnose: (String, String) -> Void
    ) {
        let remote = Set(candidate.lastSyncedStremioEpisodeNumbers ?? [])
        let gained = merged.watchedSet.subtracting(existing?.watchedSet ?? [])
        func list(_ set: Set<Int>) -> String {
            set.sorted().map(String.init).joined(separator: "، ")
        }
        if merged.isHiddenFromTracking {
            diagnose(merged.title,
                     "مخفي من التتبع، فلم نغيّر تقدّمه. عند إلغاء الإخفاء ستُحسب حلقاته المشاهدة.")
            return
        }
        guard let existing else {
            diagnose(merged.title, remote.isEmpty
                ? "أُضيف من Stremio، ولا حلقات مشاهدة بعد."
                : "أُضيف من Stremio وحُسبت حلقاته المشاهدة: \(list(remote)).")
            return
        }
        let removed = Set(existing.manuallyRemovedEpisodeNumbers ?? [])
        let blocked = remote.intersection(removed)
        let stillMissing = remote.subtracting(merged.watchedSet).subtracting(removed)
        var parts: [String] = []
        if !gained.isEmpty {
            parts.append(forceFullResync
                ? "إعادة فحص كاملة: حُسبت حلقات كانت مشاهدة في Stremio وغير محسوبة: \(list(gained))."
                : "حُسبت حلقات جديدة مشاهدة في Stremio: \(list(gained)).")
        }
        if !stillMissing.isEmpty {
            parts.append("حلقات مشاهدة في Stremio لكنها ضمن خط الأساس السابق ولم تكن محسوبة محليًا: \(list(stillMissing)). استخدم «إعادة فحص كاملة» لحسابها.")
        }
        if !blocked.isEmpty {
            parts.append("حلقات مشاهدة في Stremio لكنك أزلتها يدويًا، فلم نعدها: \(list(blocked)).")
        }
        if parts.isEmpty {
            parts.append(remote.isEmpty
                ? "لا حلقات مشاهدة في Stremio بعد."
                : "لا حلقات جديدة؛ المحسوب عندنا يطابق Stremio.")
        }
        diagnose(merged.title, parts.joined(separator: " "))
    }

    private func mergeUnmatched(_ newItems: [UnmatchedStremioItem], seenIds: Set<String>) {
        let dismissed = Set(UserDefaults.standard.stringArray(forKey: Self.dismissedUnmatchedKey) ?? [])
        var merged = unmatchedItems.filter { seenIds.contains($0.id) }
        for item in newItems where !dismissed.contains(item.id) {
            if let index = merged.firstIndex(where: { $0.id == item.id }) {
                merged[index] = item
            } else {
                merged.append(item)
            }
        }
        // Anything now in the list is no longer unmatched.
        let knownStremioIds = Set(entries.compactMap { $0.stremioId })
        merged.removeAll { knownStremioIds.contains($0.id) }
        merged.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if merged != unmatchedItems {
            unmatchedItems = merged
            saveUnmatchedItems(allowEmpty: true)
        }
    }

    private static let dismissedUnmatchedKey = "dismissedUnmatchedStremioIds"

    /// Adds an unmatched item manually as an anime entry.
    func addUnmatchedManually(_ item: UnmatchedStremioItem) {
        let isMovie = item.type == "movie"
        let watched = item.watchedEpisodes ?? 0
        var entry = AnimeEntry(
            stremioId: item.id,
            title: item.name,
            posterPath: item.posterPath,
            totalEpisodes: isMovie ? 1 : 0,
            watchedEpisodes: watched,
            status: watched > 0 ? .watching : .plan,
            lastWatched: item.lastWatched
        )
        entry.mediaKind = MediaKind.anime.rawValue
        entry.isFilmFormat = isMovie
        entry.normalizeProgress()
        addOrUpdate(entry, source: .manual)
        unmatchedItems.removeAll { $0.id == item.id }
        saveUnmatchedItems(allowEmpty: true)
        Task { await refreshNotifications() }
    }

    /// Hides an unmatched item permanently (it will not reappear
    /// on the next sync).
    func dismissUnmatched(_ item: UnmatchedStremioItem) {
        var dismissed = UserDefaults.standard.stringArray(forKey: Self.dismissedUnmatchedKey) ?? []
        if !dismissed.contains(item.id) {
            dismissed.append(item.id)
            UserDefaults.standard.set(dismissed, forKey: Self.dismissedUnmatchedKey)
        }
        unmatchedItems.removeAll { $0.id == item.id }
        saveUnmatchedItems(allowEmpty: true)
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }

    /// Builds an entry for one Stremio library item, or explains
    /// why it could not be matched. Anime films (`type == "movie"`)
    /// are imported as one-episode entries when confirmed anime.
    private func makeOutcome(from item: StremioLibraryItem) async -> StremioItemOutcome {
        let stremioId = item.id
        let isMovie = item.type == "movie"
        let parsedId = StremioService.parseVideoId(stremioId)
        var provider = ""
        var providerItemId = ""
        switch parsedId {
        case .episode(let parsedProvider, let itemId, _, _):
            provider = parsedProvider
            providerItemId = itemId
        case .movie(let parsedProvider, let itemId):
            provider = parsedProvider
            providerItemId = itemId
        case nil:
            break
        }
        let isAnimeAddonId = StremioService.isAnimeProvider(provider)
        let imdbId: String? = provider == "imdb" ? providerItemId : nil

        var malId: Int?
        var anilistId: Int?
        if provider == "mal" { malId = Int(providerItemId) }
        if provider == "anilist" { anilistId = Int(providerItemId) }

        var cinemeta: CinemetaMeta?
        var tmdbShow: TMDBShow?
        var tmdbMovie: TMDBMovie?
        var tmdbDetails: TMDBDetails?
        var isAnime = isAnimeAddonId
        var metadataMissing = false

        if let imdbId, !imdbId.isEmpty {
            cinemeta = try? await stremioService.fetchCinemeta(
                imdbId: imdbId,
                type: isMovie ? "movie" : "series"
            )
            if cinemeta?.isJapaneseAnimation == true {
                isAnime = true
            }
            if hasTMDBKey {
                let find = try? await tmdbService.findByIMDb(apiKey: tmdbApiKey, imdbId: imdbId)
                tmdbShow = find?.tvResults.first
                tmdbMovie = find?.movieResults?.first
                if let tmdbShow,
                   (tmdbShow.genreIds ?? []).contains(16),
                   tmdbShow.originalLanguage == "ja" {
                    isAnime = true
                }
                if let tmdbMovie,
                   (tmdbMovie.genreIds ?? []).contains(16),
                   tmdbMovie.originalLanguage == "ja" {
                    isAnime = true
                }
            }
            if cinemeta == nil, tmdbShow == nil, tmdbMovie == nil {
                metadataMissing = true
            }
        }

        guard isAnime else {
            if metadataMissing || imdbId == nil {
                return .unmatched(UnmatchedStremioItem(
                    id: stremioId,
                    name: item.name ?? stremioId,
                    type: item.type ?? "series",
                    reason: metadataMissing
                        ? "ما لقينا بياناته في Cinemeta/TMDB عشان نتأكد إنه أنمي"
                        : "معرّفه (\(stremioId)) مو معروف عندنا",
                    posterPath: item.poster,
                    lastSeen: Date(),
                    watchedEpisodes: StremioService.watchedEpisodeSet(
                        state: item.state,
                        totalEpisodes: isMovie ? 1 : 0,
                        videos: [],
                        isMovie: isMovie,
                        threshold: watchThresholdFraction
                    ).count,
                    lastWatched: item.state?.lastWatchedDate
                ))
            }
            return .nonAnime
        }

        if hasTMDBKey {
            if isMovie, let tmdbMovie {
                tmdbDetails = try? await tmdbService.movieDetails(apiKey: tmdbApiKey, id: tmdbMovie.id)
            } else if let tmdbShow {
                tmdbDetails = try? await tmdbService.details(apiKey: tmdbApiKey, id: tmdbShow.id)
            }
        }

        let videos = cinemeta?.videos ?? []
        let seasons = tmdbDetails?.seasonInfos ?? []
        let totalEpisodes: Int
        if isMovie {
            totalEpisodes = 1
        } else if let number = tmdbDetails?.numberOfEpisodes, number > 0 {
            totalEpisodes = number
        } else {
            totalEpisodes = cinemeta?.regularVideos.count ?? 0
        }

        let remoteSet = StremioService.watchedEpisodeSet(
            state: item.state,
            totalEpisodes: totalEpisodes,
            videos: videos,
            seasons: seasons,
            isMovie: isMovie,
            threshold: watchThresholdFraction
        )
        let lastWatched = item.state?.lastWatchedDate
        let status: WatchStatus
        if item.state?.flaggedWatched == true
            || (totalEpisodes > 0 && (1...totalEpisodes).allSatisfy { remoteSet.contains($0) }) {
            status = .completed
        } else if !remoteSet.isEmpty || lastWatched != nil {
            status = .watching
        } else {
            status = .plan
        }

        let englishCandidate = Self.firstNonEmpty(
            tmdbDetails?.englishName.flatMap {
                AnimeEntry.looksJapanese($0) || AnimeEntry.looksArabic($0) ? nil : $0
            },
            (cinemeta?.name).flatMap {
                AnimeEntry.looksJapanese($0) || AnimeEntry.looksArabic($0) ? nil : $0
            },
            (item.name).flatMap {
                AnimeEntry.looksJapanese($0) || AnimeEntry.looksArabic($0) ? nil : $0
            }
        )
        let arabicCandidate = [tmdbDetails?.name, tmdbShow?.name, tmdbMovie?.title]
            .compactMap { $0 }
            .first { AnimeEntry.looksArabic($0) }
        let title = Self.firstNonEmpty(
            englishCandidate,
            tmdbDetails?.displayTitle, tmdbShow?.name, tmdbMovie?.title,
            cinemeta?.name, item.name,
            tmdbDetails?.originalName, tmdbShow?.originalName
        ) ?? "بدون عنوان"
        let originalTitle = Self.firstNonEmpty(
            tmdbDetails?.originalName, tmdbDetails?.originalTitle,
            tmdbShow?.originalName, tmdbMovie?.originalTitle
        ) ?? ""
        let posterPath = Self.firstNonEmpty(
            tmdbDetails?.posterPath, tmdbShow?.posterPath, tmdbMovie?.posterPath,
            cinemeta?.poster, item.poster
        )
        let overview = Self.firstNonEmpty(
            tmdbDetails?.overview, tmdbShow?.overview, tmdbMovie?.overview,
            cinemeta?.description
        ) ?? ""
        var genres = TMDBService.genreNames(for: tmdbDetails?.genres)
        if genres.isEmpty {
            genres = TMDBService.genreNames(for: tmdbShow?.genreIds ?? tmdbMovie?.genreIds)
        }
        if genres.isEmpty {
            genres = cinemeta?.genres ?? []
        }

        var entry = AnimeEntry(
            tmdbId: tmdbDetails?.id ?? tmdbShow?.id ?? tmdbMovie?.id,
            imdbId: imdbId,
            stremioId: stremioId,
            title: title,
            originalTitle: originalTitle,
            posterPath: posterPath,
            overview: overview,
            totalEpisodes: totalEpisodes,
            watchedEpisodes: remoteSet.count,
            status: status,
            genres: genres,
            lastWatched: lastWatched,
            watchedEpisodeNumbers: remoteSet.sorted(),
            lastSyncedStremioEpisodeNumbers: remoteSet.sorted(),
            lastStremioFingerprint: fingerprint(for: item),
            seasons: Self.stremioSeasonInfos(from: videos, keeping: seasons)
                ?? (seasons.isEmpty ? nil : seasons),
            mediaKind: MediaKind.anime.rawValue,
            isFilmFormat: isMovie,
            firstAirYear: tmdbDetails?.firstAirYear ?? tmdbMovie?.releaseYear ?? cinemeta?.releaseYear,
            englishTitle: englishCandidate,
            arabicTitle: arabicCandidate
        )
        entry.anilistId = anilistId
        entry.malId = malId
        if let tmdbDetails, !isMovie {
            applyEpisodeInfo(tmdbDetails, to: &entry)
        }
        if isMovie, let runtime = tmdbDetails?.runtime, runtime > 0 {
            entry.episodeRuntimeMinutes = runtime
        }
        if entry.episodeRuntimeMinutes == nil,
           let runtimeText = cinemeta?.runtime,
           let minutes = Int(runtimeText.filter { $0.isNumber }),
           minutes > 0, minutes < 600 {
            entry.episodeRuntimeMinutes = minutes
        }
        if tmdbDetails == nil, let cinemeta {
            Self.applyCinemetaNextEpisode(cinemeta, to: &entry)
        } else if let cinemeta {
            // TMDB gave next/last; enrich with Cinemeta's dated
            // future episodes (absolute numbering), deduplicated
            // and capped by normalizeProgress().
            let extra = Self.cinemetaUpcomingEpisodes(cinemeta, seasons: entry.seasons ?? [])
            if !extra.isEmpty {
                entry.upcomingEpisodes = (entry.upcomingEpisodes ?? []) + extra
            }
        }
        entry.normalizeProgress()
        return .entry(entry)
    }

    // MARK: - Nexep 2.9: conflicts, Trakt, sequels, streak

    /// Current consecutive-day watching streak (historical imports
    /// excluded, matching Stats).
    func currentStreakDays() -> Int {
        let calendar = Calendar.current
        let days = Set(
            watchEvents
                .filter { $0.isHistorical != true }
                .map { calendar.startOfDay(for: $0.date) })
        var day = calendar.startOfDay(for: Date())
        if !days.contains(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day),
                  days.contains(yesterday) else { return 0 }
            day = yesterday
        }
        var streak = 0
        while days.contains(day) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day)
            else { break }
            day = previous
        }
        return streak
    }

    /// «اعتماد الأعلى»: adopt remote progress locally. Episodes
    /// the user explicitly un-watched by hand are NOT re-added
    /// (2.6 manual-removal protection wins), and a manual status
    /// is preserved by `setEpisodesWatched`/`applyManualProgress`.
    func adoptRemoteProgress(_ conflict: ProgressConflict) {
        guard let entry = entry(id: conflict.entryId) else {
            dismissConflict(conflict, remember: true)
            return
        }
        let removed = Set(entry.manuallyRemovedEpisodeNumbers ?? [])
        var target = conflict.remoteProgress
        if entry.totalEpisodes > 0 {
            target = min(target, entry.totalEpisodes)
        }
        let episodes = target > 0
            ? Set(1...target).subtracting(removed)
            : Set<Int>()
        setEpisodesWatched(entry, episodes: episodes, watched: true)
        dismissConflict(conflict, remember: true)
    }

    /// «إبقاء المحلي»: dismiss and remember this exact remote
    /// value so the same conflict is not re-shown every sync.
    func keepLocalProgress(_ conflict: ProgressConflict) {
        dismissConflict(conflict, remember: true)
    }

    private func dismissConflict(_ conflict: ProgressConflict, remember: Bool) {
        progressConflicts.removeAll { $0.id == conflict.id }
        guard remember else { return }
        var dismissed = UserDefaults.standard.stringArray(
            forKey: Self.dismissedConflictsKey) ?? []
        if !dismissed.contains(conflict.id) {
            dismissed.append(conflict.id)
            UserDefaults.standard.set(
                Array(dismissed.suffix(200)), forKey: Self.dismissedConflictsKey)
        }
    }

    var hasTraktClientId: Bool {
        !traktClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Trakt OAuth login (authorization code + PKCE S256, no
    /// client secret) via `anitr://oauth/trakt`.
    func loginTrakt() async {
        guard !traktLoggingIn else { return }
        traktLoggingIn = true
        defer { traktLoggingIn = false }
        do {
            let tokens = try await oauthService.loginTrakt(clientId: traktClientId)
            saveTraktTokens(tokens)
            traktConnected = true
            traktMessage = "تم ربط Trakt. تقدر الحين تعلّق وتعجب من صفحة أي أنمي."
        } catch {
            traktMessage = (error as? LocalizedError)?.errorDescription
                ?? "تعذّر تسجيل دخول Trakt."
        }
    }

    func disconnectTrakt() {
        Keychain.delete(account: Self.traktTokenAccount)
        Keychain.delete(account: Self.traktRefreshTokenAccount)
        Keychain.delete(account: Self.traktTokenExpiryAccount)
        traktConnected = false
        traktMessage = "تم قطع ربط Trakt. تعليقاتك على Trakt تبقى كما هي."
    }

    private func saveTraktTokens(_ tokens: TraktTokens) {
        Keychain.save(tokens.accessToken, account: Self.traktTokenAccount)
        if let refresh = tokens.refreshToken {
            Keychain.save(refresh, account: Self.traktRefreshTokenAccount)
        }
        if let expiresAt = tokens.expiresAt {
            Keychain.save(
                String(expiresAt.timeIntervalSince1970),
                account: Self.traktTokenExpiryAccount)
        }
    }

    /// Valid Trakt access token, refreshing (single-use refresh
    /// token, rotated on every refresh) when expired/near expiry.
    func freshTraktToken() async -> String? {
        guard let token = Keychain.load(account: Self.traktTokenAccount) else {
            traktConnected = false
            return nil
        }
        let expiry = Keychain.load(account: Self.traktTokenExpiryAccount)
            .flatMap(Double.init)
            .map { Date(timeIntervalSince1970: $0) }
        if let expiry, expiry > Date().addingTimeInterval(3600) {
            return token
        }
        guard hasTraktClientId,
              let refresh = Keychain.load(account: Self.traktRefreshTokenAccount)
        else {
            return expiry == nil ? token : nil
        }
        do {
            let tokens = try await oauthService.refreshTrakt(
                clientId: traktClientId, refreshToken: refresh)
            saveTraktTokens(tokens)
            return tokens.accessToken
        } catch {
            // Keep the old token if it has not actually expired yet.
            if let expiry, expiry > Date() { return token }
            traktConnected = false
            traktMessage = "انتهت جلسة Trakt. سجّل الدخول من جديد من الإعدادات."
            return nil
        }
    }

    /// Sequel check (Nexep 2.9): AniList SEQUEL relations for
    /// completed entries, throttled to once a day unless forced.
    func checkSequels(force: Bool = false) async {
        guard sequelAlertsEnabled else { return }
        await SequelCheckService.check(
            entries: visibleEntries, force: force)
    }
}
