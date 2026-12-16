//
//  LargeHangarLaunchBudgetTests.swift
//  TailspotTests
//
//  What a 10,000-catch Hangar costs the MAIN THREAD at cold launch and on
//  each return to the foreground. Companion to LargeHangarBudgetTests (the
//  per-derivation budgets); this file is about the launch path as a whole.
//
//  Fixture: an ON-DISK store (a temp file), reopened with a fresh
//  `ModelContainer` for each cold-launch measurement, so a fetch pays what a
//  real launch pays: SQLite read plus materializing 10k model objects. An
//  in-memory store that already holds the rows would hide exactly that.
//

import Testing
import Foundation
import SwiftData
@testable import Tailspot

@Suite("Large Hangar launch budgets", .serialized)
@MainActor
struct LargeHangarLaunchBudgetTests {

    // MARK: - Fixture

    static let rowCount = 10_000

    private struct SeededRNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The 10k store file, written once. Every row is uploaded (the steady
    /// state of a long-time user), shaped like real data: repeat airframes,
    /// ~300 days, a spread of typecodes, countries and operators.
    private static let storeURL: URL = makeStore(count: rowCount)

    /// One folder for every store this suite writes, emptied at the start
    /// of each run so fixtures don't pile up in the simulator.
    private static let storeRoot: URL = {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tailspot-launch-budget", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        return root
    }()

    private static func makeStore(count: Int) -> URL {
        let dir = storeRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("hangar.store")
        var rng = SeededRNG(state: 0x1A0C_4BAD)
        let typecodes = Array(AircraftNaming.table.keys.sorted().prefix(260))
        let container = try! ModelContainer(for: Catch.self, configurations: ModelConfiguration(url: url))
        let context = ModelContext(container)
        context.autosaveEnabled = false
        for n in 0..<count {
            let frame = Int.random(in: 0..<max(1, count / 4), using: &rng)
            let tc = typecodes[frame % typecodes.count]
            let name = AircraftNaming.table[tc]
            let row = Catch(
                icao24: String(format: "%06x", 0xA00000 + frame),
                callsign: "TS\(frame % 900)",
                model: name?.model,
                manufacturer: name?.make,
                operatorName: "Operator \(frame % 80)",
                caughtAt: newest.addingTimeInterval(-Double.random(in: 0..<(300 * 86_400), using: &rng)),
                observerLat: 37.87, observerLon: -122.27,
                slantDistanceMeters: Double.random(in: 500..<60_000, using: &rng),
                typecode: tc,
                altitudeMeters: 9_000, velocityMps: 220,
                placeName: "Place \(frame % 200)",
                country: "Country \(frame % 40)"
            )
            row.uploadedAt = newest
            row.serverUuid = "uuid-\(n)"
            context.insert(row)
        }
        try! context.save()
        return url
    }

    private static let newest = Date(timeIntervalSince1970: 1_760_000_000)

    /// A fresh container on the stored Hangar: nothing fetched, nothing
    /// cached, like a cold launch.
    private static func coldContainer(_ url: URL = storeURL) -> ModelContainer {
        let container = try! ModelContainer(
            for: Catch.self, configurations: ModelConfiguration(url: url))
        TestContainerRetention.retain(container)
        return container
    }

    private static func ms(_ body: () -> Void) -> Int {
        let elapsed = ContinuousClock().measure(body)
        return Int(Double(elapsed.components.seconds) * 1000
                   + Double(elapsed.components.attoseconds) / 1e15)
    }

    private func makeSuite() -> (name: String, defaults: UserDefaults) {
        let name = "test.launchbudget.\(UUID().uuidString)"
        return (name, UserDefaults(suiteName: name)!)
    }

    private static var sink = 0

    private func makeCenter(_ suite: UserDefaults, memo: TrophyInputsMemo = TrophyInputsMemo()) -> TrophyUnlockCenter {
        TrophyUnlockCenter(
            ledger: UserDefaultsTrophyLedger(defaults: suite),
            events: TrophyEventStore(defaults: suite),
            standing: LeaderboardStandingCache(defaults: suite),
            inputsMemo: memo)
    }

    // MARK: - The launch trophy diff runs off the main thread

    /// The regression guard: a big Hangar's first diff does NO full
    /// `Trophies.inputs` pass on the main thread, the result still lands in
    /// the shared memo (so the first Hangar or Profile open is a hit), and
    /// the diff itself is unchanged.
    @Test func bigHangarLaunchDiffDoesNoMainThreadInputsPass() async {
        let container = Self.coldContainer()
        let rows = (try? container.mainContext.fetch(FetchDescriptor<Catch>())) ?? []
        let (suiteName, suite) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        // A returning user: the ledger was seeded by an earlier launch.
        let earlier = makeCenter(suite)
        earlier.enqueueNewUnlocks(from: rows)
        _ = earlier.pendingRecap   // seeded; that launch's recap is not this one's

        let memo = TrophyInputsMemo()
        let center = makeCenter(suite, memo: memo)
        await center.enqueueLaunchUnlocks(from: rows, container: container, settle: .zero)
        #expect(center.fullInputsPasses == 0, "the launch diff ran a full inputs pass on the main thread")
        #expect(center.offMainInputsPasses == 1)
        #expect(!center.hasPending, "nothing new since the seed, so nothing to celebrate")

        // The memo is filled for the rows the screens hold.
        let events = TrophyEventStore(defaults: suite)
        let standing = LeaderboardStandingCache(defaults: suite)
        let token = TrophyInputsToken.of(rows, events: events, standing: standing)
        let offMain = memo.cached(for: token)
        #expect(offMain != nil, "a Hangar open after launch must be a memo hit")
        // Same inputs as the main-thread pass would have produced.
        let onMain = Trophies.inputs(from: rows, events: events, standing: standing)
        #expect(offMain?.totalCatches == onMain.totalCatches)
        #expect(offMain?.completedSets == onMain.completedSets)

        // Every later diff is synchronous and, with nothing changed, free.
        center.enqueueNewUnlocks(from: rows)
        #expect(center.fullInputsPasses == 0)
        await center.enqueueLaunchUnlocks(from: rows, container: container, settle: .zero)
        #expect(center.offMainInputsPasses == 1, "only the first diff of a launch goes off-main")
    }

    /// A first-ever seed through the off-main path queues the same one-time
    /// recap the synchronous path does.
    @Test func offMainLaunchSeedsAndRecapsLikeTheSyncPath() async {
        let container = Self.coldContainer()
        let rows = (try? container.mainContext.fetch(FetchDescriptor<Catch>())) ?? []
        let (nameA, suiteA) = makeSuite(); let (nameB, suiteB) = makeSuite()
        defer {
            UserDefaults().removePersistentDomain(forName: nameA)
            UserDefaults().removePersistentDomain(forName: nameB)
        }
        let sync = makeCenter(suiteA)
        sync.enqueueNewUnlocks(from: rows)
        let offMain = makeCenter(suiteB)
        await offMain.enqueueLaunchUnlocks(from: rows, container: container, settle: .zero)
        #expect(offMain.pendingRecap != nil)
        #expect(offMain.pendingRecap == sync.pendingRecap)
        #expect(UserDefaultsTrophyLedger(defaults: suiteB).isSeeded)
    }

    /// Small Hangars (and so every new user) keep the synchronous seed, so
    /// it lands before a first catch can.
    @Test func smallHangarLaunchDiffStaysSynchronous() async {
        let container = Self.coldContainer(Self.makeStore(count: 40))
        let rows = (try? container.mainContext.fetch(FetchDescriptor<Catch>())) ?? []
        let (suiteName, suite) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let center = makeCenter(suite)
        await center.enqueueLaunchUnlocks(from: rows, container: container, settle: .zero)
        #expect(center.fullInputsPasses == 1)
        #expect(center.offMainInputsPasses == 0)
    }

    /// The background context reads SAVED rows. If the screen holds a row
    /// the store doesn't have yet, the background inputs describe a
    /// different Hangar and must not be used.
    @Test func unsavedRowFallsBackToTheMainThreadPass() async {
        let container = Self.coldContainer(Self.makeStore(count: TrophyUnlockCenter.offMainLaunchThreshold + 20))
        let saved = (try? container.mainContext.fetch(FetchDescriptor<Catch>())) ?? []
        let unsaved = Catch(icao24: "f00d01", callsign: "UAL1", model: "737-800", manufacturer: "BOEING",
                            caughtAt: Self.newest.addingTimeInterval(60),
                            observerLat: 37.87, observerLon: -122.27, slantDistanceMeters: 8_000,
                            typecode: "B738")
        let (suiteName, suite) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let center = makeCenter(suite)
        await center.enqueueLaunchUnlocks(from: saved + [unsaved], container: container, settle: .zero)
        #expect(center.offMainInputsPasses == 0)
        #expect(center.fullInputsPasses == 1)
    }

    // MARK: - Background Hangar facts

    /// The off-main facts equal what the main-thread code derives from the
    /// same Hangar: the streak day set and the Monday recap's counts.
    @Test func reminderFactsMatchTheMainThreadDerivations() async {
        let container = Self.coldContainer()
        let rows = (try? container.mainContext.fetch(FetchDescriptor<Catch>())) ?? []
        // A Monday inside the fixture's 300 days.
        let todayKey = Streaks.dayKey(for: Self.newest.addingTimeInterval(-20 * 86_400))
        let offset = WeeklyRecap.daysSinceMonday(key: todayKey) ?? 0
        let monday = Streaks.key(byAdding: -offset, to: todayKey)!
        let facts = await HangarBackgroundWork.reminderFacts(in: container, weekStartKey: monday)
        #expect(facts.realDays == Streaks.realDaySet(catches: rows))
        let recap = WeeklyRecap.week(startingAt: monday, catches: rows)
        #expect(recap != nil, "fixture has catches in the chosen week")
        #expect(facts.weekCatchCount == recap?.catchCount)
        #expect(facts.weekNewTypes == recap?.newTypes)
        #expect(facts == HangarBackgroundWork.reminderFacts(rows: rows, weekStartKey: monday, timeZone: .current))
    }

    /// The post-catch re-plan reads the Hangar right after the save, on a
    /// second context. A catch saved a moment ago must be in the facts, or
    /// tonight's "keep your streak" nudge would fire on a day with a catch.
    @Test func factsSeeACatchSavedAMomentAgo() async {
        let container = Self.coldContainer(Self.makeStore(count: 30))
        let context = container.mainContext
        let now = Self.newest.addingTimeInterval(40 * 86_400)
        let todayKey = Streaks.dayKey(for: now)
        let before = await HangarBackgroundWork.reminderFacts(in: container, weekStartKey: nil)
        #expect(!before.realDays.contains(todayKey))
        context.insert(Catch(icao24: "f00d02", callsign: "UAL2", model: nil, manufacturer: nil,
                             caughtAt: now, observerLat: 37.87, observerLon: -122.27,
                             slantDistanceMeters: 8_000))
        try? context.save()
        let after = await HangarBackgroundWork.reminderFacts(in: container, weekStartKey: nil)
        #expect(after.realDays.contains(todayKey))
    }

    /// The background press-size scan finds exactly the rows the old
    /// main-thread backfill stamped, and applying them is idempotent.
    @Test func pressSizeScanFindsUnstampedMultiCatchRows() async {
        let container = Self.coldContainer(Self.makeStore(count: 30))
        let context = container.mainContext
        #expect(await HangarBackgroundWork.pressSizeFixes(in: container).isEmpty)
        let press = Self.newest.addingTimeInterval(86_400)
        for icao in ["aaa001", "aaa002"] {
            context.insert(Catch(icao24: icao, callsign: nil, model: nil, manufacturer: nil,
                                 caughtAt: press, observerLat: 37.87, observerLon: -122.27,
                                 slantDistanceMeters: 8_000))
        }
        try? context.save()
        let fixes = await HangarBackgroundWork.pressSizeFixes(in: container)
        #expect(fixes.count == 2)
        #expect(fixes.allSatisfy { $0.size == 2 })
        HangarBackgroundWork.apply(fixes, in: context)
        let stamped = ((try? context.fetch(FetchDescriptor<Catch>())) ?? []).filter { $0.pressSize == 2 }
        #expect(Set(stamped.map(\.icao24)) == ["aaa001", "aaa002"])
        #expect(await HangarBackgroundWork.pressSizeFixes(in: container).isEmpty)
    }

    // MARK: - After: what is left on the main thread

    /// The post-change launch and foreground sequences. Prints the "after"
    /// column next to `baselineMainThreadCostAt10k`, and holds the one
    /// relative budget that can't flap on a shared runner: the main-thread
    /// part of the launch trophy diff must cost well under one full inputs
    /// pass (it used to BE one, plus a hash).
    @Test func mainThreadCostAfterAt10k() async {
        let container = Self.coldContainer()
        let context = container.mainContext
        var rows: [Catch] = []
        // The camera screen's @Query: the one full fetch left at launch.
        let fetch = Self.ms { rows = (try? context.fetch(FetchDescriptor<Catch>())) ?? [] }
        // RootView's migration check, which only runs before onboarding.
        let count = Self.ms { Self.sink &+= (try? context.fetchCount(FetchDescriptor<Catch>())) ?? 0 }

        let (suiteName, suite) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let earlier = makeCenter(suite)
        earlier.enqueueNewUnlocks(from: rows)
        let center = makeCenter(suite)
        let clock = ContinuousClock()
        let started = clock.now
        await center.enqueueLaunchUnlocks(from: rows, container: container, settle: .zero)
        let diffWall = clock.now - started
        // Main-thread share of that: the token hash plus the ledger diff,
        // which is exactly what a memo-hit re-diff costs.
        let diffMain = Self.ms { center.enqueueNewUnlocks(from: rows) }
        let fullPass = Self.ms { Self.sink &+= Trophies.inputs(from: rows).totalCatches }

        let scanStarted = clock.now
        let fixes = await HangarBackgroundWork.pressSizeFixes(in: container)
        let scanWall = clock.now - scanStarted
        let applyFixes = Self.ms { HangarBackgroundWork.apply(fixes, in: context) }

        let factsStarted = clock.now
        let facts = await HangarBackgroundWork.reminderFacts(in: container, weekStartKey: "2025-09-29")
        let factsWall = clock.now - factsStarted
        Self.sink &+= facts.realDays.count
        let plan = Self.ms {
            Self.sink &+= Streaks.daySet(realDays: facts.realDays).count
            Self.sink &+= WeeklyRecapReminder.plan(
                facts: facts, now: Self.newest, enabled: true, authorized: true)?.catchCount ?? 0
        }
        let pending = Self.ms {
            var d = FetchDescriptor<Catch>(predicate: CatchUploader.pendingPredicate)
            d.sortBy = [SortDescriptor(\Catch.caughtAt, order: .forward)]
            Self.sink &+= ((try? context.fetch(d)) ?? []).count
        }
        func wallMs(_ d: Duration) -> Int {
            Int(d.components.seconds) * 1000 + Int(d.components.attoseconds / 1_000_000_000_000_000)
        }
        print("""
        [LaunchBudget] AFTER @\(Self.rowCount) rows, main thread, ms: \
        fetch=\(fetch) onboardingCount=\(count) trophyDiffMain=\(diffMain) \
        pressFixApply=\(applyFixes) launchTotal=\(fetch + diffMain + applyFixes) | \
        reminderPlan=\(plan) pendingFetch=\(pending) foregroundTotal=\(plan + pending) | \
        off-main wall ms: trophyInputs=\(wallMs(diffWall)) pressScan=\(wallMs(scanWall)) \
        reminderFacts=\(wallMs(factsWall)) | one full inputs pass on main=\(fullPass)
        """)
        #expect(center.fullInputsPasses == 0)
        #expect(Double(diffMain) < Double(max(fullPass, 1)) * 0.6,
                "the main-thread part of the launch trophy diff (\(diffMain) ms) is no longer well under one full inputs pass (\(fullPass) ms)")
    }

