import SwiftUI
import UIKit

// MARK: - Stremio deep links (Anitr 2.5)
//
// Link format is documented officially in the Stremio addon SDK
// (docs/deep-links.md):
//   - Detail / episode: stremio:///detail/{type}/{id}/{videoId}
//       e.g. stremio:///detail/series/tt0108778/tt0108778:1:1
//            stremio:///detail/movie/tt0066921/tt0066921
//   - Search:           stremio:///search?search={query}

/// Builds `stremio:///` deep links (and the matching web fallback)
/// for a library entry, pointing at the next unwatched episode when
/// there is one.
enum StremioDeepLink {

    // MARK: Public API

    /// Deep link into the Stremio app for `entry`: the next episode
    /// when one remains, the detail page when finished, or a title
    /// search when the entry has no usable Stremio identifier.
    static func url(for entry: AnimeEntry) -> URL {
        switch destination(for: entry) {
        case let .detail(type, id, videoId):
            var path = "stremio:///detail/\(type)/\(encodedPathComponent(id))"
            if let videoId {
                path += "/\(encodedPathComponent(videoId))"
            }
            return URL(string: path) ?? searchURL(query: searchQuery(for: entry))
        case let .search(query):
            return searchURL(query: query)
        }
    }

    /// Web fallback for `entry` (detail page, or web search when the
    /// entry has no usable Stremio identifier).
    static func webURL(for entry: AnimeEntry) -> URL {
        let string: String
        switch destination(for: entry) {
        case let .detail(type, id, _):
            string = "https://web.stremio.com/#/detail/\(type)/\(encodedPathComponent(id))"
        case let .search(query):
            string = "https://web.stremio.com/#/search?search=\(encodedQueryValue(query))"
        }
        // The strings above are built from percent-encoded parts, so
        // this only fails if the literal base itself is malformed.
        return URL(string: string) ?? URL(string: "https://web.stremio.com/")!
    }

    /// Maps an absolute (series-wide) episode number to its
    /// season/episode pair using the cumulative episode counts in
    /// `seasons`.
    ///
    /// - No usable seasons: season 1, episode = the absolute number.
    /// - Absolute number beyond the known seasons: the last season,
    ///   with the overflow added to its episode count (e.g. seasons
    ///   of 12 + 12 and absolute 25 → season 2, episode 13).
    /// - Season 0 (specials) and empty seasons are ignored, matching
    ///   how `AnimeEntry.seasons` is stored.
    static func seasonEpisode(
        forAbsolute absoluteEpisode: Int,
        in seasons: [SeasonInfo]?
    ) -> (season: Int, episode: Int) {
        let absolute = max(1, absoluteEpisode)
        let usable = (seasons ?? [])
            .filter { $0.seasonNumber > 0 && $0.episodeCount > 0 }
            .sorted { $0.seasonNumber < $1.seasonNumber }
        guard let last = usable.last else {
            return (season: 1, episode: absolute)
        }
        var remaining = absolute
        for season in usable {
            if remaining <= season.episodeCount {
                return (season: season.seasonNumber, episode: remaining)
            }
            remaining -= season.episodeCount
        }
        return (season: last.seasonNumber, episode: last.episodeCount + remaining)
    }

    // MARK: Destination resolution

    private enum Destination {
        case detail(type: String, id: String, videoId: String?)
        case search(query: String)
    }

    private static func destination(for entry: AnimeEntry) -> Destination {
        let type = entry.mediaKind == "movie" ? "movie" : "series"
        guard let id = resolvedId(for: entry) else {
            return .search(query: searchQuery(for: entry))
        }
        return .detail(type: type, id: id, videoId: videoId(for: entry, type: type, id: id))
    }

