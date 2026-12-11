import Foundation

// MARK: - Episode catalog (Anitr 2.9)
//
// Every episode is its own card now, not a number in a grid. This
// service builds the per-episode data (still image, title, air
// date, runtime, overview) from TMDB season details and/or
// Cinemeta videos, cached in MetadataCache, and falls back to a
// synthetic catalog derived from the known season map so the UI
// always has one card per episode even offline / without keys.
//
// Numbering: `absolute` is the series-wide number used by progress
// (`watchedEpisodeNumbers`); `episodeInSeason` is the number
// inside its season. Season 0 specials have `absolute == nil`:
// they stay outside absolute progress exactly as before (2.7), so
// sync/mapping never shifts because of them.

struct EpisodeInfo: Codable, Identifiable, Equatable {
    var season: Int
    var episodeInSeason: Int
    /// Series-wide number; nil for season-0 specials.
    var absolute: Int?
    var title: String? = nil
    var overview: String? = nil
    var airDate: Date? = nil
    var runtimeMinutes: Int? = nil
    /// Full still/thumbnail URL string when known.
    var stillURLString: String? = nil
    var tmdbEpisodeId: Int? = nil
    /// TMDB episode rating when reported (never invented).
    var tmdbRating: Double? = nil
    var tmdbVoteCount: Int? = nil
    /// "TMDB" / "Cinemeta" / "TMDB + Cinemeta" / nil (synthetic).
    var source: String? = nil

    var id: String { "\(season)-\(episodeInSeason)" }
    var isSpecial: Bool { season == 0 }
    var seasonEpisodeLabel: String { "S\(season) E\(episodeInSeason)" }

    var stillURL: URL? {
        guard let stillURLString, !stillURLString.isEmpty else { return nil }
        return URL(string: stillURLString)
    }
}

struct EpisodeCatalog: Codable, Equatable {
    var episodes: [EpisodeInfo]
    /// Season poster URL strings keyed by season number (2.9).
    var seasonPosterURLs: [String: String]? = nil
    /// Human-readable source note for the UI, e.g. "TMDB + Cinemeta".
    var sourceNote: String? = nil

    var seasons: [Int] {
        Array(Set(episodes.map(\.season))).sorted()
    }

    func episodes(inSeason season: Int) -> [EpisodeInfo] {
        episodes
            .filter { $0.season == season }
            .sorted { $0.episodeInSeason < $1.episodeInSeason }
    }
}

struct EpisodeCatalogService {
    private let tmdbService = TMDBService()
    private let stremioService = StremioService()

