//
//  AnimeTrackerWidget.swift
//  AnimeTrackerWidget — ويدجت «الحلقة القادمة» لتطبيق Anitr
//
//  يقرأ بيانات الحلقة القادمة من App Group UserDefaults:
//    suite: group.com.ghazoul.animetracker
//    key:   widgetNextEpisodeJSON
//  قيمة المفتاح JSON بالحقول:
//    { "title": String, "episode": Int, "airDate": "ISO8601", "posterPath": String? }
//  posterPath اختياري: رابط كامل، أو مسار TMDB يبدأ بـ "/" (يُكمل تلقائيًا).
//
//  ملاحظة: هذا الملف غير مربوط في project.pbxproj افتراضيًا —
//  راجع README-WIDGET.md قبل الربط (مخاطر التوقيع الجانبي وApp Groups).
//

import WidgetKit
import SwiftUI
import UIKit

// MARK: - الثوابت المشتركة مع التطبيق الرئيسي

enum WidgetShared {
    static let appGroupSuite = "group.com.ghazoul.animetracker"
    static let payloadKey = "widgetNextEpisodeJSON"
    static let widgetKind = "AnimeTrackerNextEpisodeWidget"
}

// MARK: - نموذج البيانات

struct NextEpisodePayload: Decodable {
    let title: String
    let episode: Int?
    let airDate: Date?
    let posterPath: String?
    // Anitr 2.9: «أكمل المشاهدة» fallback + streak (optional).
    let continueTitle: String?
    let continueEpisode: Int?
    let streakDays: Int?

    private enum CodingKeys: String, CodingKey {
        case title, episode, airDate, posterPath
        case continueTitle, continueEpisode, streakDays
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)

        if let number = try? container.decode(Int.self, forKey: .episode) {
            episode = number
        } else if let text = try? container.decode(String.self, forKey: .episode),
                  let number = Int(text) {
            episode = number
        } else {
            episode = nil
        }

        if let airDateText = try container.decodeIfPresent(String.self, forKey: .airDate) {
            airDate = Self.parseISO8601(airDateText)
        } else {
            airDate = nil
        }

        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
        continueTitle = try container.decodeIfPresent(String.self, forKey: .continueTitle)
        continueEpisode = try container.decodeIfPresent(Int.self, forKey: .continueEpisode)
        streakDays = try container.decodeIfPresent(Int.self, forKey: .streakDays)
    }

    /// يقبل ISO8601 مع/بدون أجزاء الثانية، ومع/بدون منطقة زمنية.
    static func parseISO8601(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }

        // تاريخ فقط مثل 2026-12-20 (بدون وقت)
        let dayOnly = DateFormatter()
        dayOnly.locale = Locale(identifier: "en_US_POSIX")
        dayOnly.timeZone = TimeZone.current
        dayOnly.dateFormat = "yyyy-MM-dd"
        return dayOnly.date(from: text)
    }

    /// رابط الملصق الكامل إن وُجد posterPath صالح.
    var posterURL: URL? {
        guard let posterPath, !posterPath.isEmpty else { return nil }
        if posterPath.hasPrefix("http://") || posterPath.hasPrefix("https://") {
            return URL(string: posterPath)
        }
        if posterPath.hasPrefix("/") {
            return URL(string: "https://image.tmdb.org/t/p/w342" + posterPath)
        }
        return nil
    }

    /// نص العدّ التنازلي بالعربية: «نزلت الآن» / «تنزل اليوم» / «بعد X أيام».
    func countdownText(now: Date = Date()) -> String {
        guard let airDate else { return "أكمل المشاهدة" }
        if airDate <= now { return "نزلت الآن" }
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: now),
            to: calendar.startOfDay(for: airDate)
        ).day ?? 0
        switch days {
        case ..<0: return "نزلت الآن"
        case 0: return "تنزل اليوم"
        case 1: return "بعد يوم"
        case 2: return "بعد يومين"
        case 3...10: return "بعد \(days) أيام"
        default: return "بعد \(days) يومًا"
        }
    }

    var airDateText: String {
        guard let airDate else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ar")
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: airDate)
    }
}

// MARK: - قراءة البيانات من App Group

enum NextEpisodeStore {
    static func load() -> NextEpisodePayload? {
        guard let defaults = UserDefaults(suiteName: WidgetShared.appGroupSuite) else {
            return nil
        }
        // القيمة قد تكون Data أو String حسب طريقة كتابة التطبيق الرئيسي.
        let data: Data?
        if let rawData = defaults.data(forKey: WidgetShared.payloadKey) {
            data = rawData
        } else if let rawText = defaults.string(forKey: WidgetShared.payloadKey) {
            data = Data(rawText.utf8)
        } else {
            data = nil
        }
        guard let data else { return nil }
        return try? JSONDecoder().decode(NextEpisodePayload.self, from: data)
    }
}

// MARK: - Timeline

struct NextEpisodeEntry: TimelineEntry {
    let date: Date
    let payload: NextEpisodePayload?
    let posterData: Data?
}

