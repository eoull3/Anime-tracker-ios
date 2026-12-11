import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: Store

    @State private var tmdbKeyInput = ""
    @State private var tmdbMessage: String?

    @State private var linkCode: String?
    @State private var linkURL: URL?
    @State private var isConnecting = false
    @State private var connectMessage: String?
    @State private var pollTask: Task<Void, Never>?

    @State private var anilistTokenInput = ""
    @State private var malTokenInput = ""
    @State private var showAniListManualToken = false
    @State private var showMALManualToken = false

    private let stremioService = StremioService()

    var body: some View {
        NavigationStack {
            Form {
                tmdbSection
                stremioSection
                malSection
                anilistSection
                notificationsSection
                aboutSection
            }
            .navigationTitle("الإعدادات")
            .onAppear {
                tmdbKeyInput = store.tmdbApiKey
            }
            .onDisappear {
                pollTask?.cancel()
                pollTask = nil
                isConnecting = false
            }
        }
    }

    // MARK: - TMDB

    private var tmdbSection: some View {
        Section {
            SecureField("مفتاح TMDB API", text: $tmdbKeyInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .environment(\.layoutDirection, .leftToRight)

            HStack {
                Button {
                    store.saveTMDBKey(tmdbKeyInput)
                    tmdbKeyInput = store.tmdbApiKey
                    tmdbMessage = store.hasTMDBKey ? "حُفظ المفتاح على جهازك." : "أدخل المفتاح أولًا."
                } label: {
                    Label("حفظ المفتاح", systemImage: "checkmark.circle.fill")
                }
                .disabled(tmdbKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()

                if store.hasTMDBKey {
                    Button(role: .destructive) {
                        store.clearTMDBKey()
                        tmdbKeyInput = ""
                        tmdbMessage = "حُذف المفتاح من الجهاز."
                    } label: {
                        Label("مسح", systemImage: "trash")
                    }
                }
            }

            if let tmdbMessage {
                Text(tmdbMessage)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Link(destination: URL(string: "https://www.themoviedb.org/settings/api")!) {
                Label("احصل على مفتاح API من TMDB", systemImage: "arrow.up.left.square")
            }
        } header: {
            Text("TMDB")
        } footer: {
            Text("يُستخدم المفتاح لاكتشاف الأنمي والبحث عنه وجلب بياناته. يُحفظ في سلسلة مفاتيح الجهاز (Keychain) ولا يغادره إلا إلى TMDB.")
        }
    }

    // MARK: - Stremio

    private var stremioSection: some View {
        Section {
            if store.stremioConnected {
                connectedContent
            } else if isConnecting, let linkCode {
                connectingContent(code: linkCode)
            } else {
                disconnectedContent
            }

            if let connectMessage {
                Text(connectMessage)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text("Stremio")
        } footer: {
            Text("اربط حساب Stremio لمزامنة مكتبتك تلقائيًا: تُستورد المسلسلات اليابانية المتحركة فقط، ولا تُحذف أي عناصر من قائمتك، ولا يتغيّر تقييمك أو ملاحظاتك.")
        }
    }

    private var disconnectedContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("غير مرتبط", systemImage: "link.badge.plus")
                .foregroundColor(.secondary)
            Text("عند الربط سيظهر رمز؛ افتح رابط الموافقة وسجّل دخولك في Stremio للموافقة عليه. لا يصل التطبيق إلى كلمة مرورك أبدًا.")
                .font(.footnote)
                .foregroundColor(.secondary)
            Button {
                startConnecting()
            } label: {
                Label("ربط حساب Stremio", systemImage: "link")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
        }
        .padding(.vertical, 4)
    }

    private func connectingContent(code: String) -> some View {
        VStack(spacing: 14) {
            Text("رمز الربط")
                .font(.subheadline)
                .foregroundColor(.secondary)

            Text(code)
                .font(.system(size: 40, weight: .bold, design: .monospaced))
                .textSelection(.enabled)
                .environment(\.layoutDirection, .leftToRight)

            if let linkURL {
                Link(destination: linkURL) {
                    Label("فتح رابط الموافقة في Stremio", systemImage: "arrow.up.left.square.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
            }

            HStack(spacing: 10) {
                ProgressView()
                Text("بانتظار موافقتك في Stremio…")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Button("إلغاء", role: .cancel) {
                cancelConnecting()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var connectedContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("مرتبط بحساب Stremio", systemImage: "checkmark.circle.fill")
                .foregroundColor(.green)

            if let lastSyncDate = store.lastSyncDate {
                Text("آخر مزامنة: \(Self.dateFormatter.string(from: lastSyncDate))")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            if let lastSyncMessage = store.lastSyncMessage {
                Text(lastSyncMessage)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Button {
                Task { await store.syncStremio() }
            } label: {
                if store.stremioSyncing {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("جارٍ المزامنة…")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                } else {
                    Label("المزامنة الآن", systemImage: "arrow.triangle.2.circlepath")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
            .disabled(store.stremioSyncing)

            Button(role: .destructive) {
                store.disconnectStremio()
            } label: {
                Label("فصل حساب Stremio", systemImage: "link.badge.minus")
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Connect flow

    @MainActor
    private func startConnecting() {
        guard !isConnecting else { return }
        isConnecting = true
        connectMessage = nil
        linkCode = nil
        linkURL = nil

        pollTask = Task {
            do {
                let link = try await stremioService.createLink()
                guard !Task.isCancelled else { return }
                linkCode = link.code
                linkURL = link.link

                // Poll every 3 seconds for up to ~5 minutes.
                for _ in 0..<100 {
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !Task.isCancelled else { return }
                    if let authKey = try await stremioService.pollLink(code: link.code) {
                        guard !Task.isCancelled else { return }
                        store.connectStremio(authKey: authKey)
                        connectMessage = "تم ربط حساب Stremio بنجاح."
                        isConnecting = false
                        linkCode = nil
                        linkURL = nil
                        await store.syncStremio()
                        return
                    }
                }
                connectMessage = "انتهت مهلة الربط. حاول مرة أخرى ووافق على الرمز بسرعة أكبر."
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled {
                    connectMessage = (error as? LocalizedError)?.errorDescription
                        ?? "تعذّر بدء ربط Stremio."
                }
            }
            if !Task.isCancelled {
                isConnecting = false
                linkCode = nil
                linkURL = nil
            }
        }
    }

    @MainActor
    private func cancelConnecting() {
        pollTask?.cancel()
        pollTask = nil
        isConnecting = false
        linkCode = nil
        linkURL = nil
        connectMessage = "أُلغي الربط."
    }

    // MARK: - AniList

    private var anilistSection: some View {
        Section {
            if store.anilistConnected {
                Label("مرتبط بـ AniList", systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)
                Button {
                    Task { await store.syncAniList() }
                } label: {
                    if store.anilistSyncing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("جارٍ المزامنة…")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    } else {
                        Label("مزامنة قائمتي إلى AniList", systemImage: "arrow.triangle.2.circlepath")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(store.anilistSyncing)

                Button(role: .destructive) {
                    store.disconnectAniList()
                    anilistTokenInput = ""
                } label: {
                    Label("فصل AniList", systemImage: "link.badge.minus")
                        .frame(maxWidth: .infinity)
                }
            } else {
                Text("١. من anilist.co/settings/developer أنشئ عميلًا جديدًا (Create New Client) وسمّه Anitr.\n٢. في خانة Redirect URL اكتب: anitr://oauth/anilist\n٣. انسخ رقم Client ID والصقه هنا، ثم اضغط تسجيل الدخول ووافق في صفحة AniList.")
                    .font(.footnote)
                    .foregroundColor(.secondary)

                TextField("Client ID الخاص بـ AniList", text: $store.anilistClientId)
                    .keyboardType(.numberPad)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .environment(\.layoutDirection, .leftToRight)

                Button {
                    Task { await store.loginAniList() }
                } label: {
                    if store.anilistLoggingIn {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("جارٍ تسجيل الدخول…")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    } else {
                        Label("تسجيل الدخول إلى AniList", systemImage: "person.crop.circle.badge.checkmark")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(store.anilistLoggingIn
                    || store.anilistClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                DisclosureGroup("عندي توكن جاهز (احتياطي)", isExpanded: $showAniListManualToken) {
                    SecureField("Access Token الخاص بـ AniList", text: $anilistTokenInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .environment(\.layoutDirection, .leftToRight)
                    Button {
                        store.saveAniListToken(anilistTokenInput)
                        anilistTokenInput = ""
                        store.anilistMessage = store.anilistConnected
                            ? "حُفظ التوكن على جهازك. اضغط مزامنة لرفع قائمتك."
                            : "أدخل التوكن أولًا."
                    } label: {
                        Label("حفظ التوكن وربط AniList", systemImage: "link")
                    }
                    .disabled(anilistTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .font(.footnote)
            }

            if let message = store.anilistMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text("AniList")
        } footer: {
            Text("تسجيل الدخول يتم داخل التطبيق عبر صفحة AniList الرسمية، ولا يصل التطبيق إلى كلمة مرورك. التوكن يُحفظ في Keychain ويُستخدم لرفع تقدمك وحالتك وتقييمك فقط.")
        }
    }

    // MARK: - MyAnimeList

    private var malSection: some View {
        Section {
            if store.malConnected {
                Label("مرتبط بـ MyAnimeList", systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)
                Button {
                    Task { await store.syncMyAnimeList() }
                } label: {
                    if store.malSyncing {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("جارٍ المزامنة…")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    } else {
                        Label("مزامنة قائمتي إلى MyAnimeList", systemImage: "arrow.triangle.2.circlepath")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(store.malSyncing)

                Button(role: .destructive) {
                    store.disconnectMAL()
                    malTokenInput = ""
                } label: {
                    Label("فصل MyAnimeList", systemImage: "link.badge.minus")
                        .frame(maxWidth: .infinity)
                }
            } else {
                Text("١. من myanimelist.net/apiconfig أنشئ تطبيقًا جديدًا (Create ID) وسمّه Anitr.\n٢. اختر App Type: Other، وفي خانة App Redirect URL اكتب: anitr://oauth/mal\n٣. انسخ Client ID والصقه هنا، ثم اضغط تسجيل الدخول ووافق في صفحة MyAnimeList.")
                    .font(.footnote)
                    .foregroundColor(.secondary)

                TextField("Client ID الخاص بـ MyAnimeList", text: $store.malClientId)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .environment(\.layoutDirection, .leftToRight)

                Button {
                    Task { await store.loginMyAnimeList() }
                } label: {
                    if store.malLoggingIn {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("جارٍ تسجيل الدخول…")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    } else {
                        Label("تسجيل الدخول إلى MyAnimeList", systemImage: "person.crop.circle.badge.checkmark")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(store.malLoggingIn
                    || store.malClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                DisclosureGroup("عندي توكن جاهز (احتياطي)", isExpanded: $showMALManualToken) {
                    SecureField("Access Token الخاص بـ MyAnimeList", text: $malTokenInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .environment(\.layoutDirection, .leftToRight)
                    Button {
                        store.saveMALToken(malTokenInput)
                        malTokenInput = ""
                        store.malMessage = store.malConnected
                            ? "حُفظ التوكن على جهازك. اضغط مزامنة لرفع قائمتك."
                            : "أدخل التوكن أولًا."
                    } label: {
                        Label("حفظ التوكن وربط MyAnimeList", systemImage: "link")
                    }
                    .disabled(malTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .font(.footnote)
            }

            if let message = store.malMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text("MyAnimeList")
        } footer: {
            Text("تسجيل الدخول يتم داخل التطبيق عبر صفحة MyAnimeList الرسمية، ولا يصل التطبيق إلى كلمة مرورك. التوكنات تُحفظ في Keychain وتُجدّد تلقائيًا عند انتهائها، وتُستخدم لرفع تقدمك وحالتك وتقييمك فقط.")
        }
    }

    // MARK: - Notifications

    private var notificationsSection: some View {
        Section {
            if store.notificationsAuthorized {
                Label("التنبيهات مفعّلة", systemImage: "bell.fill")
                    .foregroundColor(.green)
                Button {
                    Task {
                        await store.refreshNextEpisodeInfo()
                    }
                } label: {
                    Label("تحديث مواعيد الحلقات والتنبيهات", systemImage: "arrow.triangle.2.circlepath")
                }
            } else {
                Button {
                    Task { await store.requestNotificationPermission() }
                } label: {
                    Label("تفعيل التنبيهات", systemImage: "bell.badge.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
            }
        } header: {
            Text("التنبيهات")
        } footer: {
            Text("بننبّهك عند نزول حلقة جديدة للأنميات اللي تتابعها (إذا عرفنا موعدها من TMDB)، وبنذكّرك إذا وقفت عن أنمي أسبوعين: «نسيت أنمي؟». كلها تنبيهات محلية من جهازك.")
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section("حول التطبيق") {
            HStack {
                Text("Anitr")
                Spacer()
                Text("الإصدار 2.1")
                    .foregroundColor(.secondary)
            }
            Text("قائمتك ومفاتيحك محفوظة على جهازك فقط.")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
