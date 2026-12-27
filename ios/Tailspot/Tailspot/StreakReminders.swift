//
//  StreakReminders.swift
//  Tailspot
//
//  Streak-protection reminders: at most ONE pending local notification at
//  any time, scheduled for the next evening on which a missing catch would
//  break a live streak. Local UserNotifications only — no push, no server
//  awareness, no capability or Info.plist string required.
//
//  Architecture mirrors the repo's planner convention (GuessScheduler):
//  a pure, clock-injected decision function carries ALL the guardrails and
//  is exhaustively unit-tested; a thin MainActor scheduler applies the
//  decision to the system notification center. The scheduler is invoked at
//  every point the right answer can change — after a catch, on foreground,
//  on a timezone change, and on the Settings toggle — and each run REPLACES
//  whatever was pending (single request identifier), so stale state
//  self-heals on the next trigger rather than needing a synchronous write.
//
//  Foreground policy (Noah, 2026-08-19): the nudge is SUPPRESSED while the
//  viewfinder is frontmost — if you are pointing the camera at the sky, a
//  banner telling you to go catch a plane is the app arguing with itself —
//  and PRESENTED anywhere else in the app, where you might genuinely not
//  have noticed the hour. `foregroundPresentation` holds that rule as a
//  pure function; the delegate only supplies the signal.
//
//  Guardrails, all structural:
//  - Streaks below `minimumStreak` schedule nothing (the reminder only
//    ever protects a live streak, never conjures one).
//  - A broken or absent streak schedules nothing — a lapsed user is NEVER
//    nagged, because a reminder only exists while a streak is alive.
//  - One nudge per day at most: the pending slot is singular, and a
//    same-day reminder is only ever scheduled for a FUTURE reminder hour
//    (a post-hour recompute schedules nothing today — it can't know
//    whether today's catch will happen, so tomorrow stays unscheduled too
//    until a catch or the next foreground decides).
//  - Catching before the reminder hour replaces today's pending nudge with
//    tomorrow's; the delivered copy (if any) is also retired from
//    Notification Center.
//

import Foundation
import SwiftData
import UserNotifications
import UIKit
import os

