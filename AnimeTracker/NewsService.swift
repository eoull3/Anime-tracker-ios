import Foundation
import NaturalLanguage

// MARK: - Anime news (Nexep 3.1)
//
// Real headlines from two keyless official RSS feeds, verified
// live on 2026-12-11:
// - Anime News Network: https://www.animenewsnetwork.com/newsfeed/rss.xml
// - Crunchyroll News:   https://cr-news-api-service.prd.crunchyrollsvc.com/v1/en-US/rss
// Only the feed's own title/summary/link/date are shown, with
// the source named on every card; tapping opens the original
// article. Cached 30 minutes on device.

struct NewsItem: Identifiable, Codable, Equatable {
    var id: String { link }
    var title: String
    var summary: String
    var link: String
    var source: String
    var publishedAt: Date?
    var category: String?
    var imageURL: String?

    var url: URL? { URL(string: link) }
}

struct NewsService {
    static let shared = NewsService()

    private struct Feed {
        var source: String
        var url: String
    }

    private let feeds: [Feed] = [
        Feed(source: "Anime News Network",
             url: "https://www.animenewsnetwork.com/newsfeed/rss.xml"),
        Feed(source: "Crunchyroll News",
             url: "https://cr-news-api-service.prd.crunchyrollsvc.com/v1/en-US/rss")
    ]

    /// Fetches both feeds, merges, dedupes by link, newest first.
    /// One feed failing does not hide the other; throws only when
    /// both fail and there is no cache.
    func fetchNews(forceRefresh: Bool = false) async throws -> [NewsItem] {
        let cacheKey = "news:feeds:v3"
        if !forceRefresh,
           let cached = await MetadataCache.shared.data(forKey: cacheKey),
           !cached.isEmpty,
           let items = try? JSONDecoder().decode([NewsItem].self, from: cached),
           !items.isEmpty {
            return items
        }

        var all: [NewsItem] = []
        var failures = 0
        for feed in feeds {
            do {
                all.append(contentsOf: try await fetch(feed))
            } catch {
                failures += 1
            }
        }
        if all.isEmpty {
            // Stale cache beats an empty screen.
            if let cached = await MetadataCache.shared.data(forKey: cacheKey),
               let items = try? JSONDecoder().decode([NewsItem].self, from: cached),
               !items.isEmpty {
                return items
            }
            throw NSError(
                domain: "NexepNews", code: failures,
                userInfo: [NSLocalizedDescriptionKey:
                    "تعذّر جلب الأخبار الحين. تحقق من اتصالك واسحب للتحديث."])
        }

        var seen = Set<String>()
        var merged = all
            .sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
            .filter { seen.insert($0.link).inserted }
        // Fill missing images from the article's og:image.
        await withTaskGroup(of: (Int, String?).self) { group in
            for (i, item) in merged.enumerated().prefix(60) where item.imageURL == nil {
                group.addTask { (i, await Self.ogImage(for: item.link)) }
            }
            for await (i, img) in group { merged[i].imageURL = img }
        }
        // Only news with an image (if none loaded, keep everything).
        let withImages = merged.filter { $0.imageURL != nil }
        if !withImages.isEmpty { merged = withImages }
        if let data = try? JSONEncoder().encode(merged) {
            await MetadataCache.shared.store(
                data, forKey: cacheKey, ttl: 30 * 60)
        }
        return merged
    }

