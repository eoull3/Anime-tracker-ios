import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
    @State private var showingAniListImportConfirmation = false
    @State private var showingMALImportConfirmation = false

    @State private var advancedExpanded = false

    @State private var excludeNotesFromBackup = true
    @State private var backupURL: URL?
    @State private var backupMessage: String?
    @State private var showingRestoreImporter = false
    @State private var pendingRestoreData: Data?
    @State private var showingRestoreConfirmation = false

    private let stremioService = StremioService()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        accountPage
                    } label: {
                        settingsRow("الحساب", "تسجيل الدخول بجوجل وApple",
                                    icon: "person.crop.circle.fill", color: .indigo)
                    }
                }

                Section {
                    NavigationLink {
                        appearancePage
                    } label: {
                        settingsRow("المظهر", "اللون، الاتجاه، لغة الأسماء، أقسام الرئيسية",
                                    icon: "paintbrush.fill", color: .purple)
                    }
                    NavigationLink {
                        connectionsPage
                    } label: {
                        settingsRow("الربط", "Stremio، AniList، MyAnimeList، Trakt",
                                    icon: "link", color: .blue)
                    }
                    NavigationLink {
                        notificationsPage
                    } label: {
                        settingsRow("التتبع والتنبيهات", "عتبة المشاهدة، التذكيرات، التحديث بالخلفية",
                                    icon: "bell.fill", color: .orange)
                    }
                    NavigationLink {
                        listsPage
                    } label: {
                        settingsRow("القوائم والأصدقاء", "قوائم مخصصة، بطاقة السنة، تصدير ومقارنة",
                                    icon: "list.star", color: .green)
                    }
                }

                Section {
                    NavigationLink {
                        dataPage
                    } label: {
                        settingsRow("البيانات", "نسخ احتياطي، عناصر لم تُطابق، سجل التشخيص",
                                    icon: "externaldrive.fill", color: .gray)
                    }
                    NavigationLink {
                        keysPage
                    } label: {
                        settingsRow("المفاتيح", "TMDB، Google Client ID، التوكنات",
                                    icon: "key.fill", color: .pink)
                    }
                }

                Section {
                    NavigationLink {
                        aboutPage
                    } label: {
                        settingsRow("حول التطبيق", "الإصدار وتوقيع SideStore",
                                    icon: "info.circle.fill", color: .teal)
                    }
                }
            }
            .nexepBackground()
            .navigationTitle("الإعدادات")
            .onAppear {
                tmdbKeyInput = store.tmdbApiKey
            }
        }
    }

    // MARK: - Settings pages (each opens from the main list)

    private func settingsRow(
        _ title: String,
        _ subtitle: String,
        icon: String,
        color: Color
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 32, height: 32)
                .background(color)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    private var accountPage: some View {
        Form {
            profileSection
        }
        .navigationTitle("الحساب")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var appearancePage: some View {
        Form {
            appearanceSection
        }
        .navigationTitle("المظهر")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var connectionsPage: some View {
        Form {
            connectionStatusSection
            stremioSection
            anilistSection
            malSection
            traktSection
        }
        .navigationTitle("الربط")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            pollTask?.cancel()
            pollTask = nil
            isConnecting = false
        }
    }

    private var notificationsPage: some View {
        Form {
            trackingOptionsSection
            backgroundSection
        }
        .navigationTitle("التتبع والتنبيهات")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var listsPage: some View {
        Form {
            listsAndWrappedSection
            friendsSection
        }
        .navigationTitle("القوائم والأصدقاء")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var dataPage: some View {
        Form {
            backupSection
            unmatchedSection
            syncDiagnosticsSection
        }
        .navigationTitle("البيانات")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            makeBackupFile()
        }
        .onChange(of: excludeNotesFromBackup) { _ in
            makeBackupFile()
        }
        .onChange(of: store.entries) { _ in
            makeBackupFile()
        }
        .fileImporter(
            isPresented: $showingRestoreImporter,
            allowedContentTypes: [.json]
        ) { result in
            handleRestorePick(result)
        }
        .confirmationDialog(
            "استرجاع النسخة الاحتياطية؟",
            isPresented: $showingRestoreConfirmation,
            titleVisibility: .visible
        ) {
            Button("استرجاع واستبدال الحالي", role: .destructive) {
                performRestore()
            }
            Button("إلغاء", role: .cancel) {
                pendingRestoreData = nil
            }
        } message: {
            Text("إذا كانت نسخة Nexep كاملة، بيُستبدل محتوى قائمتك وسجل مشاهدتك الحالي بمحتواها (والحالي ينحفظ في نسخ داخلية). وإذا كانت قائمة مشتركة، بتندمج مع قائمتك بدون حذف.")
        }
    }

    private var keysPage: some View {
        Form {
            advancedSection
        }
        .navigationTitle("المفاتيح")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            tmdbKeyInput = store.tmdbApiKey
            advancedExpanded = true
        }
    }

    private var aboutPage: some View {
        Form {
            signingSection
            aboutSection
        }
        .navigationTitle("حول التطبيق")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Profile + Sign in with Apple (3.1)

    private var profileSection: some View {
        Section {
            GoogleSignInSection()
            AppleSignInSection()
        } header: {
            Text("الحساب")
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
            .tint(Color.accentColor)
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
                .tint(Color.accentColor)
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
            .tint(Color.accentColor)
            .disabled(store.stremioSyncing)

            Button {
                Task { await store.syncStremio(forceFullResync: true) }
            } label: {
                Label("إعادة فحص كاملة", systemImage: "arrow.clockwise.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(store.stremioSyncing)
            Text("لو شاهدت حلقة في Stremio وما انحسبت عندنا، إعادة الفحص الكاملة تعيد تقييم كل العناصر وتحسب المشاهد فعليًا، بدون ما ترجّع حلقات أزلتها يدويًا.")
                .font(.footnote)
                .foregroundColor(.secondary)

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
                .tint(Color.accentColor)
                .disabled(store.anilistSyncing)

                Button {
                    showingAniListImportConfirmation = true
                } label: {
                    Label("استيراد من AniList", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(Color.accentColor)
                .disabled(store.anilistSyncing)
                .confirmationDialog(
                    "استيراد قائمتك من AniList؟",
                    isPresented: $showingAniListImportConfirmation,
                    titleVisibility: .visible
                ) {
                    Button("استيراد ودمج") {
                        Task { await store.importAniList() }
                    }
                    Button("إلغاء", role: .cancel) {}
                } message: {
                    Text("بنضيف الأنميات الجديدة لقائمتك ونحدّث تقدم الموجود بالأعلى، بدون ما نمسح أو ننزّل أي شي وبدون تغيير حالاتك اليدوية.")
                }

                Button(role: .destructive) {
                    store.disconnectAniList()
                    anilistTokenInput = ""
                } label: {
                    Label("فصل AniList", systemImage: "link.badge.minus")
                        .frame(maxWidth: .infinity)
                }
            } else {
                if store.hasEmbeddedAniListClientId {
                    Text("اضغط تسجيل الدخول ووافق في صفحة AniList، وخلاص.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    Text("١. من anilist.co/settings/developer أنشئ عميلًا جديدًا (Create New Client) وسمّه Nexep.\n٢. في خانة Redirect URL اكتب: anitr://oauth/anilist\n٣. انسخ رقم Client ID والصقه هنا، ثم اضغط تسجيل الدخول ووافق في صفحة AniList.")
                        .font(.footnote)
                        .foregroundColor(.secondary)

                    Link(destination: URL(string: "https://anilist.co/settings/developer")!) {
                        Label("إنشاء تطبيق AniList", systemImage: "arrow.up.left.square")
                    }

                    Text(store.anilistClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "الصق Client ID في قسم «متقدم» تحت، ثم ارجع واضغط تسجيل الدخول."
                         : "Client ID محفوظ (في قسم «متقدم» تحت). اضغط تسجيل الدخول.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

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
                .tint(Color.accentColor)
                .disabled(store.anilistLoggingIn
                    || store.effectiveAniListClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
                .tint(Color.accentColor)
                .disabled(store.malSyncing)

                Button {
                    showingMALImportConfirmation = true
                } label: {
                    Label("استيراد من MyAnimeList", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(Color.accentColor)
                .disabled(store.malSyncing)
                .confirmationDialog(
                    "استيراد قائمتك من MyAnimeList؟",
                    isPresented: $showingMALImportConfirmation,
                    titleVisibility: .visible
                ) {
                    Button("استيراد ودمج") {
                        Task { await store.importMyAnimeList() }
                    }
                    Button("إلغاء", role: .cancel) {}
                } message: {
                    Text("بنضيف الأنميات الجديدة لقائمتك ونحدّث تقدم الموجود بالأعلى، بدون ما نمسح أو ننزّل أي شي وبدون تغيير حالاتك اليدوية.")
                }

                Button(role: .destructive) {
                    store.disconnectMAL()
                    malTokenInput = ""
                } label: {
                    Label("فصل MyAnimeList", systemImage: "link.badge.minus")
                        .frame(maxWidth: .infinity)
                }
            } else {
                if store.hasEmbeddedMALClientId {
                    Text("اضغط تسجيل الدخول ووافق في صفحة MyAnimeList، وخلاص.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    Text("١. من myanimelist.net/apiconfig أنشئ تطبيقًا جديدًا (Create ID) وسمّه Nexep.\n٢. اختر App Type: Other، وفي خانة App Redirect URL اكتب: anitr://oauth/mal\n٣. انسخ Client ID والصقه هنا، ثم اضغط تسجيل الدخول ووافق في صفحة MyAnimeList.")
                        .font(.footnote)
                        .foregroundColor(.secondary)

                    Link(destination: URL(string: "https://myanimelist.net/apiconfig")!) {
                        Label("إنشاء تطبيق MyAnimeList", systemImage: "arrow.up.left.square")
                    }

                    Text(store.malClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "الصق Client ID في قسم «متقدم» تحت، ثم ارجع واضغط تسجيل الدخول."
                         : "Client ID محفوظ (في قسم «متقدم» تحت). اضغط تسجيل الدخول.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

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
                .tint(Color.accentColor)
                .disabled(store.malLoggingIn
                    || store.effectiveMALClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let message = store.malMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text("MyAnimeList")
        } footer: {
            Text("تسجيل الدخول يتم داخل التطبيق عبر صفحة MyAnimeList الرسمية، ولا يصل التطبيق إلى كلمة مرورك. التوكنات تُحفظ في Keychain وتُجدّد تلقائيًا عند انتهائها، وتُستخدم لرفع تقدمك وحالتك وتقييمك واستيراد قائمتك عند طلبك فقط.")
        }
    }

    // MARK: - Connection status (top)

    private var connectionStatusSection: some View {
        Section {
            connectionRow(name: "Google (هوية محلية)", systemImage: "person.crop.circle.badge.checkmark",
                          connected: store.googleSignedIn)
            connectionRow(name: "Apple (هوية محلية)", systemImage: "apple.logo",
                          connected: store.appleSignedIn)
            connectionRow(name: "Stremio", systemImage: "play.tv.fill",
                          connected: store.stremioConnected)
            connectionRow(name: "AniList", systemImage: "list.bullet.rectangle.fill",
                          connected: store.anilistConnected)
            connectionRow(name: "MyAnimeList", systemImage: "list.bullet.rectangle.portrait.fill",
                          connected: store.malConnected)
            connectionRow(name: "Trakt", systemImage: "text.bubble.fill",
                          connected: store.traktConnected)
            connectionRow(name: "TMDB", systemImage: "film.fill",
                          connected: store.hasTMDBKey)
            connectionRow(name: "التنبيهات", systemImage: "bell.fill",
                          connected: store.notificationsAuthorized)
        } header: {
            Text("حالة الربط")
        } footer: {
            Text("الأخضر يعني متصل وجاهز، والرمادي يعني لسى ما ربطته. أهم ربط هو Stremio، والباقي اختياري.")
        }
    }

    private func connectionRow(name: String, systemImage: String, connected: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundColor(connected ? .green : .gray)
                .frame(width: 28)
            Text(name)
                .font(.subheadline.weight(.semibold))
            Spacer()
            Circle()
                .fill(connected ? Color.green : Color.gray)
                .frame(width: 10, height: 10)
            Text(connected ? "متصل" : "غير متصل")
                .font(.footnote.bold())
                .foregroundColor(connected ? .green : .gray)
        }
        .padding(.vertical, 2)
    }


    // MARK: - Trakt comments (Nexep 2.9)

    private var traktSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "text.bubble.fill")
                    .foregroundColor(store.traktConnected ? .green : .gray)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Trakt — تعليقات المجتمع")
                        .font(.subheadline.weight(.semibold))
                    Text(store.traktConnected
                        ? "متصل، تقدر تعلّق وتعجب من صفحة أي أنمي أو حلقة."
                        : "القراءة تحتاج Client ID فقط، والتعليق والإعجاب يحتاجان تسجيل دخول.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Circle()
                    .fill(store.traktConnected ? Color.green : Color.gray)
                    .frame(width: 10, height: 10)
            }
            .padding(.vertical, 2)

            TextField("Trakt Client ID", text: $store.traktClientId)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
                .environment(\.layoutDirection, .leftToRight)

            if store.traktConnected {
                Button(role: .destructive) {
                    store.disconnectTrakt()
                } label: {
                    Label("قطع ربط Trakt", systemImage: "link.badge.minus")
                }
            } else {
                Button {
                    Task { await store.loginTrakt() }
                } label: {
                    if store.traktLoggingIn {
                        ProgressView()
                    } else {
                        Label("تسجيل دخول Trakt", systemImage: "person.crop.circle.badge.checkmark")
                    }
                }
                .disabled(!store.hasTraktClientId || store.traktLoggingIn)
            }
            if let message = store.traktMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("كيف أنشئ تطبيق Trakt API؟") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("١. سجّل دخولك في trakt.tv ثم افتح صفحة إنشاء تطبيق API من إعدادات حسابك (API Apps).")
                    Text("٢. أنشئ تطبيقًا جديدًا باسم مثل Nexep، وضع Redirect URI بالضبط: anitr://oauth/trakt")
                    Text("٣. انسخ Client ID والصقه فوق. ما تحتاج Client Secret أبدًا: تسجيل الدخول عندنا بـ PKCE حسب توثيق Trakt الحالي، فلا تشارك السر مع أحد.")
                    Text("٤. اضغط تسجيل دخول Trakt ووافق. التعليقات على Trakt بالإنجليزية وبـ٥ كلمات على الأقل، مع وسم الحرق بصدق.")
                }
                .font(.footnote)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Trakt")
        } footer: {
            Text("Client ID ليس سرًا ويُحفظ على جهازك، وتوكنات تسجيل الدخول في Keychain وتتجدد تلقائيًا. ما فيه أي مفتاح مدمج في التطبيق.")
        }
    }

    // MARK: - Custom lists + Wrapped (Nexep 2.9)

    private var listsAndWrappedSection: some View {
        Section {
            NavigationLink {
                StatsView()
            } label: {
                Label("إحصائياتي", systemImage: "chart.bar.fill")
            }
            NavigationLink {
                CustomListsView()
            } label: {
                Label("القوائم المخصصة والمشتركة", systemImage: "list.star")
            }
            NavigationLink {
                WrappedView()
            } label: {
                Label("بطاقة السنة — Nexep Wrapped", systemImage: "party.popper.fill")
            }
        } header: {
            Text("إحصائيات وقوائم وبطاقة السنة")
        }
    }

    // MARK: - Tracking & notification options

    private var trackingOptionsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("عتبة احتساب الحلقة مشاهدة")
                    Spacer()
                    Text("\(store.watchThresholdPercent)%")
                        .font(.headline)
                        .foregroundColor(Color.accentColor)
                        .environment(\.layoutDirection, .leftToRight)
                }
                Slider(value: watchThresholdBinding, in: 50...100, step: 5)
                    .tint(Color.accentColor)
                Stepper(
                    "العتبة: \(store.watchThresholdPercent)%",
                    value: $store.watchThresholdPercent,
                    in: 50...100,
                    step: 5
                )
                Text("إذا وصلت مشاهدتك للحلقة في Stremio لهالنسبة أو أكثر، تنحسب مشاهدة في قائمتك.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 4)

            Picker("تذكير «نسيت أنمي؟» بعد", selection: $store.staleReminderDays) {
                Text("إيقاف").tag(0)
                Text("٧ أيام").tag(7)
                Text("١٤ يومًا").tag(14)
                Text("٣٠ يومًا").tag(30)
            }

            Picker("ساعة التنبيهات", selection: $store.notificationHour) {
                ForEach(0..<24, id: \.self) { hour in
                    Text(Self.hourText(hour)).tag(hour)
                }
            }

            Toggle(isOn: $store.trackedEpisodeNotificationsEnabled) {
                Label("إشعار عند تسجيل حلقة جديدة", systemImage: "bell.badge.fill")
            }
            .tint(Color.accentColor)

            Toggle(isOn: $store.spoilerShieldEnabled) {
                Label("درع الحرق", systemImage: "eye.slash.fill")
            }
            .tint(Color.accentColor)
            Text("يضبّب صور الحلقات غير المشاهدة ويخفي عناوينها ونبذاتها في قائمة الحلقات والرئيسية، والكشف بضغطة على كل حلقة. تعليقات Trakt اللي فيها حرق مخفية افتراضيًا دائمًا.")
                .font(.caption)
                .foregroundColor(.secondary)

            Toggle(isOn: $store.sequelAlertsEnabled) {
                Label("تنبيه موسم جديد / تتمات", systemImage: "sparkles.tv.fill")
            }
            .tint(Color.accentColor)
            Text("نفحص علاقات AniList (SEQUEL) للأعمال اللي أكملتها مرة باليوم تقريبًا، وننبّهك عند إعلان تتمة أو بدء عرضها أو اكتمال موسمها، بدون تكرار نفس التنبيه.")
                .font(.caption)
                .foregroundColor(.secondary)
            Button {
                Task { await store.checkSequels(force: true) }
            } label: {
                Label("افحص التتمات الآن", systemImage: "arrow.clockwise")
            }
            .disabled(!store.sequelAlertsEnabled)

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
                .tint(Color.accentColor)
            }
        } header: {
            Text("التتبع والتنبيهات")
        } footer: {
            Text("بننبّهك في الساعة اللي تختارها يوم نزول حلقة جديدة غالبًا (موعدها من TMDB أو Cinemeta إذا ما عندك مفتاح)، وبنذكّرك «نسيت أنمي؟» بعد المدة اللي تختارها، وبنذكّرك بتجديد توقيع SideStore في اليوم السادس. كلها تنبيهات محلية وتُعاد جدولتها مع كل مزامنة.")
        }
    }

    private var watchThresholdBinding: Binding<Double> {
        Binding(
            get: { Double(store.watchThresholdPercent) },
            set: { store.watchThresholdPercent = min(100, max(50, Int($0.rounded()))) }
        )
    }

    private static func hourText(_ hour: Int) -> String {
        String(format: "%02d:00", hour)
    }

    // MARK: - Backup

    private var backupSection: some View {
        Section {
            Toggle(isOn: $excludeNotesFromBackup) {
                Label("بدون ملاحظات", systemImage: "note.text.badge.minus")
            }
            .tint(Color.accentColor)

            if let backupURL {
                ShareLink(item: backupURL) {
                    Label("تصدير نسخة احتياطية", systemImage: "square.and.arrow.up")
                }
            } else {
                Button {
                    makeBackupFile()
                } label: {
                    Label("تجهيز نسخة احتياطية", systemImage: "doc.badge.plus")
                }
            }

            Button {
                showingRestoreImporter = true
            } label: {
                Label("استيراد / استرجاع نسخة احتياطية", systemImage: "square.and.arrow.down")
            }

            if let backupMessage {
                Text(backupMessage)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("النسخ الاحتياطي")
        } footer: {
            Text("النسخة تشمل قائمتك (حتى المخفية) وتقدمك وتقييمك وسجل مشاهدتك. «بدون ملاحظات» يستبعد ملاحظاتك الخاصة من الملف المُصدَّر. استرجاع نسخة كاملة يستبدل بياناتك الحالية، فصدّر نسخة من الحالي أولًا إذا كنت مترددًا.")
        }
    }

    /// Writes the current backup JSON to a temp file for ShareLink.
    private func makeBackupFile() {
        guard let data = store.backupData(includeNotes: !excludeNotesFromBackup) else {
            backupURL = nil
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Nexep-backup.json")
        do {
            try data.write(to: url, options: [.atomic])
            backupURL = url
        } catch {
            backupURL = nil
        }
    }

    private func handleRestorePick(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            guard let data = try? Data(contentsOf: url), !data.isEmpty else {
                backupMessage = "تعذّرت قراءة الملف المختار."
                return
            }
            pendingRestoreData = data
            showingRestoreConfirmation = true
        case .failure:
            backupMessage = "أُلغي اختيار الملف."
        }
    }

    private func performRestore() {
        guard let data = pendingRestoreData else { return }
        pendingRestoreData = nil
        backupMessage = store.restoreBackup(from: data)
            ?? "تم استرجاع النسخة الاحتياطية بنجاح."
        makeBackupFile()
    }

    // MARK: - Friends

    private var friendsSection: some View {
        Section {
            NavigationLink {
                FriendsView()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("الأصدقاء وتصدير القائمة")
                            .font(.subheadline.weight(.semibold))
                        Text("صدّر قائمتك لصديقك، أو استورد قائمته وقارنها مع قائمتك")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                } icon: {
                    Image(systemName: "person.2.fill")
                        .foregroundColor(Color.accentColor)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("المزيد")
        }
    }

    // MARK: - Advanced (keys, client ids, tokens)

    private var advancedSection: some View {
        Section {
            DisclosureGroup(isExpanded: $advancedExpanded) {
                advancedGoogleContent
                advancedTMDBContent
                advancedAniListContent
                advancedMALContent
            } label: {
                Label("متقدم: المفاتيح والتوكنات", systemImage: "key.fill")
                    .font(.subheadline.weight(.semibold))
            }
        } footer: {
            Text("ما تحتاج هالقسم عادة: Google Client ID ومفتاح TMDB وClient IDs وتوكنات AniList/MyAnimeList اليدوية محفوظة هنا بعيدًا عن الطريق. كلها تُحفظ على جهازك فقط (المفاتيح والتوكنات في Keychain).")
        }
    }

    @ViewBuilder
    private var advancedGoogleContent: some View {
        Text("Google")
            .font(.headline)
            .padding(.top, 8)
        TextField("Client ID الخاص بـ Google (iOS)", text: $store.googleClientId)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .environment(\.layoutDirection, .leftToRight)
        if store.hasGoogleClientId && !GoogleSignInService.isValidClientId(store.googleClientId) {
            Text("شكل Client ID غير صحيح: لازم ينتهي بـ .apps.googleusercontent.com ويكون لعميل OAuth من نوع iOS.")
                .font(.caption.bold())
                .foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text("أنشئ عميل OAuth من نوع iOS في Google Cloud Console بمعرّف حزمة com.ghazoul.animetracker والصق Client ID هنا، ثم سجّل دخولك من صفحة «الحساب». Client ID ليس سرًا ويُحفظ على جهازك، وتوكنات Google في Keychain. الخطوات الكاملة تحت زر تسجيل الدخول بـ Google.")
            .font(.caption)
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Link(destination: URL(string: "https://console.cloud.google.com/apis/credentials")!) {
            Label("افتح Google Cloud Console", systemImage: "arrow.up.left.square")
        }
    }

    @ViewBuilder
    private var advancedTMDBContent: some View {
        Text("TMDB")
            .font(.headline)
            .padding(.top, 8)
        SecureField("مفتاح TMDB أو Read Access Token", text: $tmdbKeyInput)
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
        Text("يقبل التطبيق نوعين: مفتاح API v3 القصير (يُرسل كـ api_key)، أو Read Access Token الطويل v4 (يُرسل كـ Authorization Bearer). الصق أي واحد منهما.")
            .font(.caption)
            .foregroundColor(.secondary)
    }

    @ViewBuilder
    private var advancedAniListContent: some View {
        Text("AniList")
            .font(.headline)
            .padding(.top, 8)
        if store.hasEmbeddedAniListClientId {
            Text("Client ID مدمج في التطبيق، ما تحتاج تدخله.")
                .font(.footnote)
                .foregroundColor(.secondary)
        } else {
            TextField("Client ID الخاص بـ AniList", text: $store.anilistClientId)
                .keyboardType(.numberPad)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .environment(\.layoutDirection, .leftToRight)
        }
        SecureField("Access Token الخاص بـ AniList (اختياري)", text: $anilistTokenInput)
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

    @ViewBuilder
    private var advancedMALContent: some View {
        Text("MyAnimeList")
            .font(.headline)
            .padding(.top, 8)
        if store.hasEmbeddedMALClientId {
            Text("Client ID مدمج في التطبيق، ما تحتاج تدخله.")
                .font(.footnote)
                .foregroundColor(.secondary)
        } else {
            TextField("Client ID الخاص بـ MyAnimeList", text: $store.malClientId)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .environment(\.layoutDirection, .leftToRight)
        }
        SecureField("Access Token الخاص بـ MyAnimeList (اختياري)", text: $malTokenInput)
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

    // MARK: - Appearance

    /// Home sections the user can show/hide (Nexep 2.7), in the
    /// same order they appear on Home.
    private static let homeSectionOptions: [(id: String, title: String)] = [
        ("continue", "أكمل المشاهدة"),
        ("trending", "رائج هالموسم")
    ]

    private var accentColorBinding: Binding<Color> {
        Binding(
            get: { Color(hex: store.accentColorHex) ?? Color.accentColor },
            set: { store.accentColorHex = $0.hexString }
        )
    }

    private var appearanceSection: some View {
        Section {
            Picker("المظهر", selection: $store.appearanceMode) {
                Text("حسب النظام").tag("system")
                Text("فاتح").tag("light")
                Text("داكن").tag("dark")
            }
            Picker("اتجاه الواجهة", selection: $store.interfaceDirection) {
                Text("عربي (يمين لليسار)").tag("rtl")
                Text("يسار لليمين").tag("ltr")
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("لون التطبيق")
                    .font(.subheadline.weight(.semibold))
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 44), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(AccentTheme.presets) { preset in
                        Button {
                            store.accentColorHex = preset.hex
                        } label: {
                            Circle()
                                .fill(preset.color)
                                .frame(width: 40, height: 40)
                                .overlay(
                                    Circle().stroke(
                                        store.accentColorHex.uppercased() == preset.hex
                                            ? Color.primary : Color.clear,
                                        lineWidth: 3)
                                )
                                .overlay(
                                    Image(systemName: "checkmark")
                                        .font(.caption.bold())
                                        .foregroundColor(.white)
                                        .opacity(
                                            store.accentColorHex.uppercased() == preset.hex
                                                ? 1 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("لون \(preset.name)")
                    }
                }
                ColorPicker("لون مخصص", selection: accentColorBinding, supportsOpacity: false)
                HStack(spacing: 10) {
                    Text("معاينة")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Label("زر", systemImage: "play.fill")
                        .font(.footnote.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(hex: store.accentColorHex) ?? Color.accentColor)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                    ProgressView(value: 0.65)
                        .tint(Color(hex: store.accentColorHex) ?? Color.accentColor)
                        .frame(width: 90)
                    Spacer()
                    Button("إعادة للبنفسجي") {
                        store.accentColorHex = AccentTheme.defaultHex
                    }
                    .font(.footnote)
                }
            }
            .padding(.vertical, 4)

            Picker("لغة أسماء الأنمي", selection: $store.titleLanguage) {
                Text("إنجليزي").tag("english")
                Text("عربي إن توفر").tag("arabic")
                Text("الأصلي").tag("original")
            }
            Text("الإنجليزي هو الافتراضي، فما تظهر الأسماء بالياباني. البحث في قائمتك يشتغل بكل الصيغ دائمًا.")
                .font(.caption)
                .foregroundColor(.secondary)

            Picker("منطقة منصات العرض", selection: $store.watchRegion) {
                Text("السعودية").tag("SA")
                Text("الإمارات").tag("AE")
                Text("الكويت").tag("KW")
                Text("قطر").tag("QA")
                Text("مصر").tag("EG")
                Text("أمريكا").tag("US")
                Text("بريطانيا").tag("GB")
                Text("اليابان").tag("JP")
            }
            Text("تُستخدم في قسم «وين تشاهده» بصفحة الأنمي لعرض منصات البث والشراء المتوفرة في منطقتك.")
                .font(.caption)
                .foregroundColor(.secondary)

            DisclosureGroup("أقسام الرئيسية") {
                ForEach(Array(Self.homeSectionOptions.enumerated()), id: \.offset) { pair in
                    Toggle(pair.element.title, isOn: Binding(
                        get: { store.isHomeSectionVisible(pair.element.id) },
                        set: { store.setHomeSection(pair.element.id, visible: $0) }
                    ))
                    .tint(Color.accentColor)
                }
            }
            if let recovery = store.dataRecoveryMessage {
                Label(recovery, systemImage: "externaldrive.badge.checkmark")
                    .font(.footnote)
                    .foregroundColor(.orange)
            }
        } header: {
            Text("المظهر")
        }
    }

    // MARK: - Unmatched Stremio items

    private var unmatchedSection: some View {
        Section {
            if store.unmatchedItems.isEmpty {
                Text("ما فيه عناصر لم تُطابق. أي عنصر من Stremio ما نقدر نطابقه بيظهر هنا مع السبب بدل ما يختفي بصمت.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                ForEach(store.unmatchedItems) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.name)
                            .font(.subheadline.weight(.semibold))
                        Text("\(item.type == "movie" ? "فيلم" : "مسلسل") • \(item.reason)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        HStack {
                            Button("إضافة يدوية كأنمي") {
                                store.addUnmatchedManually(item)
                            }
                            .font(.footnote)
                            Spacer()
                            Button("تجاهل", role: .destructive) {
                                store.dismissUnmatched(item)
                            }
                            .font(.footnote)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            Text("عناصر لم تُطابق من Stremio")
        } footer: {
            Text("الإضافة اليدوية تنشئ العنصر في قائمتك بتقدمه الحالي، وبعدها تقدر تصحح مطابقته من صفحة الأنمي. التجاهل يخفيه نهائيًا.")
        }
    }

    // MARK: - Sync diagnostics (2.6)

    private var syncDiagnosticsSection: some View {
        Section {
            if store.syncDiagnostics.isEmpty {
                Text("بعد أول مزامنة Stremio بيظهر هنا وش صار مع كل عنصر وليش، بلغة بسيطة.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                Button {
                    UIPasteboard.general.string = store.syncDiagnostics
                        .map { "\($0.title): \($0.message)" }
                        .joined(separator: "\n")
                } label: {
                    Label("نسخ سجل التشخيص", systemImage: "doc.on.doc")
                }
                ForEach(store.syncDiagnostics) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.title)
                            .font(.subheadline.weight(.semibold))
                        Text(entry.message)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text("سجل تشخيص المزامنة")
        } footer: {
            Text("آخر مزامنة فقط. السجل ما فيه مفاتيح ولا توكنات، وتقدر تنسخه وترسله لو حلقة ما انحسبت.")
        }
    }

    // MARK: - Background refresh

    private var backgroundSection: some View {
        Section {
            if let lastBackgroundRefreshDate = store.lastBackgroundRefreshDate {
                Label("آخر تحديث بالخلفية: \(Self.dateFormatter.string(from: lastBackgroundRefreshDate))",
                      systemImage: "moon.zzz.fill")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                Label("لسى ما اشتغل التحديث بالخلفية", systemImage: "moon.zzz")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            if let lastSyncDate = store.lastSyncDate {
                Text("آخر مزامنة Stremio: \(Self.dateFormatter.string(from: lastSyncDate))")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label("فتح إعدادات Nexep في iOS", systemImage: "gearshape")
            }
        } header: {
            Text("التحديث بالخلفية")
        } footer: {
            Text("Nexep يطلب من iOS يصحّيه بالخلفية كل فترة عشان يزامن Stremio ويحدّث مواعيد الحلقات والتنبيهات بدون ما تفتحه. بصراحة: iOS هو اللي يقرر التوقيت فعليًا حسب استخدامك والبطارية، فممكن يتأخر. تأكد من تفعيل «تحديث التطبيقات في الخلفية» لـ Nexep من إعدادات iOS، وأي فتح للتطبيق يزامن فورًا.")
        }
    }

    // MARK: - Signing (7-day limit)

    private var signingSection: some View {
        Section {
            Text("إذا ثبّت Nexep عبر SideStore بحساب Apple مجاني، التوقيع ينتهي بعد 7 أيام ولازم يتجدد، وإلا يوقف التطبيق عن الفتح. هذا حد من Apple، مو من التطبيق.")
                .font(.footnote)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                signingStep("فعّل التجديد التلقائي في SideStore من إعداداته (Background Refresh)، وخلك على نفس شبكة Wi-Fi مع كمبيوتر فيه AltServer شغال، أو استخدم VPN الخاص بـ SideStore حسب طريقتك.")
                signingStep("افتح SideStore مرة كل كم يوم وهو متصل، عشان يجدد قبل الانتهاء.")
                signingStep("فعّل تنبيهات Nexep: بنذكّرك في اليوم السادس إذا ما فتحت التطبيق، قبل ما ينتهي التوقيع بيوم.")
            }
        } header: {
            Text("توقيع SideStore (7 أيام)")
        }
    }

    private func signingStep(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle")
                .foregroundColor(Color.accentColor)
            Text(text)
                .font(.footnote)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section("حول التطبيق") {
            HStack {
                Text("Nexep")
                Spacer()
                Text("الإصدار 3.2")
                    .foregroundColor(.secondary)
            }
            Text("قائمتك ومفاتيحك محفوظة على جهازك فقط.")
                .font(.footnote)
                .foregroundColor(.secondary)
            Text("جديد 3.2: تسجيل دخول بـ Google (بديل عملي عن Apple الذي قد يرفضه توقيع SideStore المجاني؛ يحتاج Client ID تنشئه مرة وحدة في Google Cloud Console)، وصفحة ملف شخصي غنية ببانر وأزرار مشاركة وإعدادات دائرية وصورة متداخلة وزر تعديل وبطاقات إحصائيات وبطاقة ملخص شهري وشارات إنجازات سداسية ومفضلة، وتبويب ملف شخصي واضح بدل قائمة More السادة، وقسم «المزيد» مصمم بروابط للإحصائيات وبطاقة السنة والقوائم والأصدقاء والأخبار والإعدادات. كل الأرقام من سجل مشاهدتك الحقيقي، ولا متابعين ولا أتابعهم.")
                .font(.footnote)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("جديد 3.0: صفحة حلقة كاملة بصورة كبيرة وتقييمات وترجمة نبذة وزر تعليقات عائم، زر مفضلة قصير بنفس ارتفاع زر الحالة، أسماء إنجليزية تصلح العناوين العربية/اليابانية، ومعلومات عمل تتحقق من الهوية وترفض مطابقة عمل آخر (مثل OVA قديم) بدل عرض معلومة خاطئة.")
            Text("جديد 2.9: بطاقات حلقات بصور وعناوين كل حلقة وصفحة تفاصيل للحلقة، تعليقات Trakt، ماذا أشاهد الليلة؟، درع حرق، ما فاتني، تنبيه تتمات، قوائم مخصصة مشتركة، وبطاقة السنة Wrapped. الويدجت وLive Activity غير مفعّلين عمدًا لأن ربطهما يخاطر بتثبيت SideStore المجاني؛ بديلهما إشعار غني بزر تشغيل في Stremio وطبقة بيانات ويدجت جاهزة.")
                .font(.footnote)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
