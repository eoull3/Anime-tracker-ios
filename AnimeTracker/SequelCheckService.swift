import Foundation

// MARK: - Sequel / new-season alerts (Anitr 2.9)
//
// Checks AniList public GraphQL relations (SEQUEL edges, no
// token needed) for completed entries. A local notification
// fires once per sequel+status (announced -> airing -> finished
// can each notify once), never repeats the same state, and the
// whole check is throttled to once a day unless forced. Runs
// from background refresh and after syncs. Entries already in
// the library (by AniList id) are not announced again.

enum SequelCheckService {
    private static let lastCheckKey = "sequelCheckLastDateV1"
    private static let notifiedKey = "sequelNotifiedKeysV1"

    static func check(entries: [AnimeEntry], force: Bool = false) async {
        let defaults = UserDefaults.standard
        if !force {
            let last = defaults.double(forKey: lastCheckKey)
            if last > 0, Date().timeIntervalSince1970 - last < 24 * 60 * 60 {
                return
            }
        }
        defaults.set(Date().timeIntervalSince1970, forKey: lastCheckKey)

        let knownAniListIds = Set(entries.compactMap(\.anilistId))
        let completed = entries.filter {
            $0.isAnime
                && ($0.status == .completed || $0.isFinished)
                && $0.anilistId != nil
                && !$0.isHiddenFromTracking
        }
        // Bound the work per run; the daily cadence covers the rest
        // over time, most recently watched first.
        let candidates = Array(
            completed
                .sorted { ($0.lastWatched ?? .distantPast) > ($1.lastWatched ?? .distantPast) }
                .prefix(12))

        var notified = Set(defaults.stringArray(forKey: notifiedKey) ?? [])
        for entry in candidates {
            if Task.isCancelled { break }
            guard let anilistId = entry.anilistId,
                  let sequels = await fetchSequels(anilistId: anilistId)
            else { continue }
            for sequel in sequels {
                if knownAniListIds.contains(sequel.id) { continue }
                let status = sequel.status ?? "UNKNOWN"
                // Only announce meaningful states.
                guard ["NOT_YET_RELEASED", "RELEASING", "FINISHED"].contains(status)
                else { continue }
                let key = "\(entry.id.uuidString)-\(sequel.id)-\(status)"
                guard !notified.contains(key) else { continue }
                notified.insert(key)
                await NotificationService.notifySequel(
                    entryTitle: entry.title,
                    sequelTitle: sequel.title,
                    status: status,
                    year: sequel.year)
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        defaults.set(Array(notified.suffix(300)), forKey: notifiedKey)
    }

    private struct Sequel {
        var id: Int
        var title: String
        var status: String?
        var year: Int?
    }

    private static func fetchSequels(anilistId: Int) async -> [Sequel]? {
        let query = """
        query ($id: Int) {
          Media(id: $id, type: ANIME) {
            relations {
              edges {
                relationType
                node {
                  id
                  status
                  format
                  startDate { year }
                  title { english romaji }
                }
              }
            }
          }
        }
        """
        let payload: [String: Any] = [
            "query": query,
            "variables": ["id": anilistId]
        ]
        guard let url = URL(string: "https://graphql.anilist.co"),
              let body = try? JSONSerialization.data(withJSONObject: payload)
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(Response.self, from: data)
        else { return nil }
        let edges = decoded.data?.media?.relations?.edges ?? []
        return edges.compactMap { edge in
            guard edge.relationType == "SEQUEL", let node = edge.node,
                  let id = node.id else { return nil }
            // Skip manga/novel formats when reported.
            if let format = node.format,
               ["MANGA", "NOVEL", "ONE_SHOT"].contains(format) {
                return nil
            }
            let title = node.title?.english ?? node.title?.romaji ?? "تتمة جديدة"
            return Sequel(
                id: id, title: title,
                status: node.status, year: node.startDate?.year)
        }
    }

    private struct Response: Decodable {
        struct Payload: Decodable {
            struct Media: Decodable {
                struct Relations: Decodable {
                    struct Edge: Decodable {
                        struct Node: Decodable {
                            struct Title: Decodable {
                                var english: String?
                                var romaji: String?
                            }
                            struct StartDate: Decodable { var year: Int? }
                            var id: Int?
                            var status: String?
                            var format: String?
                            var startDate: StartDate?
                            var title: Title?
                        }
                        var relationType: String?
                        var node: Node?
                    }
                    var edges: [Edge]?
                }
                var relations: Relations?
            }
            var media: Media?

            enum CodingKeys: String, CodingKey {
                case media = "Media"
            }
        }
        var data: Payload?

        enum CodingKeys: String, CodingKey { case data }
    }
}
