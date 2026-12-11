import Foundation
import UIKit
import UserNotifications

/// Local notifications for Anitr:
/// - a new-episode alert on the air date of the next episode,
/// - a gentle "forgot this anime?" nudge after 14 days without
///   activity,
/// - an immediate "episode tracked" alert (Anitr 2.4) with an
///   «تراجع» action when Stremio sync records a new episode, and
/// - a signing-renewal reminder 6 days after the last refresh, so
///   a free-account SideStore signature (7 days) is renewed in time.
///
/// Identifiers are stable per entry (`anitr.next.<id>` /
/// `anitr.stale.<id>`), and every refresh first removes pending
/// `anitr.` requests (except immediate `anitr.tracked.` alerts),
/// so rescheduling never duplicates a notification. Entries hidden
/// from tracking never get next/stale alerts.
enum NotificationService {

    /// Category of the immediate tracked-episode alert; its single
    /// action is «تراجع» (`undoTrackedActionId`).
    static let trackedCategoryId = "anitr.tracked.episode"
    static let undoTrackedActionId = "UNDO_TRACKED"
    /// Rich new-episode alert with a «شغّل في Stremio» action
    /// (Anitr 2.9) — the practical alternative to a Live Activity,
    /// which would need a widget extension target and App Groups
    /// that risk the free SideStore signing (see README).
    static let nextEpisodeCategoryId = "anitr.next.episode"
    static let playStremioActionId = "PLAY_STREMIO"

    /// Retained delegate; `UNUserNotificationCenter.delegate` is
    /// weak, so the service owns the instance for the app's life.
    private static let delegate = NotificationDelegate()

    /// Called when the user taps «تراجع» on a tracked-episode
    /// alert. Store installs this at init (entry id + episode).
    static var onUndoTracked: ((UUID, Int) -> Void)? {
        get { delegate.onUndoTracked }
        set { delegate.onUndoTracked = newValue }
    }

