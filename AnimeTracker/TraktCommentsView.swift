import SwiftUI

// MARK: - Trakt comments UI (Anitr 2.9)
//
// Section on the entry page (work comments) and a sheet from an
// episode card (episode comments). Spoiler comments are hidden
// by default behind a reveal tap, respecting the spoiler shield.
// Posting/liking need a linked Trakt account; reading needs only
// the user's Trakt Client ID (Settings).

struct TraktCommentsSection: View {
    let entry: AnimeEntry

    var body: some View {
        Section {
            TraktCommentsView(entry: entry, season: nil, episode: nil, embedded: true)
        } header: {
            Label("تعليقات Trakt", systemImage: "text.bubble.fill")
        }
    }
}

struct TraktCommentsView: View {
    let entry: AnimeEntry
    var season: Int?
    var episode: Int?
    var embedded: Bool = false

    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    @State private var comments: [TraktComment] = []
    @State private var sort: TraktCommentSort = .newest
    @State private var loading = false
    @State private var loaded = false
    @State private var message: String?
    @State private var revealedIds: Set<Int> = []
    @State private var likedIds: Set<Int> = []
    @State private var draft = ""
    @State private var draftSpoiler = false
    @State private var showingPostConfirmation = false
    @State private var posting = false

    private var draftWordCount: Int {
        draft.split(whereSeparator: { $0.isWhitespace }).count
    }

