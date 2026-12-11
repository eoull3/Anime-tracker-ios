import XCTest
@testable import AnimeTracker

/// Logic tests for Nexep 2.3 progress handling.
///
/// NOTE: these tests are not yet wired into an Xcode test target
/// (the project file is hand-maintained; adding a test target by
/// hand was judged too risky without a local Xcode to verify).
/// To run them: in Xcode, File > New > Target > Unit Testing
/// Bundle named `AnimeTrackerTests`, add this folder's files to
/// it, then Cmd+U. See README "الاختبارات".
final class ProgressLogicTests: XCTestCase {

    // MARK: video_id parsing

    func testParseIMDbVideoId() {
        XCTAssertEqual(
            StremioService.parseVideoId("tt1234567:2:5"),
            .episode(provider: "imdb", itemId: "tt1234567", season: 2, episode: 5)
        )
    }

    func testParseKitsuVideoIdHasNoSeason() {
        // Regression: kitsu:1234:5 is episode 5, not season 1234.
        XCTAssertEqual(
            StremioService.parseVideoId("kitsu:1234:5"),
            .episode(provider: "kitsu", itemId: "1234", season: nil, episode: 5)
        )
    }

    func testParseMALAndAniListVideoIds() {
        XCTAssertEqual(
            StremioService.parseVideoId("mal:1234:5"),
            .episode(provider: "mal", itemId: "1234", season: nil, episode: 5)
        )
        XCTAssertEqual(
            StremioService.parseVideoId("anilist:1234:5"),
            .episode(provider: "anilist", itemId: "1234", season: nil, episode: 5)
        )
    }

    func testParseMovieIds() {
        XCTAssertEqual(
            StremioService.parseVideoId("tt1234567"),
            .movie(provider: "imdb", itemId: "tt1234567")
        )
        XCTAssertEqual(
            StremioService.parseVideoId("kitsu:1234"),
            .movie(provider: "kitsu", itemId: "1234")
        )
    }

    func testCumulativeCountKitsu() {
        XCTAssertEqual(
            StremioService.cumulativeCount(videoId: "kitsu:1234:5", videos: []),
            5
        )
    }

    // MARK: bitfield

    /// Builds a watched bitfield string the way Stremio does:
    /// "{anchor}:{anchorLength}:{base64 zlib}", LSB-first bits.
    private func bitfield(anchor: String, length: Int, setBits: Set<Int>) -> String {
        var bytes = [UInt8](repeating: 0, count: (length + 7) / 8)
        for bit in setBits {
            bytes[bit / 8] |= 1 << UInt8(bit % 8)
        }
        // Stored (uncompressed) zlib block: header 0x78 0x01,
        // final stored block, LEN/NLEN, payload, adler32.
        var zlib: [UInt8] = [0x78, 0x01, 0x01]
        let len = UInt16(bytes.count)
        zlib.append(UInt8(len & 0xff))
        zlib.append(UInt8(len >> 8))
        let nlen = ~len
        zlib.append(UInt8(nlen & 0xff))
        zlib.append(UInt8(nlen >> 8))
        zlib.append(contentsOf: bytes)
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        let adler = (b << 16) | a
        zlib.append(UInt8((adler >> 24) & 0xff))
        zlib.append(UInt8((adler >> 16) & 0xff))
        zlib.append(UInt8((adler >> 8) & 0xff))
        zlib.append(UInt8(adler & 0xff))
        return "\(anchor):\(length):\(Data(zlib).base64EncodedString())"
    }

    func testBitfieldExactSetWithoutVideos() {
        // Watched {1,2,5} must stay {1,2,5}, not collapse to 3.
        let watched = bitfield(anchor: "kitsu:1234:5", length: 5, setBits: [0, 1, 4])
        XCTAssertEqual(
            StremioService.bitfieldEpisodeSet(watched, videos: []),
            [1, 2, 5]
        )
    }