    // MARK: - Baseline: what the launch path cost before this round

    /// The pre-change launch and foreground sequences, step by step, on the
    /// main thread. Not a budget: it prints the "before" column so the
    /// numbers in CHANGELOG can be re-measured on any machine.
    @Test func baselineMainThreadCostAt10k() {
        _ = Self.storeURL
        var container: ModelContainer!
        let open = Self.ms { container = Self.coldContainer() }
        let context = container.mainContext

        // RootView's @Query and ContentView's @Query: two unsorted full
        // fetches. The second finds the rows already registered.
        var rows: [Catch] = []
        let firstFetch = Self.ms { rows = (try? context.fetch(FetchDescriptor<Catch>())) ?? [] }
        let secondFetch = Self.ms { Self.sink &+= ((try? context.fetch(FetchDescriptor<Catch>())) ?? []).count }
        #expect(rows.count == Self.rowCount)

        // The trophy launch diff on a seeded ledger (a returning user).
        let (suiteName, suite) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let seeder = TrophyUnlockCenter(
            ledger: UserDefaultsTrophyLedger(defaults: suite),
            events: TrophyEventStore(defaults: suite),
            standing: LeaderboardStandingCache(defaults: suite))
        seeder.enqueueNewUnlocks(from: rows)
        let center = TrophyUnlockCenter(
            ledger: UserDefaultsTrophyLedger(defaults: suite),
            events: TrophyEventStore(defaults: suite),
            standing: LeaderboardStandingCache(defaults: suite))
        let trophyDiff = Self.ms { center.enqueueNewUnlocks(from: rows) }

        let backfill = Self.ms { CatchBackfill.backfillPressSizes(rows, in: context) }

        // Foreground: sync (fetch + day set + weekly recap plan), the
        // forgiven-day fetch + real day set, sync again, then the uploader's
        // pending fetch.
        let now = Self.newest
        func syncWork() {
            let all = (try? context.fetch(FetchDescriptor<Catch>())) ?? []
            Self.sink &+= Streaks.daySet(catches: all).count
            Self.sink &+= WeeklyRecapReminder.plan(
                catches: all, now: now, enabled: true, authorized: true)?.catchCount ?? 0
        }
        let sync1 = Self.ms(syncWork)
        let cover = Self.ms {
            let all = (try? context.fetch(FetchDescriptor<Catch>())) ?? []
            Self.sink &+= Streaks.realDaySet(catches: all).count
        }
        let sync2 = Self.ms(syncWork)
        let pending = Self.ms {
            var d = FetchDescriptor<Catch>(predicate: CatchUploader.pendingPredicate)
            d.sortBy = [SortDescriptor(\Catch.caughtAt, order: .forward)]
            Self.sink &+= ((try? context.fetch(d)) ?? []).count
        }

        let launch = firstFetch + secondFetch + trophyDiff + backfill
        let foreground = sync1 + cover + sync2 + pending
        print("""
        [LaunchBudget] BEFORE @\(Self.rowCount) rows, main thread, ms: \
        containerOpen=\(open) fetch1=\(firstFetch) fetch2=\(secondFetch) \
        trophyDiff=\(trophyDiff) pressBackfill=\(backfill) launchTotal=\(launch) | \
        sync1=\(sync1) coverDays=\(cover) sync2=\(sync2) pendingFetch=\(pending) \
        foregroundTotal=\(foreground)
        """)
    }