    /// Loads (and caches for 3 days) the episode catalog for an
    /// entry. Never throws: any failure degrades to the synthetic
    /// catalog so episode cards always render.
    func load(for entry: AnimeEntry, tmdbApiKey: String) async -> EpisodeCatalog {
        if entry.isMovie {
            return EpisodeCatalog(episodes: [], sourceNote: nil)
        }
        let cacheKey = Self.cacheKey(for: entry)
        if let cached = await MetadataCache.shared.data(forKey: cacheKey),
           !cached.isEmpty,
           let decoded = try? JSONDecoder().decode(EpisodeCatalog.self, from: cached),
           !decoded.episodes.isEmpty {
            return decoded
        }

        var byKey: [String: EpisodeInfo] = [:]
        var seasonPosters: [String: String] = [:]
        for season in seasonMap {
            if let poster = season.posterPath, !poster.isEmpty {
                let path = poster.hasPrefix("/") ? poster : "/" + poster
                seasonPosters[String(season.seasonNumber)] =
                    "https://image.tmdb.org/t/p/w342" + path
            }
        }
        var sources: [String] = []

        // Season map (offsets for absolute numbering). Prefer the
        // stored map; refresh from TMDB details when missing.
        var seasonMap = (entry.seasons ?? [])
            .filter { $0.seasonNumber > 0 && $0.episodeCount > 0 }
            .sorted { $0.seasonNumber < $1.seasonNumber }
        let key = tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if seasonMap.isEmpty, !key.isEmpty, let tmdbId = entry.tmdbId,
           let details = try? await tmdbService.details(apiKey: key, id: tmdbId) {
            seasonMap = details.seasonInfos
        }
        let offsets = Self.seasonOffsets(seasonMap)

        // 1) TMDB season details: stills, titles, dates, runtimes.
        if !key.isEmpty, let tmdbId = entry.tmdbId {
            var seasonNumbers = seasonMap.map(\.seasonNumber)
            if let specials = entry.specialsEpisodeCount, specials > 0 {
                seasonNumbers.append(0)
            }
            if seasonNumbers.isEmpty {
                seasonNumbers = [1]
            }
            var gotTMDB = false
            for season in seasonNumbers {
                guard let details = try? await tmdbService.seasonDetails(
                    apiKey: key, id: tmdbId, season: season)
                else { continue }
                if let poster = details.posterPath, !poster.isEmpty {
                    let path = poster.hasPrefix("/") ? poster : "/" + poster
                    seasonPosters[String(season)] =
                        "https://image.tmdb.org/t/p/w342" + path
                }
                for episode in details.episodes ?? [] {
                    let number = episode.episodeNumber ?? 0
                    guard number > 0 else { continue }
                    let absolute = season > 0
                        ? (offsets[season] ?? 0) + number
                        : nil
                    let info = EpisodeInfo(
                        season: season,
                        episodeInSeason: number,
                        absolute: absolute,
                        title: Self.clean(episode.name),
                        overview: Self.clean(episode.overview),
                        airDate: episode.airDateValue,
                        runtimeMinutes: episode.runtime,
                        stillURLString: episode.stillURL?.absoluteString,
                        tmdbEpisodeId: episode.id,
                        tmdbRating: episode.voteAverage,
                        tmdbVoteCount: episode.voteCount,
                        source: "TMDB")
                    byKey[info.id] = info
                    gotTMDB = true
                }
            }
            if gotTMDB { sources.append("TMDB") }
        }

        // 2) Cinemeta videos: thumbnails/titles/dates, filling gaps
        //    TMDB left (and the only source without a TMDB key).
        if let imdbId = entry.imdbId, imdbId.hasPrefix("tt"),
           let meta = try? await stremioService.fetchCinemeta(imdbId: imdbId) {
            var gotCinemeta = false
            for video in meta.videos ?? [] {
                let season = video.season ?? 1
                guard let number = video.episodeNumber, number > 0 else { continue }
                let absolute = season > 0
                    ? (offsets[season] ?? Self.fallbackOffset(season: season, in: seasonMap)) + number
                    : nil
                let id = "\(season)-\(number)"
                var info = byKey[id] ?? EpisodeInfo(
                    season: season,
                    episodeInSeason: number,
                    absolute: absolute,
                    title: nil, overview: nil, airDate: nil,
                    runtimeMinutes: nil, stillURLString: nil,
                    tmdbEpisodeId: nil, source: "Cinemeta")
                if info.title == nil { info.title = Self.clean(video.title ?? video.name) }
                if info.overview == nil { info.overview = Self.clean(video.overview) }
                if info.stillURLString == nil {
                    info.stillURLString = Self.clean(video.thumbnail)
                }
                if info.airDate == nil {
                    info.airDate = ISO8601DateParser.parse(video.released)
                }
                if info.source == "TMDB" { info.source = "TMDB + Cinemeta" }
                byKey[id] = info
                gotCinemeta = true
            }
            if gotCinemeta { sources.append("Cinemeta") }
        }

        // 3) Synthetic fill: every known episode gets a card even
        //    when no metadata source answered.
        let synthetic = Self.syntheticEpisodes(for: entry, seasonMap: seasonMap)
        for info in synthetic where byKey[info.id] == nil {
            byKey[info.id] = info
        }
        // Specials count known but no per-special metadata.
        if let specials = entry.specialsEpisodeCount, specials > 0,
           !byKey.values.contains(where: { $0.isSpecial }) {
            for number in 1...specials {
                let info = EpisodeInfo(
                    season: 0, episodeInSeason: number, absolute: nil,
                    title: nil, overview: nil, airDate: nil,
                    runtimeMinutes: nil, stillURLString: nil,
                    tmdbEpisodeId: nil, source: nil)
                byKey[info.id] = info
            }
        }

        let episodes = byKey.values.sorted {
            if $0.season != $1.season { return $0.season < $1.season }
            return $0.episodeInSeason < $1.episodeInSeason
        }
        let catalog = EpisodeCatalog(
            episodes: episodes,
            seasonPosterURLs: seasonPosters.isEmpty ? nil : seasonPosters,
            sourceNote: sources.isEmpty ? nil : sources.joined(separator: " + "))
        // Only cache real metadata; a synthetic-only catalog should
        // retry next time (key may be added, network may return).
        if !sources.isEmpty, let encoded = try? JSONEncoder().encode(catalog) {
            await MetadataCache.shared.store(encoded, forKey: cacheKey, ttl: 3 * 24 * 60 * 60)
        }
        return catalog
    }