    var body: some View {
        Group {
            if embedded {
                content
            } else {
                NavigationStack {
                    Form {
                        Section {
                            content
                        } header: {
                            Text(episodeTitle)
                        }
                    }
                    .navigationTitle("تعليقات الحلقة")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("إغلاق") { dismiss() }
                        }
                    }
                }
            }
        }
        .task { await load() }
        .confirmationDialog(
            "نشر التعليق على Trakt؟",
            isPresented: $showingPostConfirmation,
            titleVisibility: .visible
        ) {
            Button("انشر") {
                Task { await post() }
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("بيننشر علنًا بحسابك في Trakt\(draftSpoiler ? " مع وسم حرق" : ""). Trakt يشترط التعليق بالإنجليزية وبـ٥ كلمات على الأقل.")
        }
    }

    private var episodeTitle: String {
        if let season, let episode {
            return "\(entry.title) — S\(season) E\(episode)"
        }
        return entry.title
    }

    @ViewBuilder
    private var content: some View {
        if !store.hasTraktClientId {
            VStack(alignment: .leading, spacing: 8) {
                Label("تعليقات Trakt غير مفعّلة", systemImage: "text.bubble")
                    .font(.subheadline.weight(.semibold))
                Text("أضف Trakt Client ID من الإعدادات (قسم Trakt) عشان تظهر تعليقات المجتمع هنا، وسجّل دخولك إذا تبي تعلّق وتعجب. خطوات إنشاء تطبيق Trakt API موجودة في الإعدادات.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        } else {
            Picker("الترتيب", selection: $sort) {
                ForEach(TraktCommentSort.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: sort) { _ in
                Task { await load(force: false) }
            }

            if loading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("نجيب تعليقات Trakt…")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            } else if let message {
                VStack(alignment: .leading, spacing: 8) {
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        Task { await load(force: true) }
                    } label: {
                        Label("حاول مرة أخرى", systemImage: "arrow.clockwise")
                            .font(.footnote.bold())
                    }
                }
            } else if loaded && comments.isEmpty {
                Text("ما فيه تعليقات على Trakt للحين. كن أول من يعلّق!")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            ForEach(comments) { comment in
                commentRow(comment)
            }

            if store.traktConnected {
                composer
            } else {
                Text("سجّل دخول Trakt من الإعدادات عشان تعلّق وتعجب. القراءة متاحة بدون تسجيل دخول.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("التعليقات من مجتمع Trakt وبالإنجليزية غالبًا. تعليقات الحرق مخفية افتراضيًا وتظهر بضغطة.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func commentRow(_ comment: TraktComment) -> some View {
        let hidden = comment.spoiler && !revealedIds.contains(comment.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(comment.authorName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if comment.review {
                    badge("مراجعة", color: .purple)
                }
                if comment.spoiler {
                    badge("حرق", color: .red)
                }
                Spacer()
                if let date = comment.createdDate {
                    Text(Self.dateFormatter.string(from: date))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            if hidden {
                Button {
                    revealedIds.insert(comment.id)
                } label: {
                    Label("تعليق فيه حرق — اضغط للكشف", systemImage: "eye.slash.fill")
                        .font(.footnote.bold())
                        .foregroundColor(.red)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.red.opacity(0.10))
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)
            } else {
                Text(comment.maskedText)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.layoutDirection, .leftToRight)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 16) {
                Button {
                    Task { await toggleLike(comment) }
                } label: {
                    Label(
                        "\(comment.likes + (likedIds.contains(comment.id) ? 1 : 0))",
                        systemImage: likedIds.contains(comment.id)
                            ? "heart.fill" : "heart")
                        .font(.caption.bold())
                        .foregroundColor(
                            likedIds.contains(comment.id) ? .pink : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(!store.traktConnected)
                if comment.replies > 0 {
                    Label("\(comment.replies) رد", systemImage: "arrowshape.turn.up.left")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
        }
        .padding(.vertical, 6)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.16))
            .foregroundColor(color)
            .clipShape(Capsule())
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("علّق على Trakt")
                .font(.subheadline.weight(.semibold))
            TextEditor(text: $draft)
                .frame(minHeight: 76)
                .environment(\.layoutDirection, .leftToRight)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1))
            Toggle(isOn: $draftSpoiler) {
                Label("فيه حرق (spoiler)", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
            }
            .tint(.red)
            Text("Trakt يشترط: بالإنجليزية، ٥ كلمات على الأقل (\(draftWordCount)/٥)، ووسم الحرق بصدق. ٢٠٠ كلمة فأكثر تنحسب مراجعة.")
                .font(.caption)
                .foregroundColor(draftWordCount >= 5 ? .secondary : .orange)
            Button {
                showingPostConfirmation = true
            } label: {
                if posting {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                } else {
                    Label("انشر التعليق", systemImage: "paperplane.fill")
                        .font(.footnote.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.accentColor)
            .disabled(posting || draftWordCount < 5)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Actions

    private func makeService() async -> TraktService {
        let token = store.traktConnected ? await store.freshTraktToken() : nil
        return TraktService(clientId: store.traktClientId, accessToken: token)
    }

    private func load(force: Bool = false) async {
        guard store.hasTraktClientId, !loading else { return }
        loading = true
        message = nil
        let service = await makeService()
        do {
            comments = try await service.comments(
                for: entry, sort: sort,
                season: season, episode: episode,
                forceRefresh: force)
            loaded = true
        } catch {
            message = (error as? LocalizedError)?.errorDescription
                ?? "تعذّر جلب تعليقات Trakt."
            loaded = true
        }
        loading = false
    }

    private func post() async {
        guard !posting else { return }
        posting = true
        let service = await makeService()
        do {
            let created = try await service.postComment(
                for: entry,
                text: draft.trimmingCharacters(in: .whitespacesAndNewlines),
                spoiler: draftSpoiler,
                season: season,
                episode: episode)
            draft = ""
            draftSpoiler = false
            revealedIds.insert(created.id)
            await load(force: true)
            if !comments.contains(where: { $0.id == created.id }) {
                comments.insert(created, at: 0)
            }
        } catch {
            message = (error as? LocalizedError)?.errorDescription
                ?? "تعذّر نشر التعليق."
        }
        posting = false
    }

    private func toggleLike(_ comment: TraktComment) async {
        let liked = !likedIds.contains(comment.id)
        if liked {
            likedIds.insert(comment.id)
        } else {
            likedIds.remove(comment.id)
        }
        let service = await makeService()
        do {
            try await service.setLiked(commentId: comment.id, liked: liked)
        } catch {
            if liked {
                likedIds.remove(comment.id)
            } else {
                likedIds.insert(comment.id)
            }
            message = (error as? LocalizedError)?.errorDescription
                ?? "تعذّر الإعجاب بالتعليق."
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar_SA")
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}