    private func fetch(_ feed: Feed) async throws -> [NewsItem] {
        guard let url = URL(string: feed.url) else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Nexep iOS (RSS reader)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            throw NSError(domain: "NexepNews", code: http.statusCode)
        }
        let parser = RSSParser(source: feed.source)
        return parser.parse(data)
            .filter(Self.isNotSpanish)
            .filter(Self.isAnime)
    }

    /// Drops items that are most likely Spanish.
    static func isNotSpanish(_ item: NewsItem) -> Bool {
        let r = NLLanguageRecognizer()
        r.processString(item.title + ". " + item.summary)
        return (r.languageHypotheses(withMaximum: 3)[.spanish] ?? 0) < 0.5
    }

    /// Keeps anime news only (drops manga/games/music/live-action).
    static func isAnime(_ item: NewsItem) -> Bool {
        if item.source == "Crunchyroll News" { return true }
        let cat = (item.category ?? "").lowercased()
        if cat.contains("anime") { return true }
        let blocked = ["manga", "game", "music", "live-action", "live action", "novel"]
        if blocked.contains(where: { cat.contains($0) }) { return false }
        return (item.title + " " + item.summary).lowercased().contains("anime")
    }

    /// Reads the og:image meta tag from the article page.
    static func ogImage(for link: String) async -> String? {
        guard let url = URL(string: link),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let html = String(data: data.prefix(200_000), encoding: .utf8),
              let regex = try? NSRegularExpression(
                pattern: #"<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']"#,
                options: .caseInsensitive),
              let m = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let r = Range(m.range(at: 1), in: html) else { return nil }
        return String(html[r])
    }
}

/// Minimal RSS 2.0 parser: title/link/description/pubDate/
/// category, plus media:thumbnail / enclosure / first <img>
/// in the description as the card image when present.
private final class RSSParser: NSObject, XMLParserDelegate {
    private let source: String
    private var items: [NewsItem] = []
    private var inItem = false
    private var currentElement = ""
    private var title = ""
    private var link = ""
    private var summary = ""
    private var pubDate = ""
    private var category = ""
    private var imageURL: String?
    private var content = ""

    init(source: String) {
        self.source = source
    }

    func parse(_ data: Data) -> [NewsItem] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        _ = parser.parse()
        return items
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName
        if elementName == "item" {
            inItem = true
            title = ""; link = ""; summary = ""
            pubDate = ""; category = ""; imageURL = nil; content = ""
        }
        guard inItem else { return }
        if elementName == "media:thumbnail" || elementName == "media:content",
           let url = attributeDict["url"], !url.isEmpty {
            imageURL = url
        }
        if elementName == "enclosure",
           let url = attributeDict["url"],
           (attributeDict["type"] ?? "").hasPrefix("image") {
            imageURL = url
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem else { return }
        switch currentElement {
        case "title": title += string
        case "link": link += string
        case "description": summary += string
        case "pubDate": pubDate += string
        case "content:encoded": content += string
        case "category": if category.isEmpty { category += string }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard inItem, let s = String(data: CDATABlock, encoding: .utf8) else { return }
        self.parser(parser, foundCharacters: s)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName == "item" {
            inItem = false
            let cleanTitle = Self.cleanText(title)
            let cleanLink = link.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty, cleanLink.hasPrefix("http") else { return }
            let cleanSummary = Self.cleanText(summary)
            items.append(NewsItem(
                title: cleanTitle,
                summary: cleanSummary,
                link: cleanLink,
                source: source,
                publishedAt: Self.parseDate(pubDate),
                category: category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil
                    : category.trimmingCharacters(in: .whitespacesAndNewlines),
                imageURL: imageURL ?? Self.firstImageURL(in: summary)
                    ?? Self.firstImageURL(in: content)))
        }
        currentElement = ""
    }

    /// Strips HTML tags/entities from feed text.
    static func cleanText(_ raw: String) -> String {
        var text = raw
        while let open = text.range(of: "<"),
              let close = text.range(of: ">", range: open.upperBound..<text.endIndex) {
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        let entities: [(String, String)] = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&nbsp;", " ")
        ]
        for (entity, value) in entities {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func firstImageURL(in html: String) -> String? {
        guard let imgRange = html.range(of: "<img") else { return nil }
        let rest = html[imgRange.upperBound...]
        guard let srcRange = rest.range(of: "src=\"") else { return nil }
        let after = rest[srcRange.upperBound...]
        guard let end = after.firstIndex(of: "\"") else { return nil }
        let url = String(after[..<end])
        return url.hasPrefix("http") ? url : nil
    }

    static func parseDate(_ raw: String) -> Date? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "yyyy-MM-dd'T'HH:mm:ssZ"
        ]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return ISO8601DateFormatter().date(from: value)
    }
}