    func testBitfieldAnchorParsing() {
        // tt2934286:1:5:5:<payload> -> anchor tt2934286:1:5, length 5.
        let watched = bitfield(anchor: "tt2934286:1:5", length: 5, setBits: [0, 4])
        let decoded = StremioService.decodeBitfield(watched)
        XCTAssertEqual(decoded?.anchorVideoId, "tt2934286:1:5")
        XCTAssertEqual(decoded?.anchorLength, 5)
        XCTAssertEqual(decoded?.isSet(0), true)
        XCTAssertEqual(decoded?.isSet(1), false)
        XCTAssertEqual(decoded?.isSet(4), true)
    }

    // MARK: per-episode progress

    func testNextEpisodeFillsGap() {
        var entry = AnimeEntry(title: "Test", totalEpisodes: 12)
        entry.setWatchedSet([1, 2, 5])
        XCTAssertEqual(entry.watchedEpisodes, 3)
        XCTAssertEqual(entry.nextEpisodeToWatch, 3)
        XCTAssertEqual(entry.lastWatchedEpisode, 5)
        XCTAssertFalse(entry.isFinished)
    }

    func testLegacyMigrationFromCount() throws {
        let json = """
        [{"id":"\(UUID().uuidString)","title":"Old","originalTitle":"",
          "overview":"","totalEpisodes":12,"watchedEpisodes":8,
          "status":"watching","rating":0,"favorite":false,"notes":"",
          "genres":[]}]
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let entries = try decoder.decode([AnimeEntry].self, from: Data(json.utf8))
        XCTAssertEqual(entries.first?.watchedSet, Set(1...8))
    }

    // MARK: manual status / progress correction (merge rules)
    //
    // These exercise Store.addOrUpdate on the main actor.

    @MainActor
    func testManualStatusSurvivesSync() {
        let store = Store()
        var entry = AnimeEntry(
            stremioId: "kitsu:999",
            title: "Manual Status",
            totalEpisodes: 12,
            status: .paused,
            statusManuallySet: true
        )
        entry.setWatchedSet([1, 2])
        store.addOrUpdate(entry, source: .manual)

        var candidate = entry
        candidate.id = UUID()
        candidate.status = .watching
        candidate.statusManuallySet = nil
        candidate.lastSyncedStremioEpisodeNumbers = [1, 2, 3]
        let merged = store.addOrUpdate(candidate, source: .stremio)
        XCTAssertEqual(merged.status, .paused)
    }

    @MainActor
    func testManualCorrectionDownSurvivesResync() {
        let store = Store()
        var entry = AnimeEntry(
            stremioId: "kitsu:998",
            title: "Correction",
            totalEpisodes: 12,
            status: .watching
        )
        entry.setWatchedSet(Set(1...8))
        entry.lastSyncedStremioEpisodeNumbers = Array(1...8)
        store.addOrUpdate(entry, source: .manual)

        // User corrects 8 -> {1,2,3}; baseline stays {1...8}.
        var corrected = store.entries.first { $0.stremioId == "kitsu:998" }!
        corrected.setWatchedSet([1, 2, 3])
        store.update(corrected)

        // Re-sync same Stremio state {1...8}: stays {1,2,3}.
        var candidate = corrected
        candidate.id = UUID()
        candidate.lastSyncedStremioEpisodeNumbers = Array(1...8)
        var merged = store.addOrUpdate(candidate, source: .stremio)
        XCTAssertEqual(merged.watchedSet, [1, 2, 3])

        // Stremio gains episode 9: only 9 is added -> {1,2,3,9}.
        candidate.lastSyncedStremioEpisodeNumbers = Array(1...9)
        merged = store.addOrUpdate(candidate, source: .stremio)
        XCTAssertEqual(merged.watchedSet, [1, 2, 3, 9])
        XCTAssertEqual(merged.nextEpisodeToWatch, 4)
    }

    // MARK: AniList score conversion

    func testAniListScoreConversion() {
        XCTAssertEqual(
            ExternalSyncService.convertedScore(rating: 8.5, format: "POINT_100"), 85)
        XCTAssertEqual(
            ExternalSyncService.convertedScore(rating: 8.5, format: "POINT_10"), 9)
        XCTAssertEqual(
            ExternalSyncService.convertedScore(rating: 8.5, format: "POINT_5_STAR"), 4)
        XCTAssertEqual(
            ExternalSyncService.convertedScore(rating: 9, format: "POINT_3"), 3)
        XCTAssertEqual(
            ExternalSyncService.convertedScore(rating: 8.5, format: "POINT_10_DECIMAL"), 8.5)
    }

    // MARK: Nexep 2.6 baseline-adoption regression (JoJo S1E2)

    @MainActor
    func testFirstSyncWithoutBaselineAppliesWatchedEpisodes() {
        // Entry exists locally (added manually / from unmatched)
        // with episode 1 counted and NO Stremio baseline. Stremio
        // marks {1,2} watched (eye). Old code adopted {1,2} as
        // baseline without applying, losing episode 2 forever.
        let store = Store()
        var entry = AnimeEntry(
            stremioId: "tt2359707", title: "JoJo", totalEpisodes: 26,
            status: .watching)
        entry.setWatchedSet([1])
        store.addOrUpdate(entry, source: .manual)

        var candidate = entry
        candidate.id = UUID()
        candidate.lastSyncedStremioEpisodeNumbers = [1, 2]
        let merged = store.addOrUpdate(candidate, source: .stremio)
        XCTAssertEqual(merged.watchedSet, [1, 2])
        XCTAssertEqual(merged.lastSyncedStremioEpisodeNumbers, [1, 2])
    }

    @MainActor
    func testFullResyncRecoversBaselineGapButNotManualRemoval() {
        let store = Store()
        var entry = AnimeEntry(
            stremioId: "kitsu:997", title: "Gap", totalEpisodes: 12,
            status: .watching)
        entry.setWatchedSet([1, 3])
        entry.lastSyncedStremioEpisodeNumbers = [1, 2, 3]
        store.addOrUpdate(entry, source: .manual)

        // User un-watches episode 3 by hand.
        var corrected = store.entries.first { $0.stremioId == "kitsu:997" }!
        corrected.setWatchedSet([1])
        store.update(corrected)

        var candidate = corrected
        candidate.id = UUID()
        candidate.lastSyncedStremioEpisodeNumbers = [1, 2, 3]
        // Normal sync: baseline delta is empty, gap stays.
        var merged = store.addOrUpdate(candidate, source: .stremio)
        XCTAssertEqual(merged.watchedSet, [1])
        // Full resync recovers 2, but 3 was manually removed.
        merged = store.addOrUpdate(
            candidate, source: .stremio, forceStremioReconcile: true)
        XCTAssertEqual(merged.watchedSet, [1, 2])
    }

    // MARK: mediaKind migration (3.1, prepared structure only)

    func testLegacyMediaKindMigratesToAnime() throws {
        // Pre-3.1 mediaKind meant format: "series" = anime
        // series, "movie" = anime film, with no isFilmFormat.
        func decode(_ mediaKind: String) throws -> AnimeEntry {
            let json = """
            [{"id":"\(UUID().uuidString)","title":"Old","originalTitle":"",
              "overview":"","totalEpisodes":1,"watchedEpisodes":0,
              "status":"plan","rating":0,"favorite":false,"notes":"",
              "genres":[],"mediaKind":"\(mediaKind)"}]
            """
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([AnimeEntry].self, from: Data(json.utf8))[0]
        }
        let series = try decode("series")
        XCTAssertEqual(series.effectiveKind, .anime)
        XCTAssertFalse(series.isMovie)
        let film = try decode("movie")
        XCTAssertEqual(film.effectiveKind, .anime)
        XCTAssertTrue(film.isMovie)
        XCTAssertEqual(film.kindLabel, "فيلم أنمي")
    }

    func testNewMediaKindRoundTrips() throws {
        let entry = AnimeEntry(
            title: "Future", mediaKind: MediaKind.series.rawValue,
            isFilmFormat: false)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(
            AnimeEntry.self, from: encoder.encode(entry))
        XCTAssertEqual(decoded.effectiveKind, .series)
        XCTAssertFalse(decoded.isMovie)
        // Nil kind defaults to anime.
        XCTAssertEqual(AnimeEntry(title: "Default").effectiveKind, .anime)
    }
}
