//
//  Streaks.swift
//  Tailspot
//
//  Daily catch-streak engine: "how many consecutive local calendar days
//  has the user caught at least one plane?"
//
//  Three design rules, each load-bearing:
//
//  1. STREAK DAYS ARE FROZEN LABELS, NOT TIMESTAMPS. A catch's streak day
//     is the "yyyy-MM-dd" string of the local calendar day where/when the
//     catch happened, stamped at insert (`Catch.caughtDayKey`). Re-deriving
//     days from `caughtAt` in the CURRENT zone would let a timezone change
//     reshuffle history: a 06:00 catch in Bali (UTC+8) lands on the
//     previous day once the phone re-zones to SFO (UTC-7), silently
//     breaking or forging streaks in flight. Legacy rows written before
//     the field existed fall back to current-zone derivation — accepted,
//     converges as new catches accrue.
//
//  2. DAY ARITHMETIC RUNS IN UTC. Once a day is a zone-free label,
//     "adjacent day" is pure calendar math with no wall-clock component —
//     stepping via a fixed UTC calendar at NOON makes it immune to DST
//     (a 23/25-hour local day is still exactly one label) and to any
//     current-zone weirdness. The current timezone matters in exactly one
//     place: producing TODAY's key.
//
//  3. ROWS ARE THE WHOLE TRUTH, BECAUSE THE DUPLICATE RULE NARROWED.
//     This engine ships alongside the v1.1 duplicate rule (scope R11/R12,
//     `Catch.isDuplicate`): a sighting is a duplicate only for the same
//     airframe under the same callsign on the same local day. So the first
//     catch of any airframe on any day always writes a row, and a day with
//     a catch action is exactly a day with a `Catch` row. Under the OLD
//     lifetime-per-airframe gate that was false — a regular spotter's sky
//     repeats tails constantly, so a day of familiar planes recorded
//     nothing and would have silently broken the streak. Order matters:
//     if the narrowed rule is ever reverted, this engine needs a
//     side-channel record of catch actions again.
//

import Foundation

