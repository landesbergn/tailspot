//
//  HangarBackgroundWork.swift
//  Tailspot
//
//  Whole-Hangar passes that must not run on the main thread.
//
//  Launch and every return to the foreground used to walk every catch row
//  on the main actor several times over (trophy diff, press-size backfill,
//  streak re-plan). At a few thousand catches that is hundreds of
//  milliseconds during which the camera is up but the screen can't respond.
//
//  Explain-as-we-go: a SwiftData `ModelContext` (and the `Catch` objects it
//  hands out) belongs to the thread that made it. The app's `mainContext`
//  is the main thread's. To read the Hangar elsewhere we make a SECOND,
//  private context on the same `ModelContainer` (the container is the
//  shared database handle and is safe to pass between threads), read what
//  we need there, and send back only plain values (numbers, strings, ids).
//  The row objects themselves never leave the background task.
//
//  Read-only by rule: nothing here writes through the background context.
//  A second writer could race the main context's autosave, and the Hangar
//  is local-only (no restore for most users), so writes stay on main.
//
//  A background context reads what has been SAVED. Rows inserted on main
//  but not saved yet are invisible to it; callers that care compare counts
//  and fall back to the main-thread path.
//

import Foundation
import SwiftData

nonisolated enum HangarBackgroundWork {

    /// Run `body` over every catch row, off the main thread, and return its
    /// (Sendable) result. `body` must not let a `Catch` escape.
    static func withAllCatches<T: Sendable>(
        in container: ModelContainer,
        _ body: @escaping @Sendable ([Catch]) -> T
    ) async -> T {
        await Task.detached(priority: .utility) {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let rows = (try? context.fetch(FetchDescriptor<Catch>())) ?? []
            return body(rows)
        }.value
    }

    // MARK: - Reminder facts (streak nudge + Monday recap)

    /// Everything the notification planners need from the Hangar, as plain
    /// values: which days have a catch, and the recap counts of one week.
    struct ReminderFacts: Sendable, Equatable {
        /// Real rows only; the debug override (`StreakDebug`) is applied by the reader.
        var realDays: Set<String>
        /// The week the Monday recap would report (`weekStartKey`), or nil
        /// when the caller asked for none.
        var weekStartKey: String?
        var weekCatchCount = 0
        var weekNewTypes = 0
    }

    /// The facts from `rows`. Runs anywhere: on main for a caller already
    /// holding rows, or inside `withAllCatches`.
    ///
    /// The week counts follow `WeeklyRecap.week` exactly (a type is "new"
    /// when its first-ever catch is in the week); WeeklyRecapReminderTests
    /// pins the two against each other.
    static func reminderFacts(
        rows: [Catch], weekStartKey: String?, timeZone: TimeZone
    ) -> ReminderFacts {
        var facts = ReminderFacts(realDays: [], weekStartKey: weekStartKey)
        var weekDays = Set<String>()
        if let weekStartKey {
            weekDays = Set((0..<7).compactMap { Streaks.key(byAdding: $0, to: weekStartKey) })
            if weekDays.count != 7 { weekDays = [] }
        }
        func typecode(_ raw: String?) -> String? {
            guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                  !t.isEmpty else { return nil }
            return t
        }
        var firstOfType: [String: Date] = [:]
        var inWeek: [(type: String?, caughtAt: Date)] = []
        // Catches in the week, one per plane per day: the recap's count.
        var weekCatches = Set<String>()
        for row in rows {
            let day = Streaks.dayKey(for: row, timeZone: timeZone)
            facts.realDays.insert(day)
            guard !weekDays.isEmpty else { continue }
            let caughtAt = row.caughtAt
            let tc = typecode(row.typecode)
            if let tc, firstOfType[tc].map({ caughtAt < $0 }) ?? true { firstOfType[tc] = caughtAt }
            if weekDays.contains(day) {
                inWeek.append((tc, caughtAt))
                weekCatches.insert(Streaks.catchKey(for: row, timeZone: timeZone))
            }
        }
        facts.weekCatchCount = weekCatches.count
        var newTypes = Set<String>()
        for c in inWeek {
            if let tc = c.type, firstOfType[tc] == c.caughtAt { newTypes.insert(tc) }
        }
        facts.weekNewTypes = newTypes.count
        return facts
    }

    /// `reminderFacts` for the saved Hangar, off the main thread. Fetches
    /// only the four columns the facts read (`icao24` through
    /// `Streaks.catchKey`); that is safe HERE because the private context shares no row objects with the screens (a partial
    /// fetch on the main context can leave other readers seeing defaults).
    static func reminderFacts(
        in container: ModelContainer, weekStartKey: String?, timeZone: TimeZone = .current
    ) async -> ReminderFacts {
        await Task.detached(priority: .utility) {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            var descriptor = FetchDescriptor<Catch>()
            descriptor.propertiesToFetch = [\.icao24, \.caughtAt, \.caughtDayKey, \.typecode]
            let rows = (try? context.fetch(descriptor)) ?? []
            return reminderFacts(rows: rows, weekStartKey: weekStartKey, timeZone: timeZone)
        }.value
    }

    // MARK: - Press sizes

    /// One row whose stored press size is smaller than the press it was
    /// part of (see `CatchBackfill.pressSizes`).
    struct PressSizeFix: Sendable {
        let id: PersistentIdentifier
        let size: Int
    }

    /// Rows that need their multi-catch press size stamped. Empty for
    /// almost every launch, which is the point: the scan that proves there
    /// is nothing to do no longer runs on the main thread.
    static func pressSizeFixes(in container: ModelContainer) async -> [PressSizeFix] {
        await withAllCatches(in: container) { rows in
            let sizes = CatchBackfill.pressSizes(rows.map { ($0.caughtAt, $0.icao24) })
            guard !sizes.isEmpty else { return [] }
            return rows.compactMap { row in
                guard let size = sizes[CatchBackfill.pressKey(row.caughtAt)],
                      (row.pressSize ?? 1) < size else { return nil }
                return PressSizeFix(id: row.persistentModelID, size: size)
            }
        }
    }

    /// Apply `fixes` on the main context (the only writer). Never lowers a
    /// stored size, same rule as `CatchBackfill.backfillPressSizes`.
    @MainActor
    static func apply(_ fixes: [PressSizeFix], in context: ModelContext) {
        guard !fixes.isEmpty else { return }
        // Fetch the rows by id instead of `context.model(for:)`: that call
        // hands back an object even for a row deleted while the scan ran,
        // and reading a property of one traps. A fetch just leaves it out.
        let sizes = Dictionary(fixes.map { ($0.id, $0.size) }, uniquingKeysWith: max)
        let ids = Set(sizes.keys)
        let descriptor = FetchDescriptor<Catch>(predicate: #Predicate { ids.contains($0.persistentModelID) })
        var changed = false
        for row in (try? context.fetch(descriptor)) ?? [] {
            guard let size = sizes[row.persistentModelID], (row.pressSize ?? 1) < size else { continue }
            row.pressSize = size
            changed = true
        }
        if changed { try? context.save() }
    }
}