    // MARK: - First server-score reconcile on a big Hangar

    @MainActor private final class MainThreadBeat {
        var worst = Duration.zero
        var done = false
    }

    /// The first launch of a build with "cards follow the server" writes the
    /// server's answer onto EVERY uploaded row. At 10k rows that pass must
    /// stay a run of short main-thread chunks, never one long hold (the
    /// 1.2.1 launch hang was a whole-Hangar pass in one piece). The main
    /// context holds every row, as it does under the camera screen's @Query.
    /// Not covered here: the SwiftUI re-render each chunk's save causes.
    @Test func firstServerScoreReconcileAt10kNeverHoldsTheMainThread() async {
        let container = Self.coldContainer(Self.makeStore(count: Self.rowCount))
        let context = container.mainContext
        let rows = (try? context.fetch(FetchDescriptor<Catch>())) ?? []
        let server: [(uuid: String, score: ServerScore)] = rows.compactMap { row in
            guard let uuid = row.serverUuid else { return nil }
            return (uuid: uuid, score: ServerScore(
                typecode: row.typecode, rarity: "common", points: 10,
                firstOfType: false, guessCorrect: nil, pressSize: 1))
        }
        let (suiteName, suite) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let manager = ServerScoreReconcileManager(
            defaults: suite, hasToken: { true },
            fetchPage: { limit, offset in
                let from = min(offset, server.count)
                return (Array(server[from..<min(from + limit, server.count)]), server.count)
            },
            version: "test", capture: { _, _ in })

        let clock = ContinuousClock()
        let beat = MainThreadBeat()
        let heartbeat = Task { @MainActor in
            var last = clock.now
            while !beat.done {
                await Task.yield()
                let now = clock.now
                beat.worst = max(beat.worst, now - last)
                last = now
            }
        }
        let started = clock.now
        let changed = await manager.runIfDue(container: container)
        let wall = clock.now - started
        beat.done = true
        await heartbeat.value

        func ms(_ d: Duration) -> Int {
            Int(d.components.seconds) * 1000 + Int(d.components.attoseconds / 1_000_000_000_000_000)
        }
        print("[LaunchBudget] first server-score reconcile @\(Self.rowCount) rows: wall=\(ms(wall)) ms, longest main-thread hold=\(ms(beat.worst)) ms")
        #expect(changed == Self.rowCount)
        #expect(beat.worst < .milliseconds(1_000),
                "one chunk of the first reconcile held the main thread \(ms(beat.worst)) ms")
    }

    /// A row deleted while the background press-size scan ran must be
    /// skipped when the fixes are applied, not read.
    @Test func pressSizeFixForADeletedRowIsSkipped() async throws {
        let container = try ModelContainer(
            for: Catch.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        TestContainerRetention.retain(container)
        let context = container.mainContext
        let press = Date(timeIntervalSince1970: 1_760_000_000)
        let rows = ["aaa001", "aaa002"].map {
            Catch(icao24: $0, callsign: nil, model: nil, manufacturer: nil, caughtAt: press,
                  observerLat: 37.87, observerLon: -122.27, slantDistanceMeters: 8_000)
        }
        rows.forEach(context.insert)
        try context.save()
        let fixes = await HangarBackgroundWork.pressSizeFixes(in: container)
        #expect(fixes.count == 2)
        context.delete(rows[0])
        try context.save()
        HangarBackgroundWork.apply(fixes, in: context)
        let left = try context.fetch(FetchDescriptor<Catch>())
        #expect(left.map(\.icao24) == ["aaa002"])
        #expect(left.first?.pressSize == 2)
    }
}