nonisolated enum Streaks {

    // MARK: - Frozen day keys

    /// Fixed UTC calendar for key↔date conversion and day stepping. UTC is
    /// arbitrary but must be fixed: keys are zone-free labels, so stepping
    /// them in a DST-observing zone could double- or zero-count a label.
    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// The "yyyy-MM-dd" label for the calendar day `date` falls on in
    /// `timeZone` (default: the device's current zone).
    static func dayKey(for date: Date, timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The streak day a stored catch belongs to: the frozen insert-time key
    /// when present (rule 1 above), else derived from `caughtAt` in
    /// `timeZone` for legacy rows.
    static func dayKey(for c: Catch, timeZone: TimeZone = .current) -> String {
        c.caughtDayKey ?? dayKey(for: c.caughtAt, timeZone: timeZone)
    }

    /// What a catch COUNT counts: one plane on one day (Noah, 2026-12-26).
    /// The same plane on a later day is another catch; two rows for it on
    /// one day (it came back under a new flight number) are one. Every
    /// "N catches" in the app and on the server follows this. The server
    /// has no day key, so it uses the observer's solar day
    /// (backend/src/catches/catchDay.ts).
    static func catchKey(for c: Catch, timeZone: TimeZone = .current) -> String {
        "\(c.icao24.lowercased())|\(dayKey(for: c, timeZone: timeZone))"
    }

    /// The number of catches in `catches`, by `catchKey`.
    static func catchCount(_ catches: [Catch], timeZone: TimeZone = .current) -> Int {
        var seen = Set<String>()
        for c in catches { seen.insert(catchKey(for: c, timeZone: timeZone)) }
        return seen.count
    }

    /// The distinct set of streak days for a Hangar. The ONE owner of day
    /// bucketing — the Profile card, the reveal chip, the reminder planner
    /// and the secret streak trophy all read sets built here, so they can
    /// never disagree about what "consecutive days" means.
    /// The day set from rows ONLY, never the debug override. Telemetry uses
    /// this: `streak_extended` is a fact about the user that lands in
    /// PostHog forever, and a debug-forced streak must not be able to
    /// write one.
    static func realDaySet(
        catches: [Catch],
        timeZone: TimeZone = .current
    ) -> Set<String> {
        var days = Set<String>()
        for c in catches { days.insert(dayKey(for: c, timeZone: timeZone)) }
        return days
    }

    static func daySet(
        catches: [Catch],
        timeZone: TimeZone = .current
    ) -> Set<String> {
        #if DEBUG
        // The Debug streak override (see `StreakDebug`). It is
        // applied HERE, at the one funnel every display reader shares, and
        // not inside `summary` — that is the bug from 2026-08-21: the
        // Profile went through `summary` and saw the forced 12, the catch
        // reveal called `currentStreak` directly and saw the real 26, and
        // the app confidently showed two different streaks minutes apart.
        // A debug seam that only some readers honour is worse than none.
        if let forced = StreakDebug.override {
            return StreakDebug.syntheticDays(for: forced, timeZone: timeZone)
        }
        #endif
        return realDaySet(catches: catches, timeZone: timeZone)
    }

    /// The same funnel for a caller that already has the real day set
    /// (computed off the main thread, see `HangarBackgroundWork`): the
    /// debug override still wins, so a forced streak reaches the reminder
    /// planner whichever way the days were gathered.
    static func daySet(realDays: Set<String>, timeZone: TimeZone = .current) -> Set<String> {
        #if DEBUG
        if let forced = StreakDebug.override {
            return StreakDebug.syntheticDays(for: forced, timeZone: timeZone)
        }
        #endif
        return realDays
    }

    // MARK: - Key arithmetic (UTC — rule 2 above)

    /// A key's anchor Date: NOON UTC on that day, so a ±1-day step can
    /// never straddle a boundary. nil for a malformed key.
    private static func anchorDate(fromKey key: String) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        var comps = DateComponents()
        comps.year = y; comps.month = m; comps.day = d; comps.hour = 12
        return utc.date(from: comps)
    }

    /// The key `delta` calendar days away from `key`, or nil for a
    /// malformed input (malformed keys simply never chain).
    static func key(byAdding delta: Int, to key: String) -> String? {
        guard let date = anchorDate(fromKey: key),
              let shifted = utc.date(byAdding: .day, value: delta, to: date) else { return nil }
        let c = utc.dateComponents([.year, .month, .day], from: shifted)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// "Tuesday" for a key, or "yesterday" when it is the day before
    /// `todayKey` — how a covered day is named to the user.
    static func dayPhrase(forKey key: String, todayKey: String) -> String {
        if self.key(byAdding: -1, to: todayKey) == key { return "yesterday" }
        if key == todayKey { return "today" }
        guard let date = anchorDate(fromKey: key) else { return key }
        let f = DateFormatter()
        f.calendar = utc
        f.timeZone = utc.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEEE"
        return f.string(from: date)
    }

    // MARK: - Streak metrics

    /// The LIVE run of catch-days ending at `todayKey` or the day before.
    /// Grace semantics: a streak "reads through yesterday" — it only drops
    /// to 0 after a FULL local day passes with no catch. (Showing 0 at
    /// 00:01 after a 12-day run reads as data loss, and the evening nudge
    /// would be nonsense if the streak it protects were already displayed
    /// as dead.)
    ///
    /// `covered` days (operator-forgiven days, see StreakCover.swift)
    /// BRIDGE the run without adding to it: a 12-day
    /// streak with one covered day is still 12, and 13 after the next
    /// catch. Every counted day is a real catch.
    static func currentStreak(
        days: Set<String>, todayKey: String, covered: Set<String> = []
    ) -> Int {
        // Today counts if caught; if not it is still open, covered or not.
        var run = days.contains(todayKey) ? 1 : 0
        var cursor = todayKey
        while let prev = key(byAdding: -1, to: cursor) {
            if days.contains(prev) {
                run += 1
            } else if !covered.contains(prev) {
                break
            }
            cursor = prev
        }
        return run
    }

    /// The most catch-days in any unbroken run, where `covered` days hold a
    /// run together without counting. Lexicographic order of "yyyy-MM-dd"
    /// keys IS chronological order, so a single sorted pass suffices.
    static func longestStreak(days: Set<String>, covered: Set<String> = []) -> Int {
        var best = 0
        var run = 0
        var previous: String?
        for day in days.union(covered).sorted() {
            if let previous, key(byAdding: 1, to: previous) != day { run = 0 }
            if days.contains(day) {
                run += 1
                best = max(best, run)
            }
            previous = day
        }
        return best
    }

    /// The covered-day set every DISPLAY reader shares, for the same reason
    /// `daySet` is one funnel: two readers bridging different days would
    /// show two different streaks. A debug-forced streak is synthetic, so
    /// nothing real bridges it.
    static func coveredDays() -> Set<String> {
        #if DEBUG
        if StreakDebug.override != nil { return [] }
        #endif
        return StreakCoverStore.coveredDays()
    }

    /// Everything a streak display needs, computed in one pass.
    struct Summary: Equatable, Sendable {
        let current: Int
        let longest: Int
        let caughtToday: Bool
        /// Today is a forgiven day: no catch is needed to keep the streak.
        var todayCovered = false
        /// A live streak with no catch yet today — it survives until
        /// midnight, then breaks. Drives the "catch today to keep it" hint.
        var atRisk: Bool { current > 0 && !caughtToday && !todayCovered }
    }

    /// `assumingCatchOn` unions one extra day before the maths — the catch
    /// path uses it because the `@Query` slice may not have observed the row
    /// it just inserted. It exists so that path can call THIS function
    /// rather than re-deriving the streak from `currentStreak` itself: two
    /// call sites computing the same number two ways is how the Profile and
    /// the reveal came to disagree (2026-08-21).
    static func summary(
        catches: [Catch],
        assumingCatchOn extraDay: String? = nil,
        asOf: Date = Date(),
        timeZone: TimeZone = .current,
        covered: Set<String>? = nil
    ) -> Summary {
        var days = daySet(catches: catches, timeZone: timeZone)
        if let extraDay { days.insert(extraDay) }
        let today = dayKey(for: asOf, timeZone: timeZone)
        let covered = covered ?? coveredDays()
        return Summary(
            current: currentStreak(days: days, todayKey: today, covered: covered),
            longest: longestStreak(days: days, covered: covered),
            caughtToday: days.contains(today),
            todayCovered: covered.contains(today)
        )
    }
}

// MARK: - Telemetry

/// Streak analytics, following the CatchTelemetry pure-builder pattern:
/// property builders are pure (unit-tested), fire wrappers go through the
/// single Analytics pipeline.
nonisolated enum StreakTelemetry {
    /// Fired once per day, on the first successful catch action of that
    /// day — `streak_days` is the resulting current streak, so day-1
    /// starts, extensions, and post-break restarts are all visible in one
    /// stream.
    static let extendedEvent = "streak_extended"
    /// Fired when the user opens the app from a streak-protection
    /// reminder — the reminder's effectiveness signal.
    static let reminderOpenedEvent = "streak_reminder_opened"
    /// Fired when the notification pre-prompt card presents. Real
    /// promotions only (the debug-seam rule).
    static let askShownEvent = "streak_ask_shown"
    /// The card's resolution. `accepted` true = "Notify me", which hands
    /// off to the system dialog (whose result is `permission_outcome`);
    /// false = "Not now". Either way the one-shot ask is spent.
    static let askResponseEvent = "streak_ask_response"
    /// The one re-offer to a "Not now" decliner presented. Carries the
    /// `trigger` (streak_3_day / weekly_board) and the `route` its primary
    /// button takes (system_prompt, or ios_settings when iOS denied).
    static let reofferShownEvent = "streak_reoffer_shown"
    /// The re-offer's resolution: `accepted` true = the primary button.
    static let reofferResponseEvent = "streak_reoffer_response"
    /// Fired when the scheduler arms a reminder for a NEW (day, stake)
    /// pair. `sync` runs on every catch and foreground, so the fire is
    /// deduped through `scheduledStamp` — re-arming the same evening at
    /// the same stake is state maintenance, not news.
    static let reminderScheduledEvent = "streak_reminder_scheduled"
    /// Fired at most once per local day when a reminder actually reached
    /// the device: from the delegate for a foreground delivery (with
    /// whether the banner presented or the camera rule suppressed it), or
    /// from the delivered-list scan on the next `sync` for a background
    /// delivery. Delivery while backgrounded runs no app code, so the
    /// scan-on-return is as early as that half can be observed.
    static let reminderDeliveredEvent = "streak_reminder_delivered"

    static func extendedProperties(streakDays: Int) -> [String: AnalyticsValue] {
        ["streak_days": .int(streakDays)]
    }

    static func fireExtended(streakDays: Int) {
        Analytics.capture(extendedEvent, extendedProperties(streakDays: streakDays))
    }

    static func fireAskShown(streakDays: Int) {
        Analytics.capture(askShownEvent, extendedProperties(streakDays: streakDays))
    }

    static func askResponseProperties(accepted: Bool, streakDays: Int) -> [String: AnalyticsValue] {
        ["accepted": .bool(accepted), "streak_days": .int(streakDays)]
    }

    static func fireAskResponse(accepted: Bool, streakDays: Int) {
        Analytics.capture(askResponseEvent,
                          askResponseProperties(accepted: accepted, streakDays: streakDays))
    }

    static func reofferProperties(
        _ reoffer: StreakReminders.Reoffer, streakDays: Int, accepted: Bool? = nil
    ) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = [
            "trigger": .string(reoffer.trigger.rawValue),
            "route": .string(reoffer.routesToSettings ? "ios_settings" : "system_prompt"),
            "streak_days": .int(streakDays),
        ]
        if let accepted { props["accepted"] = .bool(accepted) }
        return props
    }

    static func fireReofferShown(_ reoffer: StreakReminders.Reoffer, streakDays: Int) {
        Analytics.capture(reofferShownEvent, reofferProperties(reoffer, streakDays: streakDays))
    }

    static func fireReofferResponse(_ reoffer: StreakReminders.Reoffer, streakDays: Int, accepted: Bool) {
        Analytics.capture(reofferResponseEvent,
                          reofferProperties(reoffer, streakDays: streakDays, accepted: accepted))
    }

    /// The dedupe identity for a scheduled reminder: fire the telemetry
    /// only when this differs from the last fired stamp.
    static func scheduledStamp(dayKey: String, streakDays: Int) -> String {
        "\(dayKey)|\(streakDays)"
    }

    static func reminderScheduledProperties(dayKey: String, streakDays: Int) -> [String: AnalyticsValue] {
        ["day_key": .string(dayKey), "streak_days": .int(streakDays)]
    }

    static func fireReminderScheduled(dayKey: String, streakDays: Int) {
        Analytics.capture(reminderScheduledEvent,
                          reminderScheduledProperties(dayKey: dayKey, streakDays: streakDays))
    }

    static func reminderDeliveredProperties(
        streakDays: Int?, foreground: Bool, presented: Bool
    ) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = [
            "foreground": .bool(foreground),
            "presented": .bool(presented),
        ]
        if let streakDays { props["streak_days"] = .int(streakDays) }
        return props
    }

    static func fireReminderDelivered(streakDays: Int?, foreground: Bool, presented: Bool) {
        Analytics.capture(reminderDeliveredEvent,
                          reminderDeliveredProperties(
                              streakDays: streakDays, foreground: foreground, presented: presented))
    }
}