nonisolated enum StreakReminders {
    /// The single notification identifier — pending and delivered alike.
    /// Remove-then-add on this one id is what makes the slot singular.
    static let notificationId = "tailspot.streak.reminder"
    /// Settings toggle, default ON (`@AppStorage` reads absent as true via
    /// the registered default in `StreakReminderCenter.remindersEnabled`).
    static let enabledKey = "tailspot.streak.remindersEnabled"
    /// One-shot latch for the in-camera permission pre-prompt. Set when the
    /// prompt is shown (any outcome) and by a Settings-initiated request —
    /// the first ask never repeats. A "Not now" decliner gets exactly one
    /// re-offer later (`reoffer`, 2026-10-23); otherwise recovery is the
    /// Settings row.
    static let permissionAskedKey = "tailspot.streak.permissionAsked"
    /// Set when the user taps "Not now" on the pre-prompt (and, once, by
    /// `StreakReminderCenter.migrateDeclinersIfNeeded` for people who
    /// declined before this key existed). Makes them eligible for the one
    /// re-offer; `permissionAskedKey` stays set, so the FIRST ask never
    /// fires again.
    static let permissionDeclinedKey = "tailspot.streak.permissionDeclined"
    /// The `Streaks.dayKey` of that "Not now" tap. The re-offer never lands
    /// on the same day as the decline: a new spotter's first catch, a look
    /// at the (default) Week board and a second catch can all happen within
    /// minutes, and "Not now" shouldn't be re-asked that fast. Absent for
    /// migrated earlier decliners, who declined on some earlier build.
    static let permissionDeclinedDayKey = "tailspot.streak.permissionDeclinedDay"
    /// The one re-offer has been shown. Latched at presentation, never
    /// cleared, so it can't repeat.
    static let reofferUsedKey = "tailspot.streak.reofferUsed"
    /// When the re-offer was shown (a Date), for the 20-second separation
    /// from the App Store review ask.
    static let reofferShownAtKey = "tailspot.streak.reofferShownAt"
    /// The one-time decliner migration has run on this install.
    static let declineMigrationKey = "tailspot.streak.declineMigration.v1"
    /// Last `StreakTelemetry.scheduledStamp` fired — `sync` re-arms the same
    /// request many times a day, and only a changed stamp is worth an event.
    static let scheduledTelemetryKey = "tailspot.streak.telemetry.scheduled"
    /// Local dayKey of the last reported delivery, shared by the delegate's
    /// foreground fire and the delivered-list scan so a delivery is counted
    /// once no matter which path sees it first.
    static let deliveredTelemetryKey = "tailspot.streak.telemetry.delivered"
    /// Fixed early-evening reminder hour (local). Not a setting in v1.
    /// 17, not 18 (Noah, 2026-08-25): 5pm leaves a full daylight-ish hour
    /// more to act on the nudge before the evening swallows it.
    static let reminderHour = 17
    #if DEBUG
    /// `userInfo` marker set only by `debugFireReminder` (the wrench panel's
    /// 🔔 Fire until that button was removed 2026-12-25), so the
    /// delegate can present it even on the camera. Never set on the real
    /// scheduled request.
    static let debugBypassKey = "tailspot.debug.bypassForegroundRule"
    /// A SEPARATE identifier for the debug fire. Sharing `notificationId`
    /// meant the next `sync()` — which runs on every foreground and clears
    /// that slot — silently deleted the pending test notification, so
    /// backgrounding the app to watch for the banner and coming straight
    /// back is exactly what stopped it arriving. Its own slot can't collide.
    static let debugNotificationId = "tailspot.streak.reminder.debug"
    #endif

    /// Identifiers the delegate answers for.
    static func isStreakReminder(_ identifier: String) -> Bool {
        #if DEBUG
        return identifier == notificationId || identifier == debugNotificationId
        #else
        return identifier == notificationId
        #endif
    }
    /// The smallest streak worth protecting — also the reveal-chip and
    /// permission-ask threshold, so the three surfaces agree on when a
    /// streak "exists". ONE (Noah, 2026-08-25, superseding his 2026-08-19
    /// call of two): a single catch day already IS a streak worth keeping
    /// alive — the first field day ended with no nudge and the streak
    /// quietly at risk. Means the chip shows from the first catch and the
    /// permission ask lands on the first reveal. Scope R2/AE2 re-amended.
    static let minimumStreak = 1

    enum Decision: Equatable, Sendable {
        /// Schedule the one reminder for `dayKey` at `reminderHour` local,
        /// telling the user a `streakAtStake`-day streak ends that midnight.
        case schedule(dayKey: String, streakAtStake: Int)
        /// Ensure nothing is pending.
        case cancel
    }

    /// The whole guardrail matrix, pure. `days` is the catch-day set from
    /// `Streaks.daySet`; `now` and `timeZone` are injected so every case is
    /// testable at a fixed clock.
    static func decision(
        days: Set<String>,
        covered: Set<String> = [],
        now: Date,
        timeZone: TimeZone = .current,
        enabled: Bool,
        authorized: Bool
    ) -> Decision {
        guard enabled, authorized else { return .cancel }
        let todayKey = Streaks.dayKey(for: now, timeZone: timeZone)
        let current = Streaks.currentStreak(days: days, todayKey: todayKey, covered: covered)
        guard current >= minimumStreak else { return .cancel }
        if days.contains(todayKey) || covered.contains(todayKey) {
            // Today is safe (caught, or a forgiven day) — protect the
            // streak's continuation on the next day that needs a catch.
            // (By that evening, "streak through yesterday" == today's
            // `current`, so the stake reads correctly when it fires.)
            var next = Streaks.key(byAdding: 1, to: todayKey)
            while let day = next, covered.contains(day) {
                next = Streaks.key(byAdding: 1, to: day)
            }
            guard let next else { return .cancel }
            return .schedule(dayKey: next, streakAtStake: current)
        }
        // Live streak through yesterday, nothing today: nudge this evening —
        // but only while the reminder hour is still ahead (a past calendar
        // trigger would never fire; scheduling tomorrow instead would nag a
        // possibly-already-broken streak).
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard cal.component(.hour, from: now) < reminderHour else { return .cancel }
        return .schedule(dayKey: todayKey, streakAtStake: current)
    }

    /// Pre-prompt eligibility, pure: streak worth protecting, reminders not
    /// muted, never asked before, and the system prompt still available.
    static func shouldOfferAsk(
        currentStreak: Int,
        enabled: Bool,
        alreadyAsked: Bool,
        authStatusIsNotDetermined: Bool
    ) -> Bool {
        currentStreak >= minimumStreak && enabled && !alreadyAsked && authStatusIsNotDetermined
    }

    // MARK: Re-offer (Noah, 2026-10-23)

    /// The streak that earns a decliner the re-offer.
    static let reofferStreak = 3

    /// The re-offer and the App Store review ask never land within this
    /// many seconds of each other, in either order.
    static let promptSeparationSeconds: TimeInterval = 20

    /// What earned the re-offer. Raw values are the telemetry `trigger`.
    enum ReofferTrigger: String, Sendable {
        case streak = "streak_3_day"
        case weeklyBoard = "weekly_board"
    }

    /// A re-offer that may be shown. `routesToSettings` is true when iOS
    /// itself said no: `requestAuthorization` would return instantly
    /// without a dialog, so the only honest action is iOS Settings (the
    /// same escape hatch as the Settings REMINDERS row).
    struct Reoffer: Equatable, Sendable {
        let trigger: ReofferTrigger
        let routesToSettings: Bool
    }

    /// One pre-prompt presentation: the streak the card quotes, plus the
    /// re-offer details when this isn't the first ask.
    struct Offer: Equatable, Sendable {
        let days: Int
        var reoffer: Reoffer? = nil
    }

    /// Re-offer eligibility, pure. Only for people who said "Not now" on
    /// the pre-prompt, at most once ever, never on the day they said it,
    /// never while reminders are muted, and only when there's something to
    /// offer (iOS hasn't granted).
    /// Trigger is whichever came first: a weekly-board placement is latched
    /// when the leaderboard reports it, so if it's already set it predates
    /// this catch; otherwise a 3-day streak.
    static func reoffer(
        currentStreak: Int,
        placedOnWeeklyBoard: Bool,
        enabled: Bool,
        declined: Bool,
        reofferUsed: Bool,
        authStatus: UNAuthorizationStatus,
        declinedToday: Bool = false
    ) -> Reoffer? {
        guard enabled, declined, !reofferUsed, !declinedToday else { return nil }
        let routesToSettings: Bool
        switch authStatus {
        case .notDetermined: routesToSettings = false
        case .denied: routesToSettings = true
        // Authorized, provisional, ephemeral: nothing to offer.
        default: return nil
        }
        if placedOnWeeklyBoard {
            return Reoffer(trigger: .weeklyBoard, routesToSettings: routesToSettings)
        }
        if currentStreak >= reofferStreak {
            return Reoffer(trigger: .streak, routesToSettings: routesToSettings)
        }
        return nil
    }

    /// True when `other` (the other prompt's timestamp) is absent or at
    /// least `promptSeparationSeconds` away from `now`, either side.
    static func isSeparated(now: Date, from other: Date?) -> Bool {
        guard let other else { return true }
        return abs(now.timeIntervalSince(other)) >= promptSeparationSeconds
    }

    /// The one-time migration's rule: someone the app asked (the latch is
    /// set) whom iOS never asked can only have tapped "Not now" (or killed
    /// the app on the card). "Notify me", the Settings toggles and the
    /// challenge scheduler all go on to the system dialog, which moves the
    /// status off `.notDetermined`.
    static func isLegacyDecliner(asked: Bool, authStatus: UNAuthorizationStatus) -> Bool {
        asked && authStatus == .notDetermined
    }

    /// Foreground presentation policy, pure. Empty options = iOS suppresses
    /// the banner silently, which is right ONLY on the camera: the reminder
    /// asks for exactly what the user is already doing. In the Hangar, the
    /// Profile or Settings there is no such contradiction, so it presents.
    static func foregroundPresentation(cameraFrontmost: Bool) -> UNNotificationPresentationOptions {
        cameraFrontmost ? [] : [.banner, .sound]
    }

    /// The toast line shown over the viewfinder after a reminder tap — the
    /// user arrived here on purpose, so restate the stake rather than
    /// dropping them on a bare camera.
    static func tapToastLine(streakAtStake: Int?) -> String {
        guard let streakAtStake else { return "Streak at risk — catch one before midnight" }
        return "\(streakAtStake)-day streak — catch one before midnight"
    }

    // MARK: Notification copy (dried voice)

    static func title(streakAtStake: Int) -> String {
        "Streak on the line"
    }

    static func body(streakAtStake: Int) -> String {
        "Your \(streakAtStake)-day catch streak ends at midnight. One plane keeps it alive."
    }

    /// Calendar-trigger components for `dayKey` at `reminderHour`. Full
    /// y/m/d so the trigger names ONE specific evening (hour-only components
    /// would fire on the next matching hour, wrong day included). No
    /// `timeZone`: the trigger floats with the device's zone, matching the
    /// frozen-label model.
    static func triggerComponents(dayKey: String) -> DateComponents? {
        let parts = dayKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var comps = DateComponents()
        comps.year = parts[0]
        comps.month = parts[1]
        comps.day = parts[2]
        comps.hour = reminderHour
        return comps
    }
}