struct NextEpisodeProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextEpisodeEntry {
        NextEpisodeEntry(date: Date(), payload: nil, posterData: nil)
    }

    func getSnapshot(in context: Context,
                     completion: @escaping (NextEpisodeEntry) -> Void) {
        // لقطة سريعة بدون شبكة: البيانات فقط، الملصق يُجلب في الـ timeline.
        completion(NextEpisodeEntry(date: Date(),
                                    payload: NextEpisodeStore.load(),
                                    posterData: nil))
    }

    func getTimeline(in context: Context,
                     completion: @escaping (Timeline<NextEpisodeEntry>) -> Void) {
        let now = Date()
        let payload = NextEpisodeStore.load()

        fetchPosterData(for: payload) { posterData in
            var entries = [NextEpisodeEntry(date: now, payload: payload, posterData: posterData)]

            // إعادة التحميل: يوميًا (منتصف الليل القادم) أو عند تاريخ الحلقة، أيهما أقرب.
            let calendar = Calendar.current
            let nextMidnight = calendar.nextDate(
                after: now,
                matching: DateComponents(hour: 0, minute: 0, second: 0),
                matchingPolicy: .nextTime
            ) ?? now.addingTimeInterval(24 * 60 * 60)
            var reloadDate = nextMidnight

            if let payload, let airDate = payload.airDate, airDate > now {
                entries.append(NextEpisodeEntry(date: airDate,
                                                payload: payload,
                                                posterData: posterData))
                reloadDate = min(reloadDate, airDate.addingTimeInterval(60))
            }

            completion(Timeline(entries: entries, policy: .after(reloadDate)))
        }
    }

    /// جلب الملصق داخل الـ provider (الطريقة الصحيحة في WidgetKit —
    /// AsyncImage داخل عرض الويدجت غير موثوق). فشل الجلب = عرض بدون ملصق.
    private func fetchPosterData(for payload: NextEpisodePayload?,
                                 completion: @escaping (Data?) -> Void) {
        guard let url = payload?.posterURL else {
            completion(nil)
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let isOK = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            completion(isOK ? data : nil)
        }.resume()
    }
}

// MARK: - العرض

struct NextEpisodeWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NextEpisodeEntry

    var body: some View {
        Group {
            if let payload = entry.payload {
                switch family {
                case .systemMedium:
                    mediumView(payload)
                case .accessoryRectangular:
                    accessoryRectangularView(payload)
                case .accessoryCircular:
                    accessoryCircularView(payload)
                case .accessoryInline:
                    accessoryInlineView(payload)
                default:
                    smallView(payload)
                }
            } else {
                emptyView
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .widgetURL(URL(string: "anitr://"))
        .widgetBackground()
    }

    // MARK: صغير

    private func smallView(_ payload: NextEpisodePayload) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            Text(payload.title)
                .font(.headline)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Text(payload.episode.map { "الحلقة \($0)" } ?? "أكمل المشاهدة")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            countdownPill(payload)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(12)
    }

    // MARK: متوسط

    private func mediumView(_ payload: NextEpisodePayload) -> some View {
        HStack(spacing: 12) {
            posterView
            VStack(alignment: .leading, spacing: 6) {
                header
                Text(payload.title)
                    .font(.headline)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Text(payload.episode.map { "الحلقة \($0) • \(payload.airDateText)" } ?? "أكمل المشاهدة")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                countdownPill(payload)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(12)
    }

    // MARK: شاشة القفل (Anitr 2.9)

    private func accessoryRectangularView(_ payload: NextEpisodePayload) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(payload.continueTitle ?? payload.title)
                .font(.headline)
                .lineLimit(1)
            Text(payload.continueEpisode.map { "أكمل من الحلقة \($0)" }
                ?? payload.countdownText(now: entry.date))
                .font(.caption)
            if let streak = payload.streakDays, streak > 0 {
                Text("سلسلة \(streak) يوم 🔥")
                    .font(.caption2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func accessoryCircularView(_ payload: NextEpisodePayload) -> some View {
        VStack(spacing: 0) {
            Image(systemName: "play.circle.fill")
            Text(payload.continueEpisode.map(String.init)
                ?? payload.episode.map(String.init) ?? "—")
                .font(.caption.bold())
        }
    }

    private func accessoryInlineView(_ payload: NextEpisodePayload) -> some View {
        Text(payload.continueTitle ?? payload.title)
            .lineLimit(1)
    }

    // MARK: عناصر مشتركة

    private var header: some View {
        HStack(spacing: 4) {
            Image(systemName: "play.circle.fill")
            Text("الحلقة القادمة")
                .font(.caption.bold())
        }
        .foregroundStyle(Color.accentColor)
    }

    private func countdownPill(_ payload: NextEpisodePayload) -> some View {
        // entry.date هو «الآن» بالنسبة لهذا المدخل في الـ timeline،
        // فيتحول النص تلقائيًا عند مدخل تاريخ النزول.
        let released = payload.airDate.map { $0 <= entry.date } ?? false
        return Text(payload.countdownText(now: entry.date))
            .font(.caption.bold())
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(released ? Color.green.opacity(0.2) : Color.accentColor.opacity(0.15),
                        in: Capsule())
            .foregroundStyle(released ? Color.green : Color.accentColor)
    }

    @ViewBuilder
    private var posterView: some View {
        if let posterData = entry.posterData, let image = UIImage(data: posterData) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 72, height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.secondary.opacity(0.15))
                .frame(width: 72, height: 104)
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
        }
    }

    // MARK: حالة فارغة

    private var emptyView: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            Spacer(minLength: 0)
            Text("لا حلقة قادمة")
                .font(.headline)
            Text("افتح Anitr لتحديث قائمتك")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(12)
    }
}

// MARK: - خلفية الويدجت (iOS 16 / 17+)

private extension View {
    @ViewBuilder
    func widgetBackground() -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(.fill.tertiary, for: .widget)
        } else {
            background(Color(.systemBackground))
        }
    }
}

// MARK: - تعريف الويدجت

struct AnimeTrackerWidget: Widget {
    let kind: String = WidgetShared.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NextEpisodeProvider()) { entry in
            NextEpisodeWidgetView(entry: entry)
        }
        .configurationDisplayName("الحلقة القادمة")
        .description("يعرض أقرب حلقة قادمة من قائمتك في Anitr ومتى تنزل.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

@main
struct AnimeTrackerWidgetBundle: WidgetBundle {
    var body: some Widget {
        AnimeTrackerWidget()
    }
}