    /// `imdbId` when it looks like an IMDb id (`tt…`), otherwise a
    /// non-empty, non-temporary `stremioId`, otherwise the
    /// AniList/MAL provider id (`anilist:123` / `mal:123`, which
    /// Stremio anime addons resolve), otherwise nil (search).
    /// Anitr 2.8: entries imported from AniList/MAL or added from
    /// Discover often have no IMDb/Stremio id, and used to fall
    /// back to title search even though a usable id existed.
    static func resolvedId(for entry: AnimeEntry) -> String? {
        if let imdbId = trimmed(entry.imdbId), imdbId.hasPrefix("tt") {
            return imdbId
        }
        if let stremioId = trimmed(entry.stremioId),
           !stremioId.lowercased().hasPrefix("temp") {
            return stremioId
        }
        if let anilistId = entry.anilistId {
            return "anilist:\(anilistId)"
        }
        if let malId = entry.malId {
            return "mal:\(malId)"
        }
        return nil
    }

    /// Deep link using an id resolved/enriched by the store
    /// (e.g. IMDb id fetched from TMDB just before opening).
    static func url(for entry: AnimeEntry, resolvedId: String) -> URL {
        let type = entry.mediaKind == "movie" ? "movie" : "series"
        var path = "stremio:///detail/\(type)/\(encodedPathComponent(resolvedId))"
        if let video = videoId(for: entry, type: type, id: resolvedId) {
            path += "/\(encodedPathComponent(video))"
        }
        return URL(string: path) ?? searchURL(query: searchQuery(for: entry))
    }

    /// Deep link to one specific episode (Anitr 2.9 episode
    /// cards). IMDb ids use season:episode (season 0 = specials);
    /// provider ids (anilist:/mal:/kitsu:) use absolute numbering,
    /// so a special without an absolute number opens the detail
    /// page instead of guessing.
    static func url(
        for entry: AnimeEntry,
        season: Int,
        episodeInSeason: Int,
        absolute: Int?,
        resolvedId: String
    ) -> URL {
        let type = entry.mediaKind == "movie" ? "movie" : "series"
        var path = "stremio:///detail/\(type)/\(encodedPathComponent(resolvedId))"
        if type == "movie" {
            path += "/\(encodedPathComponent(resolvedId))"
        } else if resolvedId.hasPrefix("tt") {
            let video = "\(resolvedId):\(season):\(episodeInSeason)"
            path += "/\(encodedPathComponent(video))"
        } else if let absolute, absolute > 0 {
            let video = "\(resolvedId):\(absolute)"
            path += "/\(encodedPathComponent(video))"
        }
        return URL(string: path) ?? searchURL(query: searchQuery(for: entry))
    }

    /// Video id of the next unwatched episode, or nil when the entry
    /// is finished (detail page only).
    private static func videoId(for entry: AnimeEntry, type: String, id: String) -> String? {
        guard !entry.isFinished,
              let next = entry.nextEpisodeToWatch, next > 0 else {
            return nil
        }
        if type == "movie" {
            return id
        }
        if id.hasPrefix("tt") {
            let pair = seasonEpisode(forAbsolute: next, in: entry.seasons)
            return "\(id):\(pair.season):\(pair.episode)"
        }
        // Provider ids (kitsu:1234, mal:1234, anilist:1234, …) use
        // absolute episode numbering.
        return "\(id):\(next)"
    }

    private static func searchQuery(for entry: AnimeEntry) -> String {
        trimmed(entry.englishTitle)
            ?? trimmed(entry.originalTitle)
            ?? trimmed(entry.title)
            ?? ""
    }

    private static func searchURL(query: String) -> URL {
        let string = "stremio:///search?search=\(encodedQueryValue(query))"
        return URL(string: string) ?? URL(string: "stremio:///search")!
    }

    // MARK: Encoding helpers