// MARK: - Scheduler + delegate

/// App→view channel for the reminder-tap toast line. `ContentView` observes
/// it, shows the line in the shared top-toast slot, and clears it. It exists
/// because the delegate is app-level while the toast slot is view-private.
@MainActor
@Observable
final class StreakToastRelay {
    var streakLine: String?
}

/// Applies `StreakReminders.decision` to the system notification center, and
/// receives the reminder's foreground delivery and tap (delegate assigned in
/// `TailspotApp.init` so a cold-start tap is caught).
final class StreakReminderCenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = StreakReminderCenter()

    /// The tap→toast channel, handed over by `TailspotApp` at launch.
    @MainActor var toastRelay: StreakToastRelay?

    /// The app-wide Challenges model, handed over by `TailspotApp` at launch
    /// (in `init`, before launch finishes, because a COLD-START tap on a
    /// challenge notification arrives before any view exists). `weak` because
    /// the App owns the model; this is a delivery address, not ownership.
    ///
    /// It lives on the streak center rather than a second delegate because
    /// iOS allows exactly ONE `UNUserNotificationCenterDelegate` per process,
    /// and this type already holds it.
    @MainActor weak var challenges: ChallengesModel?

    /// The Settings toggle, absent-means-on.
    var remindersEnabled: Bool {
        UserDefaults.standard.object(forKey: StreakReminders.enabledKey) as? Bool ?? true
    }

    /// The week the Monday recap reminder would report as of `now`, which
    /// is the one week the Hangar facts need counts for.
    private static func recapWeekStart(now: Date) -> String? {
        WeeklyRecapReminder.target(now: now, timeZone: .current)?.weekStart
    }

    /// Re-plan from the saved Hangar (foreground / post-catch / timezone /
    /// Settings triggers). The Hangar is read on a background context, so
    /// this costs the main thread nothing however many catches there are;
    /// it used to be a full main-thread fetch per call, three per
    /// foreground. Callers after a catch call this after the save.
    func sync(context: ModelContext, now: Date = Date()) async {
        let facts = await HangarBackgroundWork.reminderFacts(
            in: context.container, weekStartKey: Self.recapWeekStart(now: now))
        await sync(facts: facts, now: now)
    }

    /// For a caller already holding rows. The rows are read here, before
    /// the first suspension, and not again.
    func sync(catches: [Catch], now: Date = Date()) async {
        let facts = HangarBackgroundWork.reminderFacts(
            rows: catches, weekStartKey: Self.recapWeekStart(now: now), timeZone: .current)
        await sync(facts: facts, now: now)
    }

    /// Recompute the decision and make the notification center match it.
    func sync(facts: HangarBackgroundWork.ReminderFacts, now: Date = Date()) async {
        let center = UNUserNotificationCenter.current()
        // Before the slot is cleared below: a reminder that fired while the
        // app was backgrounded ran no app code, so its delivered copy in
        // Notification Center is the only evidence it happened. Report it
        // now or lose it to the retire.
        await reportBackgroundDeliveryIfNeeded(center: center)
        let settings = await center.notificationSettings()
        let authorized = settings.authorizationStatus == .authorized
        // `daySet` is the one funnel the debug streak override is applied at, so
        // the planner sees a forced streak without needing to know it exists.
        let days = Streaks.daySet(realDays: facts.realDays)
        let decision = StreakReminders.decision(
            days: days, covered: Streaks.coveredDays(), now: now,
            enabled: remindersEnabled, authorized: authorized
        )
        // Replace-not-accumulate: clear the singular slot first. The
        // delivered copy is retired too — once the user has caught (or
        // muted, or lapsed), a stale nudge sitting in Notification Center
        // is a false statement.
        // The Monday weekly-recap notification re-plans on the same
        // triggers (catch, foreground, timezone, Settings).
        await WeeklyRecapReminderScheduler.sync(
            facts: facts, now: now, center: center, authorized: authorized)
        center.removePendingNotificationRequests(withIdentifiers: [StreakReminders.notificationId])
        center.removeDeliveredNotifications(withIdentifiers: [StreakReminders.notificationId])
        guard case let .schedule(dayKey, streak) = decision,
              let comps = StreakReminders.triggerComponents(dayKey: dayKey) else {
            return
        }
        let request = UNNotificationRequest(
            identifier: StreakReminders.notificationId,
            content: Self.content(streakAtStake: streak),
            trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        )
        do {
            try await center.add(request)
            Log.ui.notice("Streak reminder scheduled: \(dayKey, privacy: .public) \(StreakReminders.reminderHour, privacy: .public):00, streak \(streak, privacy: .public)")
            let stamp = StreakTelemetry.scheduledStamp(dayKey: dayKey, streakDays: streak)
            if UserDefaults.standard.string(forKey: StreakReminders.scheduledTelemetryKey) != stamp {
                UserDefaults.standard.set(stamp, forKey: StreakReminders.scheduledTelemetryKey)
                StreakTelemetry.fireReminderScheduled(dayKey: dayKey, streakDays: streak)
            }
        } catch {
            Log.ui.error("Streak reminder scheduling failed: \(error, privacy: .public)")
        }
    }

    /// One `streak_reminder_delivered` per local day, background half: if
    /// the real reminder is sitting in Notification Center, it was
    /// delivered while the app wasn't running. The delegate's foreground
    /// fire shares the same dayKey stamp, so double-counting is structural
    /// nonsense either way round. Debug fires have their own identifier
    /// and are deliberately invisible here.
    private func reportBackgroundDeliveryIfNeeded(center: UNUserNotificationCenter) async {
        let delivered = await center.deliveredNotifications()
        guard let note = delivered.first(
            where: { $0.request.identifier == StreakReminders.notificationId }
        ) else { return }
        let dayKey = Streaks.dayKey(for: note.date)
        guard UserDefaults.standard.string(
            forKey: StreakReminders.deliveredTelemetryKey) != dayKey else { return }
        UserDefaults.standard.set(dayKey, forKey: StreakReminders.deliveredTelemetryKey)
        StreakTelemetry.fireReminderDelivered(
            streakDays: note.request.content.userInfo["streak"] as? Int,
            foreground: false,
            presented: true
        )
    }

    /// Fire the system permission prompt (from the pre-prompt's accept or
    /// the Settings toggle) and report the outcome through the standard
    /// activation event.
    /// The reminder's notification content. One builder so the scheduled
    /// request and the debug fire below can never drift apart.
    private static func content(streakAtStake streak: Int) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = StreakReminders.title(streakAtStake: streak)
        content.body = StreakReminders.body(streakAtStake: streak)
        content.sound = .default
        content.interruptionLevel = .active
        // Carried so the tap toast can restate the stake without re-deriving
        // a streak that may have moved on since the request was scheduled.
        content.userInfo = ["streak": streak]
        return content
    }

    func requestPermission() async -> Bool {
        UserDefaults.standard.set(true, forKey: StreakReminders.permissionAskedKey)
        let granted = (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound])) ?? false
        ActivationTelemetry.firePermissionOutcome(permission: "notifications", granted: granted)
        return granted
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// One-time, on the first foreground of the build that introduced the
    /// re-offer: mark people who already said "Not now" as decliners so
    /// they're eligible for the one re-offer. It does NOT clear
    /// `permissionAskedKey`; clearing it would make the first ask fire on
    /// their very next reveal instead of waiting for an earned moment.
    func migrateDeclinersIfNeeded(defaults: UserDefaults = .standard) async {
        guard !defaults.bool(forKey: StreakReminders.declineMigrationKey) else { return }
        let status = await authorizationStatus()
        if StreakReminders.isLegacyDecliner(
            asked: defaults.bool(forKey: StreakReminders.permissionAskedKey),
            authStatus: status
        ) {
            defaults.set(true, forKey: StreakReminders.permissionDeclinedKey)
            Log.ui.notice("Streak ask: marked an earlier \"Not now\" eligible for the re-offer")
        }
        defaults.set(true, forKey: StreakReminders.declineMigrationKey)
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Delivered while the app is in the foreground. Suppressed on the
    /// camera, presented everywhere else — the rule lives in
    /// `StreakReminders.foregroundPresentation`; this only reads the signal.
    ///
    /// "Camera frontmost" is asked of UIKit rather than mirrored out of
    /// `ContentView`: every surface that covers the viewfinder (the Hangar,
    /// the Profile, both reveal covers, the replay sheet) is presented as a
    /// child of the root controller, so `presentedViewController == nil` IS
    /// the question, and reading it here keeps a state mirror — and another
    /// modifier link — out of `body` (the type-check budget, PR #184).
    ///
    /// MainActor (implicit, via the project's default isolation) on purpose,
    /// NOT `nonisolated`: UIKit runs snapshot/state-restoration bookkeeping
    /// inside the completion callback these async witnesses complete into,
    /// and asserts if that lands off the main thread. A `nonisolated`
    /// witness completes on the concurrency pool — the cold-start tap
    /// crashed there every time (SIGABRT, 2026-08-28 field test). Isolating
    /// the witness makes the generated thunk hop to the main actor first,
    /// so UIKit's completion runs on main. Same reasoning for `didReceive`.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        if notification.request.identifier == WeeklyRecapReminder.notificationId {
            // Same never-cover-the-viewfinder rule as the streak nudge.
            return StreakReminders.foregroundPresentation(cameraFrontmost: Self.cameraIsFrontmost())
        }
        guard StreakReminders.isStreakReminder(notification.request.identifier) else {
            // Challenge notifications — local reminders AND the backend's
            // remote pushes — obey the same never-cover-the-viewfinder rule
            // as the streak nudge. Everything else presents normally.
            if let options = ChallengeNotificationRouting.foregroundPresentation(
                identifier: notification.request.identifier,
                userInfo: notification.request.content.userInfo,
                cameraFrontmost: Self.cameraIsFrontmost()
            ) {
                return options
            }
            return [.banner, .sound]
        }
        #if DEBUG
        // The debug fire was a wrench button ON the camera, which is the one place
        // the rule below deliberately shows nothing — so a debug fire that
        // obeyed it would look exactly like a broken notification. Debug
        // requests carry a marker and always present; the real scheduled
        // path below is untouched.
        if notification.request.content.userInfo[StreakReminders.debugBypassKey] != nil {
            Self.lastForegroundDecision = "presented (debug bypass)"
            return [.banner, .sound]
        }
        #endif
        let onCamera = Self.cameraIsFrontmost()
        let options = StreakReminders.foregroundPresentation(cameraFrontmost: onCamera)
        // The foreground half of `streak_reminder_delivered`, on the shared
        // per-day stamp: `presented` false means the camera rule silenced
        // the banner — delivered and suppressed are different facts, and
        // conflating them is exactly the ambiguity this event exists to end.
        let dayKey = Streaks.dayKey(for: Date())
        if UserDefaults.standard.string(
            forKey: StreakReminders.deliveredTelemetryKey) != dayKey {
            UserDefaults.standard.set(dayKey, forKey: StreakReminders.deliveredTelemetryKey)
            StreakTelemetry.fireReminderDelivered(
                streakDays: notification.request.content.userInfo["streak"] as? Int,
                foreground: true,
                presented: !onCamera
            )
        }
        #if DEBUG
        // Make the invisible visible: without this, "correctly suppressed"
        // and "never arrived" are the same observation.
        Self.lastForegroundDecision = onCamera ? "suppressed (on camera)" : "banner shown"
        #endif
        Log.ui.notice("Streak reminder foreground: onCamera=\(onCamera, privacy: .public)")
        return options
    }

    #if DEBUG
    /// What the delegate did with the most recent foreground delivery, for
    /// `debugStatusLine`.
    @MainActor static var lastForegroundDecision: String?
    #endif

    /// True when nothing is covering the viewfinder.
    @MainActor
    private static func cameraIsFrontmost() -> Bool {
        let root = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController
        // No window at all (backgrounded mid-flight) counts as "not on the
        // camera": presenting is the recoverable side of the guess.
        guard let root else { return false }
        return root.presentedViewController == nil
    }

    /// Reminder tapped → the app opens to the camera (its root), so there is
    /// nothing to route: record that the nudge worked, and hand the toast
    /// line to the view so the user lands with the stake restated instead of
    /// on a bare viewfinder. MainActor like `willPresent` above — the
    /// `nonisolated` witness this replaced crashed UIKit's completion.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        if response.notification.request.identifier == WeeklyRecapReminder.notificationId {
            Log.ui.notice("Weekly recap notification tapped")
            WeeklyRecapRelay.shared.pendingOpen = true
            return
        }
        guard StreakReminders.isStreakReminder(response.notification.request.identifier) else {
            // A challenge notification (local or remote) opens that
            // challenge's detail. Everything else is not ours.
            if let route = ChallengeNotificationRouting.route(
                identifier: response.notification.request.identifier,
                userInfo: response.notification.request.content.userInfo
            ) {
                Analytics.capture(ChallengeNotificationRouting.openedEvent, [
                    "challenge_id": .string(route.challengeId),
                    "moment": .string(route.moment),
                ])
                Log.ui.notice("Challenge notification tapped: \(route.moment, privacy: .public)")
                challenges?.openChallenge(id: route.challengeId)
            }
            return
        }
        let streak = response.notification.request.content.userInfo["streak"] as? Int
        // A tap is also proof of delivery — and tapping REMOVES the copy
        // from Notification Center, so the delivered-list scan at the next
        // sync finds nothing. Without this stamp the happiest path
        // (delivered → tapped before any foreground run) records opened
        // with no delivered — exactly the 2026-08-28 field-test gap. Real
        // reminders only: a wrench debug fire proves nothing about the
        // scheduled slot, matching the scan's deliberate blindness to it.
        if response.notification.request.identifier == StreakReminders.notificationId {
            let dayKey = Streaks.dayKey(for: response.notification.date)
            if UserDefaults.standard.string(
                forKey: StreakReminders.deliveredTelemetryKey) != dayKey {
                UserDefaults.standard.set(dayKey, forKey: StreakReminders.deliveredTelemetryKey)
                StreakTelemetry.fireReminderDelivered(
                    streakDays: streak, foreground: false, presented: true
                )
            }
        }
        Analytics.capture(
            StreakTelemetry.reminderOpenedEvent,
            streak.map { ["streak": AnalyticsValue.int($0)] } ?? [:]
        )
        toastRelay?.streakLine = StreakReminders.tapToastLine(streakAtStake: streak)
    }
}