    // MARK: - Helpers

    private static func cacheKey(for entry: AnimeEntry) -> String {
        let tmdb = entry.tmdbId.map(String.init) ?? "-"
        let imdb = entry.imdbId ?? "-"
        return "episodes:catalog:\(entry.id.uuidString):\(tmdb):\(imdb)"
    }

    private static func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Absolute-number offset per season: episodes before it.
    static func seasonOffsets(_ seasonMap: [SeasonInfo]) -> [Int: Int] {
        var offsets: [Int: Int] = [:]
        var running = 0
        for season in seasonMap.sorted(by: { $0.seasonNumber < $1.seasonNumber }) {
            offsets[season.seasonNumber] = running
            running += season.episodeCount
        }
        return offsets
    }

    private static func fallbackOffset(season: Int, in seasonMap: [SeasonInfo]) -> Int {
        seasonMap
            .filter { $0.seasonNumber < season }
            .reduce(0) { $0 + $1.episodeCount }
    }

    /// One card per known episode from the season map / total,
    /// with no title or still (the UI falls back to the poster).
    static func syntheticEpisodes(
        for entry: AnimeEntry,
        seasonMap: [SeasonInfo]
    ) -> [EpisodeInfo] {
        var result: [EpisodeInfo] = []
        if !seasonMap.isEmpty {
            let offsets = seasonOffsets(seasonMap)
            for season in seasonMap {
                for number in 1...season.episodeCount {
                    let absolute = (offsets[season.seasonNumber] ?? 0) + number
                    if entry.totalEpisodes > 0, absolute > entry.totalEpisodes {
                        continue
                    }
                    result.append(EpisodeInfo(
                        season: season.seasonNumber,
                        episodeInSeason: number,
                        absolute: absolute,
                        title: nil, overview: nil, airDate: nil,
                        runtimeMinutes: entry.episodeRuntimeMinutes,
                        stillURLString: nil, tmdbEpisodeId: nil,
                        source: nil))
                }
            }
            // Episodes beyond the season map (still airing).
            let covered = seasonMap.reduce(0) { $0 + $1.episodeCount }
            if entry.totalEpisodes > covered {
                let extraSeason = (seasonMap.map(\.seasonNumber).max() ?? 1)
                for absolute in (covered + 1)...entry.totalEpisodes {
                    result.append(EpisodeInfo(
                        season: extraSeason,
                        episodeInSeason: absolute - (offsets[extraSeason] ?? 0),
                        absolute: absolute,
                        title: nil, overview: nil, airDate: nil,
                        runtimeMinutes: entry.episodeRuntimeMinutes,
                        stillURLString: nil, tmdbEpisodeId: nil,
                        source: nil))
                }
            }
            return result
        }
        let count = entry.totalEpisodes > 0
            ? entry.totalEpisodes
            : max((entry.watchedSet.max() ?? 0) + 12, 12)
        for absolute in 1...count {
            result.append(EpisodeInfo(
                season: 1,
                episodeInSeason: absolute,
                absolute: absolute,
                title: nil, overview: nil, airDate: nil,
                runtimeMinutes: entry.episodeRuntimeMinutes,
                stillURLString: nil, tmdbEpisodeId: nil,
                source: nil))
        }
        return result
    }
}