    private static func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    /// Percent-encodes a path component, keeping the `:` separators
    /// that Stremio ids/video ids rely on.
    private static func encodedPathComponent(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~:")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Percent-encodes a query value (`&`, `=`, `+`, spaces, …).
    private static func encodedQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - Play button

/// «شغّل في Stremio» button: opens the entry (at its next episode)
/// in the Stremio app, falling back to an alert with a web option
/// when the app cannot be opened.
struct StremioPlayButton: View {
    let entry: AnimeEntry
    var compact: Bool = false

    @EnvironmentObject private var store: Store
    @State private var showOpenFailure = false
    @State private var showSearchFallback = false
    @State private var resolving = false

    var body: some View {
        Button(action: openInStremio) {
            label
        }
        .buttonStyle(.plain)
        .accessibilityLabel("شغّل في Stremio")
        .accessibilityHint("يفتح هذا العمل في تطبيق Stremio")
        .alert("بنفتح البحث في Stremio", isPresented: $showSearchFallback) {
            Button("افتح البحث") {
                UIApplication.shared.open(StremioDeepLink.url(for: entry))
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("ما لقينا معرّفًا لهذا العمل (IMDb أو AniList أو MyAnimeList) نفتح به صفحته مباشرة، فبنبحث عنه باسمه في Stremio. صحّح مطابقته من صفحة الأنمي وبيفتح مباشرة بعدها.")
        }
        .alert("تعذّر فتح Stremio", isPresented: $showOpenFailure) {
            Button("فتح نسخة الويب") {
                UIApplication.shared.open(StremioDeepLink.webURL(for: entry))
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("يبدو أن تطبيق Stremio غير مثبت على هذا الجهاز، أو تعذّر فتح الرابط. يمكنك المتابعة من نسخة الويب.")
        }
    }

    @ViewBuilder
    private var label: some View {
        if compact {
            HStack(spacing: 5) {
                Image(systemName: "play.fill")
                    .font(.caption2.weight(.bold))
                Text("شغّل في Stremio")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.accentColor, in: Capsule())
        } else {
            HStack(spacing: 8) {
                Image(systemName: "play.fill")
                Text("شغّل في Stremio")
                    .fontWeight(.semibold)
            }
            .font(.headline)
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func openInStremio() {
        guard !resolving else { return }
        resolving = true
        Task { @MainActor in
            // Enrich the IMDb id from TMDB when needed so the
            // episode opens directly instead of title search.
            let resolved = await store.resolveStremioId(for: entry)
            resolving = false
            guard let resolved else {
                showSearchFallback = true
                return
            }
            let url = StremioDeepLink.url(for: entry, resolvedId: resolved)
            UIApplication.shared.open(url, options: [:]) { success in
                guard !success else { return }
                DispatchQueue.main.async {
                    showOpenFailure = true
                }
            }
        }
    }
}

/// Compact «شغّل» button for one episode card (Anitr 2.9): opens
/// exactly that episode in Stremio, with the same id enrichment
/// and search/web fallbacks as `StremioPlayButton`.
struct StremioEpisodePlayButton: View {
    let entry: AnimeEntry
    let season: Int
    let episodeInSeason: Int
    let absolute: Int?

    @EnvironmentObject private var store: Store
    @State private var showOpenFailure = false
    @State private var showSearchFallback = false
    @State private var resolving = false

    var body: some View {
        Button(action: openInStremio) {
            HStack(spacing: 5) {
                Image(systemName: "play.fill")
                    .font(.caption2.weight(.bold))
                Text("شغّل في Stremio")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.accentColor, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("شغّل الحلقة \(episodeInSeason) من الموسم \(season) في Stremio")
        .alert("بنفتح البحث في Stremio", isPresented: $showSearchFallback) {
            Button("افتح البحث") {
                UIApplication.shared.open(StremioDeepLink.url(for: entry))
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("ما لقينا معرّفًا لهذا العمل نفتح به الحلقة مباشرة، فبنبحث عنه باسمه في Stremio.")
        }
        .alert("تعذّر فتح Stremio", isPresented: $showOpenFailure) {
            Button("فتح نسخة الويب") {
                UIApplication.shared.open(StremioDeepLink.webURL(for: entry))
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("يبدو أن تطبيق Stremio غير مثبت على هذا الجهاز، أو تعذّر فتح الرابط.")
        }
    }

    private func openInStremio() {
        guard !resolving else { return }
        resolving = true
        Task { @MainActor in
            let resolved = await store.resolveStremioId(for: entry)
            resolving = false
            guard let resolved else {
                showSearchFallback = true
                return
            }
            let url = StremioDeepLink.url(
                for: entry,
                season: season,
                episodeInSeason: episodeInSeason,
                absolute: absolute,
                resolvedId: resolved)
            UIApplication.shared.open(url, options: [:]) { success in
                guard !success else { return }
                DispatchQueue.main.async {
                    showOpenFailure = true
                }
            }
        }
    }
}