#if DEBUG

extension StreakReminderCenter {
    /// Deliver the REAL reminder in `after` seconds. Same identifier, same
    /// content builder, same delegate — only the trigger differs, plus a
    /// `userInfo` marker that lets it through the camera-silence rule (the
    /// button was ON the camera; obeying the rule would make a working
    /// notification look broken).
    ///
    /// Ten seconds, not the reflexive two: it has to be long enough to
    /// background the app or open the Hangar and still catch the delivery.
    func debugFireReminder(streakAtStake: Int, after seconds: TimeInterval = 10) async -> String {
        let center = UNUserNotificationCenter.current()
        var settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = await requestPermission()
            settings = await center.notificationSettings()
        }
        guard settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional else {
            return "\(Self.describe(settings.authorizationStatus)) — allow in iOS Settings"
        }
        // Authorized but alerts off ("Deliver Quietly", or banners disabled)
        // swallows this exactly as silently as a bug would. Say so.
        if settings.alertSetting == .disabled {
            return "authorized but BANNERS OFF — iOS Settings › Notifications"
        }
        await MainActor.run { Self.lastForegroundDecision = nil }
        let content = Self.content(streakAtStake: streakAtStake)
        content.userInfo[StreakReminders.debugBypassKey] = true
        let request = UNNotificationRequest(
            identifier: StreakReminders.debugNotificationId,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        )
        do {
            try await center.add(request)
            Log.ui.notice("DEBUG streak reminder in \(Int(seconds), privacy: .public)s, streak \(streakAtStake, privacy: .public)")
            return "firing in \(Int(seconds))s — Focus/DND will hide it"
        } catch {
            return "failed: \(error.localizedDescription)"
        }
    }

    static func describe(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "not-asked"
        case .denied:        return "DENIED"
        case .authorized:    return "ok"
        case .provisional:   return "provisional"
        case .ephemeral:     return "ephemeral"
        @unknown default:    return "?"
        }
    }

    /// Debug readout: permission state, banner style, what's queued, and
    /// what the delegate did with the last foreground delivery. Every one
    /// of those can silently eat a notification, so all four are printed.
    func debugStatusLine() async -> String {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var parts = [Self.describe(settings.authorizationStatus)]
        if settings.alertSetting == .disabled { parts.append("BANNERS OFF") }
        let pending = await center.pendingNotificationRequests()
            .filter { StreakReminders.isStreakReminder($0.identifier) }
            // Debug fire first — while one is armed it is what you're
            // waiting on, not the real evening slot.
            .sorted { $0.identifier != StreakReminders.notificationId
                      && $1.identifier == StreakReminders.notificationId }
        if let trigger = pending.first?.trigger as? UNCalendarNotificationTrigger,
           let date = trigger.nextTriggerDate() {
            let f = DateFormatter()
            f.dateFormat = "MMM d HH:mm"
            parts.append("queued \(f.string(from: date))")
        } else if let t = pending.first?.trigger as? UNTimeIntervalNotificationTrigger {
            parts.append("queued \(Int(t.timeInterval))s")
        } else {
            parts.append("queued none")
        }
        if let decision = await MainActor.run(body: { Self.lastForegroundDecision }) {
            parts.append(decision)
        }
        return parts.joined(separator: " · ")
    }
}

#endif