    /// Registers the tracked-episode category (with «تراجع») and
    /// the notification delegate. Idempotent; called from both
    /// AnimeTrackerApp and Store init. Note this replaces the
    /// app's whole category set, which is fine: this is the only
    /// category Anitr uses.
    static func registerCategoriesAndDelegate() {
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        let undo = UNNotificationAction(
            identifier: undoTrackedActionId,
            title: "تراجع",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: trackedCategoryId,
            actions: [undo],
            intentIdentifiers: [],
            options: []
        )
        let play = UNNotificationAction(
            identifier: playStremioActionId,
            title: "شغّل في Stremio",
            options: [.foreground]
        )
        let nextCategory = UNNotificationCategory(
            identifier: nextEpisodeCategoryId,
            actions: [play],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category, nextCategory])
    }

    /// Immediate alert that Stremio sync just recorded `episode`
    /// of `title`, with a «تراجع» action. Does nothing when
    /// notifications are not authorized. The caller (Store) is
    /// responsible for the user setting and for only firing this
    /// for genuinely new, non-historical episodes.
    static func notifyTrackedEpisode(entryId: UUID, title: String, episode: Int) async {
        guard await isAuthorized() else { return }
        let content = UNMutableNotificationContent()
        content.title = "سجّلنا حلقة جديدة ✓"
        content.body = "الحلقة \(episode) من «\(title)» اتسجلت كمشاهدة من Stremio. غلط؟ اضغط تراجع."
        content.sound = .default
        content.categoryIdentifier = trackedCategoryId
        content.userInfo = ["entryId": entryId.uuidString, "episode": episode]
        let request = UNNotificationRequest(
            identifier: "anitr.tracked.\(entryId.uuidString).\(episode).\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// Single summary alert used instead of per-episode alerts
    /// when one sync records many episodes (>3): no «تراجع»
    /// action, because undoing a batch one episode at a time from
    /// notifications would be spammy and error-prone; the user can
    /// correct progress in the episode grid.
    static func notifyTrackedSummary(episodeCount: Int, entryCount: Int) async {
        guard await isAuthorized(), episodeCount > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "سجّلنا حلقات جديدة ✓"
        content.body = "اتسجلت \(episodeCount) حلقة جديدة من \(entryCount) أنمي من مزامنة Stremio."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "anitr.tracked.summary.\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// Immediate sequel/new-season alert (Anitr 2.9). The caller
    /// (SequelCheckService) dedupes per sequel+status.
    static func notifySequel(
        entryTitle: String,
        sequelTitle: String,
        status: String,
        year: Int?
    ) async {
        guard await isAuthorized() else { return }
        let content = UNMutableNotificationContent()
        let yearText = year.map { " (\($0))" } ?? ""
        switch status {
        case "FINISHED":
            content.title = "اكتمل موسم جديد من \(entryTitle) 🎉"
            content.body = "«\(sequelTitle)»\(yearText) اكتمل عرضه. وقت الماراثون؟"
        case "RELEASING":
            content.title = "موسم جديد ينعرض من \(entryTitle)"
            content.body = "«\(sequelTitle)»\(yearText) بدأ عرضه. أضفه لقائمتك وتابعه."
        default:
            content.title = "أُعلنت تتمة لـ\(entryTitle)"
            content.body = "«\(sequelTitle)»\(yearText) أُعلن رسميًا على AniList."
        }
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "anitr.sequel.\(Int(Date().timeIntervalSince1970)).\(sequelTitle.hashValue)",
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// Asks for notification permission. Returns whether it was granted.
    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        return (try? await center.requestAuthorization(
            options: [.alert, .sound, .badge]
        )) ?? false
    }

    static func isAuthorized() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined, .denied:
            return false
        @unknown default:
            return false
        }
    }

    /// Rebuilds all pending Anitr notifications from the current
    /// list. `notificationHour` (0...23, default 20) is the local
    /// hour for both the new-episode and the stale alert.
    /// Hidden-from-tracking entries are excluded. Does nothing
    /// when notifications are not authorized.
    static func refresh(
        entries: [AnimeEntry],
        staleDays: Int = 14,
        notificationHour: Int = 20
    ) async {
        let notificationHour = min(23, max(0, notificationHour))
        guard await isAuthorized() else { return }

        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let staleIdentifiers = pending
            .map(\.identifier)
            .filter { $0.hasPrefix("anitr.") && !$0.hasPrefix("anitr.tracked.") }
        if !staleIdentifiers.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: staleIdentifiers)
        }

        let now = Date()
        let calendar = Calendar.current
        var scheduled: [(fireDate: Date, request: UNNotificationRequest)] = []

        for entry in entries where !entry.isHiddenFromTracking {
            if let next = nextEpisodeRequest(
                for: entry, now: now, calendar: calendar, notificationHour: notificationHour
            ) {
                scheduled.append(next)
            }
            if let stale = staleRequest(
                for: entry, now: now, calendar: calendar,
                staleDays: staleDays, notificationHour: notificationHour
            ) {
                scheduled.append(stale)
            }
        }

        // iOS keeps at most 64 pending requests per app; schedule the
        // soonest ones first so the nearest alerts are never dropped.
        // One slot is always reserved for the signing reminder.
        scheduled.sort { $0.fireDate < $1.fireDate }
        for item in scheduled.prefix(63) {
            try? await center.add(item.request)
        }
        let signing = signingRenewalRequest(now: now, calendar: calendar)
        try? await center.add(signing.request)
    }

    // MARK: - Requests

    /// New-episode alert for a watching/planned entry whose next
    /// episode has a future air date. Air dates are usually
    /// date-only, so the alert fires at `notificationHour` local
    /// on the air day (or at the same hour tomorrow if that moment
    /// already passed), with honest "probably out" wording.
    private static func nextEpisodeRequest(
        for entry: AnimeEntry,
        now: Date,
        calendar: Calendar,
        notificationHour: Int
    ) -> (fireDate: Date, request: UNNotificationRequest)? {
        guard !entry.isHiddenFromTracking,
              entry.status == .watching || entry.status == .plan,
              let airDate = entry.nextEpisodeAirDate else { return nil }

        guard var fireDate = calendar.date(
            bySettingHour: notificationHour, minute: 0, second: 0, of: airDate
        ) else { return nil }
        if fireDate <= now {
            // Air day already over (or the hour passed): tomorrow at
            // the same hour, but only if the air date is
            // today/yesterday, not stale.
            guard airDate > calendar.date(byAdding: .day, value: -2, to: now) ?? now,
                  let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                  let tomorrowAtHour = calendar.date(
                      bySettingHour: notificationHour, minute: 0, second: 0, of: tomorrow
                  ) else { return nil }
            fireDate = tomorrowAtHour
        }

        let content = UNMutableNotificationContent()
        content.title = "حلقة جديدة من \(entry.title)"
        if let number = entry.nextEpisodeNumber {
            content.body = "الحلقة \(number) من «\(entry.title)» نزلت غالبًا. يلا شوفها!"
        } else {
            content.body = "حلقة جديدة من «\(entry.title)» نزلت غالبًا. يلا شوفها!"
        }
        content.sound = .default
        content.categoryIdentifier = nextEpisodeCategoryId
        content.userInfo = [
            "entryId": entry.id.uuidString,
            "stremioURL": StremioDeepLink.url(for: entry).absoluteString
        ]

        return (fireDate, makeRequest(
            identifier: "anitr.next.\(entry.id.uuidString)",
            content: content,
            fireDate: fireDate,
            calendar: calendar
        ))
    }

    /// "Forgot this anime?" nudge for a watching entry, `staleDays`
    /// after its last activity at `notificationHour` local. If
    /// that moment already passed, it fires tomorrow at the same
    /// hour instead of immediately.
    private static func staleRequest(
        for entry: AnimeEntry,
        now: Date,
        calendar: Calendar,
        staleDays: Int,
        notificationHour: Int
    ) -> (fireDate: Date, request: UNNotificationRequest)? {
        guard staleDays > 0,
              !entry.isHiddenFromTracking,
              entry.status == .watching,
              let lastActivity = entry.lastActivityDate,
              let dueDay = calendar.date(byAdding: .day, value: staleDays, to: lastActivity),
              var fireDate = calendar.date(
                  bySettingHour: notificationHour, minute: 0, second: 0, of: dueDay
              ) else { return nil }

        if fireDate <= now {
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                  let tomorrowAtHour = calendar.date(
                      bySettingHour: notificationHour, minute: 0, second: 0, of: tomorrow
                  ) else { return nil }
            fireDate = tomorrowAtHour
        }

        let content = UNMutableNotificationContent()
        content.title = "نسيت أنمي؟"
        if let next = entry.nextEpisodeToWatch {
            content.body = "مرّت فترة منذ آخر مشاهدة لـ«\(entry.title)». أكمل من الحلقة \(next)؟"
        } else {
            content.body = "مرّت فترة منذ آخر مشاهدة لـ«\(entry.title)». ترجع له؟"
        }
        content.sound = .default
        content.userInfo = ["entryId": entry.id.uuidString]

        return (fireDate, makeRequest(
            identifier: "anitr.stale.\(entry.id.uuidString)",
            content: content,
            fireDate: fireDate,
            calendar: calendar
        ))
    }

    /// Free Apple ID signing expires after 7 days. This reminder
    /// fires 6 days after the most recent refresh (app open, sync or
    /// background run all rebuild notifications), so it only reaches
    /// the user when the app has not been opened for 6 days — about
    /// a day before the signature lapses. Stable identifier, so
    /// every refresh replaces the previous one instead of stacking.
    private static func signingRenewalRequest(
        now: Date,
        calendar: Calendar
    ) -> (fireDate: Date, request: UNNotificationRequest) {
        let fireDate = now.addingTimeInterval(6 * 24 * 60 * 60)
        let content = UNMutableNotificationContent()
        content.title = "جدّد توقيع Anitr"
        content.body = "باقي يوم تقريبًا على انتهاء توقيع SideStore (7 أيام بحساب مجاني). افتح SideStore وجدّد التوقيع عشان ما يوقف التطبيق."
        content.sound = .default
        return (fireDate, makeRequest(
            identifier: "anitr.signing.renewal",
            content: content,
            fireDate: fireDate,
            calendar: calendar
        ))
    }

    private static func makeRequest(
        identifier: String,
        content: UNMutableNotificationContent,
        fireDate: Date,
        calendar: Calendar
    ) -> UNNotificationRequest {
        let components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: fireDate
        )
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: components,
            repeats: false
        )
        return UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: trigger
        )
    }
}

/// Notification delegate: presents alerts in the foreground and
/// routes the «تراجع» action of a tracked-episode alert to
/// `onUndoTracked` (installed by Store).
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    var onUndoTracked: ((UUID, Int) -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }
        if response.actionIdentifier == NotificationService.playStremioActionId {
            let info = response.notification.request.content.userInfo
            if let raw = info["stremioURL"] as? String,
               let url = URL(string: raw) {
                DispatchQueue.main.async {
                    UIApplication.shared.open(url)
                }
            }
            return
        }
        guard response.actionIdentifier == NotificationService.undoTrackedActionId else { return }
        let userInfo = response.notification.request.content.userInfo
        guard let entryIdString = userInfo["entryId"] as? String,
              let entryId = UUID(uuidString: entryIdString) else { return }
        let episode: Int?
        if let number = userInfo["episode"] as? NSNumber {
            episode = number.intValue
        } else if let value = userInfo["episode"] as? Int {
            episode = value
        } else if let value = userInfo["episode"] as? String {
            episode = Int(value)
        } else {
            episode = nil
        }
        guard let episode, episode > 0 else { return }
        onUndoTracked?(entryId, episode)
    }
}