#if DEBUG

// MARK: - Debug override (launch arguments only)

/// Forces `Streaks.summary` to a chosen value so the streak surfaces can
/// be exercised without waiting out real days. DEBUG-only (`#if DEBUG`),
/// so none of this exists in the TestFlight or App Store builds. The
/// wrench panel's streak tools were removed 2026-12-25; a launch argument
/// (`-tailspot.debug.streakDays 5`) still sets the stored value.
nonisolated enum StreakDebug {
    /// UserDefaults-backed so it survives the relaunch that a notification
    /// test usually involves (background the app, wait for delivery, tap).
    static let daysKey = "tailspot.debug.streakDays"
    static let bestKey = "tailspot.debug.streakBest"
    static let caughtTodayKey = "tailspot.debug.streakCaughtToday"

    /// nil = off, real catches decide.
    static var override: Streaks.Summary? {
        let d = UserDefaults.standard
        guard d.object(forKey: daysKey) != nil else { return nil }
        let days = d.integer(forKey: daysKey)
        return Streaks.Summary(
            current: days,
            longest: max(d.integer(forKey: bestKey), days),
            caughtToday: d.bool(forKey: caughtTodayKey)
        )
    }

    /// Step the forced streak: nil → minimumStreak → … → 12 → nil. Starts
    /// at `StreakReminders.minimumStreak`, the first length where the chip,
    /// the reminder and the ask all switch on.
    static func cycle() {
        let d = UserDefaults.standard
        guard let current = override?.current else {
            d.set(StreakReminders.minimumStreak, forKey: daysKey)
            d.set(7, forKey: bestKey)
            d.set(false, forKey: caughtTodayKey)
            return
        }
        if current >= 12 { clear() } else { d.set(current + 1, forKey: daysKey) }
    }

    /// Flip today between caught (streak safe) and uncaught (at risk) —
    /// the two states the Profile card and the reminder planner branch on.
    static func toggleCaughtToday() {
        let d = UserDefaults.standard
        guard override != nil else { return }
        d.set(!d.bool(forKey: caughtTodayKey), forKey: caughtTodayKey)
    }

    static func clear() {
        let d = UserDefaults.standard
        d.removeObject(forKey: daysKey)
        d.removeObject(forKey: bestKey)
        d.removeObject(forKey: caughtTodayKey)
    }

    /// A day set that reproduces `summary` under the real streak maths, so
    /// a forced streak flows THROUGH `currentStreak`/`longestStreak` rather
    /// than replacing their answer. The maths stays the thing under test,
    /// and every reader of `daySet` agrees by construction.
    static func syntheticDays(
        for summary: Streaks.Summary,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Set<String> {
        guard summary.current > 0 else { return [] }
        var days = Set<String>()
        // Anchor at today when today is "caught", else yesterday — the two
        // anchors `currentStreak` looks for under the grace rule.
        var cursor = Streaks.dayKey(for: now, timeZone: timeZone)
        if !summary.caughtToday {
            guard let yesterday = Streaks.key(byAdding: -1, to: cursor) else { return [] }
            cursor = yesterday
        }
        for _ in 0..<summary.current {
            days.insert(cursor)
            guard let prev = Streaks.key(byAdding: -1, to: cursor) else { break }
            cursor = prev
        }
        // A separate older run so `longestStreak` can report the forced
        // best without touching the live run.
        if summary.longest > summary.current,
           var gap = Streaks.key(byAdding: -2, to: cursor) {
            for _ in 0..<summary.longest {
                days.insert(gap)
                guard let prev = Streaks.key(byAdding: -1, to: gap) else { break }
                gap = prev
            }
        }
        return days
    }

    /// One-line readout of the override (its wrench-panel row is gone).
    static var label: String {
        guard let o = override else { return "off" }
        return "\(o.current)d best \(o.longest) \(o.caughtToday ? "safe" : "at-risk")"
    }
}

#endif
