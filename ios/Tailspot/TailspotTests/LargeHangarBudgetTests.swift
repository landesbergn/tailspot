//
//  LargeHangarBudgetTests.swift
//  TailspotTests
//
//  Performance budgets at the size the heaviest real Hangars are heading
//  for (the largest had ~8,900 lifetime catch events in 2026-10, adding
//  ~255 a day). The only public hotfix so far (1.2.0 → 1.2.1) was a
//  large-Hangar hang that no test exercised; these make the next slip fail
//  here instead of on the biggest users' phones.
//
//  Three kinds of check, most deterministic first:
//   1. Pass counts and memo hits. `TrophyUnlockCenter` counts its
//      full-Hangar `Trophies.inputs` passes (DEBUG only). An unchanged
//      re-diff (every sheet close) must do 0, one new catch exactly 1.
//      Exact, never flaky. THIS is the regression guard.
//   2. Wall-clock ceilings on the three heavy derivations, as the MINIMUM
//      of 3 runs (the least-disturbed run) against ~10x headroom over what
//      the Debug simulator measured. They run in the required Unit-tests
//      check on a shared macos-26 runner, so they only catch an
//      order-of-magnitude slip (a new per-row lookup gone quadratic), never
//      a 2x drift. A flapping required check blocks every merge under the
//      strict ruleset, so the ceilings stay this loose.
//   3. Growth: quadrupling the rows (2.5k → 10k) must cost under 10x.
//      Linear is ~4x and quadratic ~16x, so the gap is wide enough for a
//      shared runner's noise without depending on its absolute speed.
//
//  Deliberately NOT timed: a full `TrophyAchievementDates.recordMissing`
//  (tens of prefix passes — minutes at this size in Debug). Its launch-path
//  bound is pinned structurally in TrophyAchievementDatesTests.
//
//  Fixture: synthetic rows in an in-memory SwiftData container (fetched
//  back, so property reads go through the store like an @Query's do),
//  shaped like real data — repeat airframes, ~300 days, 40 countries, and
//  260 distinct typecodes so set matching (the 1.2.0 hot spot) is real work.
//

import Testing
import Foundation
import SwiftData
@testable import Tailspot

@Suite("Large Hangar budgets", .serialized)
@MainActor
struct LargeHangarBudgetTests {

    // MARK: - Fixture

    /// 10,000 managed rows, built once for the whole suite (insert + fetch is
    /// a few seconds in Debug). The growth check's 2.5k Hangar takes every
    /// fourth row, NOT a prefix: the rows are newest-first, so a prefix would
    /// cover only the newest quarter of the 300 days and be a differently
    /// shaped Hangar.
    private static let hangar10k: [Catch] = makeHangar(count: 10_000)
    private static let hangar2500: [Catch] = stride(from: 0, to: hangar10k.count, by: 4).map { hangar10k[$0] }

    /// Deterministic generator (SplitMix64) so every run times the same data.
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

    private static func makeHangar(count: Int) -> [Catch] {
        var rng = SeededRNG(state: 0x7A11_5B07)
        // Typecodes: 200 set entries' representative codes (so many slots
        // are fillable and Set Master has real work), then 60 more from a
        // spread of the bundled DOC 8643 table that no set lists.
        var pool: [String] = []
        for family in CardSets.families {
            for entry in family.entries {
                if let tc = entry.representativeTypecode, !pool.contains(tc) { pool.append(tc) }
            }
        }
        pool = Array(pool.prefix(200))
        let table = AircraftNaming.table.keys.sorted()
        var i = 0
        while pool.count < 260, i < table.count {
            let tc = table[(i * 37) % table.count]
            if !pool.contains(tc) { pool.append(tc) }
            i += 1
        }
        // Skewed pick: real Hangars are dominated by a few airliner types,
        // with a long tail of one-offs.
        func skewed(_ n: Int) -> Int {
            let u = Double.random(in: 0..<1, using: &rng)
            return min(n - 1, Int(pow(u, 2.5) * Double(n)))
        }

        let countries = (0..<40).map { "Country \($0)" }
        let places = (0..<200).map { "Place \($0)" }
        let operators = (0..<80).map { "Operator \($0)" }
        // ~4 catches per airframe on average: the repeat-customer shape.
        struct Airframe { let icao: String; let typecode: String?; let op: String? }
        let airframes: [Airframe] = (0..<(count / 4)).map { n in
            let unknown = Int.random(in: 0..<100, using: &rng) < 3
            return Airframe(
                icao: String(format: "%06x", 0xA00000 + n),
                typecode: unknown ? nil : pool[skewed(pool.count)],
                op: Int.random(in: 0..<10, using: &rng) == 0 ? nil : operators[skewed(operators.count)]
            )
        }
        let newest = Date(timeIntervalSince1970: 1_760_000_000)

        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try! ModelContainer(for: Catch.self, configurations: config)
        TestContainerRetention.retain(container)
        let context = container.mainContext
        for _ in 0..<count {
            let frame = airframes[skewed(airframes.count)]
            let name = frame.typecode.flatMap { AircraftNaming.table[$0] }
            let row = Catch(
                icao24: frame.icao,
                callsign: frame.op.map { "\($0.suffix(2))\(Int.random(in: 1...999, using: &rng))" },
                model: name?.model ?? (frame.typecode == nil ? "Homebuilt" : nil),
                manufacturer: name?.make,
                operatorName: frame.op,
                caughtAt: newest.addingTimeInterval(-Double.random(in: 0..<(300 * 86_400), using: &rng)),
                observerLat: 37.87, observerLon: -122.27,
                slantDistanceMeters: Double.random(in: 500..<60_000, using: &rng),
                typecode: frame.typecode,
                altitudeMeters: Double.random(in: 0..<12_500, using: &rng),
                velocityMps: Double.random(in: 30..<290, using: &rng),
                placeName: places[skewed(places.count)],
                country: countries[skewed(countries.count)]
            )
            switch Int.random(in: 0..<10, using: &rng) {
            case 0: row.guessCorrect = true
            case 1: row.guessCorrect = false
            default: break
            }
            context.insert(row)
        }
        try! context.save()
        // Read back in the Hangar's @Query order (newest first).
        let fetch = FetchDescriptor<Catch>(sortBy: [SortDescriptor(\.caughtAt, order: .reverse)])
        return try! context.fetch(fetch)
    }

    /// A freshly caught row that isn't in the store (an unmanaged @Model is
    /// fine to read), so the shared fixture is never mutated.
    private func newCatch(icao: String = "f00d01") -> Catch {
        Catch(icao24: icao, callsign: "UAL1", model: "737-800", manufacturer: "BOEING",
              caughtAt: Date(timeIntervalSince1970: 1_760_000_100),
              observerLat: 37.87, observerLon: -122.27, slantDistanceMeters: 8_000,
              typecode: "B738", country: "Country 0")
    }

    /// A throwaway UserDefaults suite. Callers `defer { drop(name) }` so the
    /// UUID-named plist doesn't pile up in the simulator across runs.
    private func makeSuite(_ prefix: String = "test.budget") -> (name: String, defaults: UserDefaults) {
        let name = "\(prefix).\(UUID().uuidString)"
        return (name, UserDefaults(suiteName: name)!)
    }

    private func drop(_ suiteName: String) {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    private func makeCenter(in suite: UserDefaults) -> TrophyUnlockCenter {
        TrophyUnlockCenter(
            ledger: UserDefaultsTrophyLedger(defaults: suite),
            events: TrophyEventStore(defaults: suite),
            standing: LeaderboardStandingCache(defaults: suite))
    }

    // MARK: - Timing helpers

    /// Keeps results alive so a measured call can't be optimized out.
    private static var sink = 0

    /// The fastest of `runs` timings, in seconds.
    private static func fastest(runs: Int = 3, _ body: () -> Void) -> Double {
        let clock = ContinuousClock()
        var best = Double.greatestFiniteMagnitude
        for _ in 0..<runs {
            let elapsed = clock.measure(body)
            best = min(best, seconds(elapsed))
        }
        return best
    }

    /// One full `Trophies.inputs` pass at 10k rows (min of 3), measured once
    /// for the checks that compare against it. Each pass is ~1 s in Debug,
    /// so re-measuring it per test cost the suite several seconds.
    private static let fullInputsPass10k: Double = fastest {
        sink &+= Trophies.inputs(from: hangar10k).totalCatches
    }

    // MARK: - Fixture sanity

    @Test func fixtureIsShapedLikeARealBigHangar() {
        let rows = Self.hangar10k
        #expect(rows.count == 10_000)
        #expect(rows.first?.modelContext != nil, "rows must be store-backed, like @Query's")
        #expect(Set(rows.map(\.icao24)).count < rows.count / 2, "repeat airframes")
        #expect(Set(rows.compactMap(\.typecode)).count >= 150, "enough types to exercise sets")
        #expect(Set(rows.compactMap(\.country)).count >= 35)
        #expect(Set(rows.map { Streaks.dayKey(for: $0) }).count >= 250)
        let inputs = Trophies.inputs(from: rows)
        #expect(inputs.completedSets > 0, "some families complete, so Set Master is live work")
    }

    // MARK: - 1. Pass counts (deterministic)

    @Test func unchangedRediffDoesNoInputsPass() {
        let (suiteName, suite) = makeSuite()
        defer { drop(suiteName) }
        let center = makeCenter(in: suite)
        let rows = Self.hangar10k
        center.enqueueNewUnlocks(from: rows)          // launch: seed
        let afterLaunch = center.fullInputsPasses
        #expect(afterLaunch == 1)
        // Three sheet closes with nothing new: all hits. (Repeat grounded
        // taps are pinned separately in repeatGroundedTapsAreMemoHits.)
        center.enqueueNewUnlocks(from: rows)
        center.enqueueNewUnlocks(from: rows)
        center.enqueueNewUnlocks(from: rows)
        #expect(center.fullInputsPasses == afterLaunch)
    }

    /// The grounded easter egg records an event and re-diffs on EVERY tap of
    /// a parked plane. Only the first tap can change the inputs (Ground Stop
    /// reads "ever happened", not a count), so only the first may pay a pass.
    @Test func repeatGroundedTapsAreMemoHits() {
        let (suiteName, suite) = makeSuite()
        defer { drop(suiteName) }
        let events = TrophyEventStore(defaults: suite)
        let center = TrophyUnlockCenter(
            ledger: UserDefaultsTrophyLedger(defaults: suite),
            events: events,
            standing: LeaderboardStandingCache(defaults: suite))
        let rows = Self.hangar10k
        center.enqueueNewUnlocks(from: rows)          // launch: seed
        let afterLaunch = center.fullInputsPasses
        events.record(.groundedCatchAttempt)          // first tap
        center.enqueueNewUnlocks(from: rows)
        #expect(center.fullInputsPasses == afterLaunch + 1)
        #expect(center.pendingEvents.contains { $0.achievementID == "groundstop" })
        events.record(.groundedCatchAttempt)          // second and third taps
        center.enqueueNewUnlocks(from: rows)
        events.record(.groundedCatchAttempt)
        center.enqueueNewUnlocks(from: rows)
        #expect(center.fullInputsPasses == afterLaunch + 1)
    }

    /// The screens fetch in different orders (the app root and the Trophies
    /// tab unsorted, Profile newest-first), so the token must not care, or
    /// the shared memo would miss on every screen switch.
    @Test func trophyTokenIgnoresRowOrder() {
        let (suiteName, suite) = makeSuite()
        defer { drop(suiteName) }
        let events = TrophyEventStore(defaults: suite)
        let standing = LeaderboardStandingCache(defaults: suite)
        let rows = Self.hangar10k
        let base = TrophyInputsToken.of(rows, events: events, standing: standing)
        #expect(TrophyInputsToken.of(rows.reversed(), events: events, standing: standing) == base)
        var rng = SeededRNG(state: 42)
        #expect(TrophyInputsToken.of(rows.shuffled(using: &rng), events: events, standing: standing) == base)
        // Still content-sensitive: dropping a row or adding one changes it.
        #expect(TrophyInputsToken.of(Array(rows.dropFirst()), events: events, standing: standing) != base)
        #expect(TrophyInputsToken.of([newCatch()] + rows, events: events, standing: standing) != base)
    }

    /// The token's order independence is only sound if the inputs are too.
    /// Multi-catch rows share one `caughtAt`, so the timeline helpers must
    /// break ties themselves rather than keep the caller's fetch order.
    @Test func timelineTrophiesIgnoreFetchOrderOnTies() {
        let t = Date(timeIntervalSince1970: 1_760_000_000)
        let later = t.addingTimeInterval(600)
        // One press caught a Delta and a United; the next catch is a Delta.
        let a: [(Date, String)] = [(t, "Delta"), (t, "United"), (later, "Delta")]
        let b: [(Date, String)] = [(t, "United"), (t, "Delta"), (later, "Delta")]
        #expect(Trophies.hasConsecutiveSameOperator(a) == Trophies.hasConsecutiveSameOperator(b))
        let g1: [(Date, Bool)] = [(t, true), (t, false), (later, true)]
        let g2: [(Date, Bool)] = [(t, false), (t, true), (later, true)]
        #expect(Trophies.bestGuessStreak(g1) == Trophies.bestGuessStreak(g2))
    }

    /// The Hangar-open fix: the app-root center's launch diff fills the
    /// shared memo, so the Trophies tab / Profile opening afterwards (with
    /// their own fetch order) finds the inputs without a second full pass.
    @Test func screensReuseTheCentersInputs() {
        let (suiteName, suite) = makeSuite()
        defer { drop(suiteName) }
        let events = TrophyEventStore(defaults: suite)
        let standing = LeaderboardStandingCache(defaults: suite)
        let memo = TrophyInputsMemo()
        let center = TrophyUnlockCenter(
            ledger: UserDefaultsTrophyLedger(defaults: suite),
            events: events, standing: standing, inputsMemo: memo)
        let rows = Self.hangar10k
        center.enqueueNewUnlocks(from: Array(rows.reversed()))   // unsorted-ish app-root fetch
        #expect(center.fullInputsPasses == 1)
        let screenToken = TrophyInputsToken.of(rows, events: events, standing: standing)
        var screenPasses = 0
        let inputs = memo.inputs(for: screenToken) {
            screenPasses += 1
            return Trophies.inputs(from: rows, events: events, standing: standing)
        }
        #expect(screenPasses == 0, "a Hangar/Profile open after the launch diff must be a memo hit")
        #expect(inputs.totalCatches == rows.count)
    }

    /// The other direction: a screen filled the memo (e.g. the Hangar was
    /// opened before the center's re-diff ran). The center reuses the
    /// inputs, but still runs its bounded date probe for them, since no date
    /// pass has run for this token yet.
    @Test func centerReusesAScreensInputsButStillDates() {
        let (suiteName, suite) = makeSuite()
        defer { drop(suiteName) }
        let events = TrophyEventStore(defaults: suite)
        let standing = LeaderboardStandingCache(defaults: suite)
        let ledger = UserDefaultsTrophyLedger(defaults: suite)
        let memo = TrophyInputsMemo()
        // Two catches, so the one bounded probe finishes the date search and
        // writes into THIS test's ledger. (Counting probes via the global
        // `TrophyAchievementDates.prefixEvaluations` would race other suites,
        // which Swift Testing runs in parallel.)
        let rows = [newCatch(icao: "f00d01"), newCatch(icao: "f00d02")]
        let token = TrophyInputsToken.of(rows, events: events, standing: standing)
        memo.store(Trophies.inputs(from: rows, events: events, standing: standing), for: token)
        let center = TrophyUnlockCenter(ledger: ledger, events: events, standing: standing, inputsMemo: memo)
        center.enqueueNewUnlocks(from: rows)
        #expect(center.fullInputsPasses == 0)
        #expect(ledger.isSeeded)
        #expect(!ledger.achievedDates.isEmpty,
                "the bounded date probe must still run for the screen-filled inputs")
    }

    @Test func oneNewCatchDoesExactlyOneInputsPass() {
        let (suiteName, suite) = makeSuite()
        defer { drop(suiteName) }
        let center = makeCenter(in: suite)
        let rows = Self.hangar10k
        center.enqueueNewUnlocks(from: rows)
        let before = center.fullInputsPasses
        let caught = [newCatch()] + rows              // the catch-count task
        center.enqueueNewUnlocks(from: caught)
        #expect(center.fullInputsPasses == before + 1)
        // A re-diff of the same rows (a sheet close after the catch). The
        // post-geocode re-diff only fires after a stamp, so it always misses;
        // lateStampOnTheNewCatchDoesOneMorePass covers that.
        center.enqueueNewUnlocks(from: caught)
        #expect(center.fullInputsPasses == before + 1)
    }

    /// The first launch after an App Store update that bumps
    /// `Trophies.rosterVersion` (1.2.2 → 1.2.3 went 3 → 4): the ledger is
    /// already seeded, so the launch diff takes the reseed branch and grants
    /// the trophies the bump made earnable. That synchronous half is what a
    /// watchdog kill measures, so it must stay one inputs pass plus the one
    /// bounded date probe, with the rest parked for `finishAchievementDates`.
    /// Worst case on purpose: the previous build's ledger has no dates at
    /// all. The counts are the guard; the clock only catches one pass getting
    /// an order of magnitude more expensive.
    @Test func rosterBumpUpgradeLaunchIsOnePassAndBounded() {
        let (suiteName, suite) = makeSuite("test.budget.upgrade")
        defer { drop(suiteName) }
        let rows = Self.hangar10k
        let ledger = UserDefaultsTrophyLedger(defaults: suite)
        let events = TrophyEventStore(defaults: suite)
        let standing = LeaderboardStandingCache(defaults: suite)
        // The previous build's roster lacked four trophies this Hangar earns;
        // seed its ledger directly, so no date pass has run.
        let inputs = Trophies.inputs(from: rows, events: events, standing: standing)
        let granted = Set(Trophies.roster.filter { $0.isEarned(inputs: inputs) }.prefix(4).map(\.id))
        #expect(granted.count == 4, "precondition: the fixture earns trophies to grant")
        let previous = Trophies.rosterVersion - 1
        TrophyUnlock.seed(inputs: inputs, roster: Trophies.roster.filter { !granted.contains($0.id) }, into: ledger)
        ledger.markRosterVersion(previous)
        #expect(ledger.achievedDates.isEmpty)

        let center = TrophyUnlockCenter(ledger: ledger, events: events, standing: standing)
        // Read before and after in one synchronous stretch on the main actor,
        // so no other suite's search can land in between.
        let evaluationsBefore = TrophyAchievementDates.prefixEvaluations
        let seconds = Self.fastest(runs: 1) { center.enqueueNewUnlocks(from: rows) }
        let evaluations = TrophyAchievementDates.prefixEvaluations - evaluationsBefore
        print("[LargeHangarBudget] roster-bump upgrade launch @10k: \(Int(seconds * 1000)) ms")
        #expect(ledger.rosterVersion == Trophies.rosterVersion)
        // Four grants is past the card limit, so the reseed queues the one-time
        // recap instead of four cards (the roster-5 anti-flood rule).
        #expect(center.pendingEvents.isEmpty, "a reseed granting more than three queues no cards")
        #expect(Set(center.pendingRecap?.achievements.map(\.id) ?? []) == granted, "the reseed recaps the granted trophies")
        #expect(center.fullInputsPasses == 1)
        #expect(evaluations <= 1, "the upgrade launch ran \(evaluations) date passes synchronously; the rest belong in finishAchievementDates")
        #expect(seconds < Budget.upgradeLaunch10k,
                "the upgrade launch diff took \(seconds) s at 10k rows, over a ~10x-headroom ceiling of \(Budget.upgradeLaunch10k) s: one launch pass got an order of magnitude more expensive")
    }

    @Test func lateStampOnTheNewCatchDoesOneMorePass() {
        let (suiteName, suite) = makeSuite()
        defer { drop(suiteName) }
        let center = makeCenter(in: suite)
        let fresh = newCatch(icao: "f00d02")
        fresh.country = nil
        let rows = [fresh] + Self.hangar10k
        center.enqueueNewUnlocks(from: rows)
        let before = center.fullInputsPasses
        fresh.country = "Country 39"                  // the geocode's late stamp
        center.enqueueNewUnlocks(from: rows)
        #expect(center.fullInputsPasses == before + 1)
    }

    /// Profile re-renders on every @AppStorage write (`loadStanding` writes
    /// points + rank on each open). Those writes must not change the memo
    /// key; a weekly-win change (a trophy input) must.
    @Test func profileTokenIgnoresPointsAndRankWrites() {
        let (suiteName, suite) = makeSuite("test.budget.profile")
        defer { drop(suiteName) }
        let events = TrophyEventStore(defaults: suite)
        let standing = LeaderboardStandingCache(defaults: suite)
        let rows = Self.hangar10k
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let box = DerivedCacheBox<ProfileDerived>()
        var computes = 0
        // `streakOverride: nil` pins the key against the Debug-only
        // UserDefaults.standard override (`StreakDebug`), which a Debug test
        // run could see.
        @discardableResult
        func render(at date: Date) -> ProfileDerived {
            box.value(for: ProfileDerived.token(catches: rows, events: events, standing: standing,
                                                now: date, streakOverride: nil)) {
                computes += 1
                return ProfileDerived(catches: rows, events: events, standing: standing, now: date)
            }
        }
        let first = render(at: now)
        standing.update(from: MyStanding(rank: 12, points: 4_200))   // points/rank only
        render(at: now)
        render(at: now)
        #expect(computes == 1)
        standing.update(from: MyStanding(rank: 1, points: 4_300, weeklyWins: 1))
        render(at: now)
        #expect(computes == 2)
        // Two days on with no new catch: the key rolls over, the recompute
        // runs at the NEW date, and the streak it serves has lapsed. (The
        // fixture's newest catch is at `now` and ~33 rows land per day, so
        // the streak is live at `now`.)
        #expect(first.streak.current > 0, "precondition: a live streak at the newest catch")
        let later = render(at: now.addingTimeInterval(2 * 86_400))
        #expect(computes == 3)
        #expect(later.streak.current == 0)
    }

    // MARK: - 2. Wall-clock ceilings (min of 3, ~10x headroom)

    /// Budgets and the measurements behind them live in `Budget` below.
    @Test func trophyInputsWithinBudgetAt10k() {
        let t = Self.fullInputsPass10k
        print("[LargeHangarBudget] Trophies.inputs @10k: \(Int(t * 1000)) ms")
        #expect(t < Budget.inputs10k,
                "Trophies.inputs took \(t) s at 10k rows, over a ~10x-headroom ceiling of \(Budget.inputs10k) s: an order-of-magnitude slip, not runner noise")
    }

    @Test func hangarGroupingWithinBudgetAt10k() {
        let rows = Self.hangar10k
        let t = Self.fastest { Self.sink &+= HangarGrouping.group(rows, by: .recent).count }
        print("[LargeHangarBudget] HangarGrouping.group @10k: \(Int(t * 1000)) ms")
        #expect(t < Budget.grouping10k,
                "HangarGrouping.group took \(t) s at 10k rows, over a ~10x-headroom ceiling of \(Budget.grouping10k) s: an order-of-magnitude slip, not runner noise")
    }

    /// One keystroke on the Catches search field: filtering against the
    /// memoized index, which is all a keystroke does. Building the index is
    /// logged too; it runs once per Hangar change, inside the
    /// HangarRecentView memo, not per keystroke.
    @Test func catchesSearchKeystrokeWithinBudgetAt10k() {
        let rows = HangarGrouping.group(Self.hangar10k, by: .recent).first?.rows ?? []
        let build = Self.fastest { Self.sink &+= HangarGrouping.searchIndex(for: rows).count }
        let index = HangarGrouping.searchIndex(for: rows)
        let t = Self.fastest {
            Self.sink &+= HangarGrouping.search(rows, index: index, query: "epic boeing 737").count
        }
        print("[LargeHangarBudget] search index @10k: \(Int(build * 1000)) ms; keystroke: \(Int(t * 1000)) ms")
        #expect(t < Budget.searchKeystroke10k,
                "A Catches search keystroke took \(t) s at 10k catches, over a ~10x-headroom ceiling of \(Budget.searchKeystroke10k) s: an order-of-magnitude slip, not runner noise")
    }

    @Test func distinctMatchKeysWithinBudgetAt10k() {
        let rows = Self.hangar10k
        let t = Self.fastest { Self.sink &+= CardSets.distinctMatchKeys(for: rows).count }
        print("[LargeHangarBudget] CardSets.distinctMatchKeys @10k: \(Int(t * 1000)) ms")
        #expect(t < Budget.matchKeys10k,
                "distinctMatchKeys took \(t) s at 10k rows, over a ~10x-headroom ceiling of \(Budget.matchKeys10k) s: an order-of-magnitude slip, not runner noise")
    }

    /// Not a budget: logs what a memo-hit re-diff costs (the hashing pass)
    /// next to a full pass, for the PR record. Asserts only the ordering.
    @Test func memoHitIsCheaperThanAFullPass() {
        let rows = Self.hangar10k
        let (suiteName, suite) = makeSuite()
        defer { drop(suiteName) }
        let center = makeCenter(in: suite)
        center.enqueueNewUnlocks(from: rows)
        let hit = Self.fastest { center.enqueueNewUnlocks(from: rows) }
        let full = Self.fullInputsPass10k
        print("[LargeHangarBudget] re-diff @10k: memo hit \(Int(hit * 1000)) ms vs full inputs \(Int(full * 1000)) ms")
        #expect(hit < full)
    }

    /// Not a budget: logs what the token costs on the catch path, where both
    /// re-diffs (count task, post-geocode) miss and pay the hash ON TOP of a
    /// full pass. Asserts only the ordering: the token stays well under a
    /// full pass, or memoizing stops paying for itself.
    @Test func catchPathTokenOverheadIsLogged() {
        let rows = Self.hangar10k
        let token = Self.fastest { Self.sink &+= TrophyInputsToken.of(rows) }
        let full = Self.fullInputsPass10k
        print("[LargeHangarBudget] catch path @10k: token \(Int(token * 1000)) ms per diff (x2 per catch) on top of full inputs \(Int(full * 1000)) ms per diff")
        #expect(token < full)
    }

    // MARK: - 2b. What a render and a write cost the Hangar (2026-12)
    //
    // The scroll-stutter report: a field write to one catch (a backfill
    // fill) used to make all three kept-alive pages hash the Hangar and
    // re-derive, on the main thread, wherever the user was in a scroll; and
    // every plain re-render hashed the Hangar twice over. `HangarDerivedStore`
    // replaces the per-render hash with change signals. The counts below
    // are the regression guard; the timings are logged for the record and
    // bounded loosely like the rest of this file.

    private typealias RecentStore = HangarDerivedStore<HangarRecentView.Derived>

    private func recent(_ store: RecentStore, _ rows: [Catch], scroll: HangarScrollActivity? = nil) -> Int {
        store.value(for: rows, scroll: scroll) { rows, _ in HangarRecentView.derive(rows) }.0.count
    }

    @Test func fingerprintAndTokenWithinBudgetAt10k() {
        let rows = Self.hangar10k
        let fingerprint = Self.fastest { Self.sink &+= CatchFingerprint.of(rows) }
        let token = Self.fastest { Self.sink &+= TrophyInputsToken.of(rows) }
        print("[LargeHangarBudget] hashing @10k: CatchFingerprint \(Self.ms(fingerprint)) ms, TrophyInputsToken \(Self.ms(token)) ms")
        #expect(fingerprint < Budget.hash10k,
                "CatchFingerprint.of took \(fingerprint) s at 10k rows, over a ~10x-headroom ceiling of \(Budget.hash10k) s")
        #expect(token < Budget.hash10k,
                "TrophyInputsToken.of took \(token) s at 10k rows, over a ~10x-headroom ceiling of \(Budget.hash10k) s")
    }

    /// The full cache-miss path of each list page: what the Hangar pays on
    /// open, and again whenever the catches really changed.
    @Test func pageDerivationsWithinBudgetAt10k() {
        let rows = Self.hangar10k
        let recent = Self.fastest { Self.sink &+= HangarRecentView.derive(rows).0.count }
        let sets = Self.fastest { Self.sink &+= SetsBrowser.computeScored(rows).count }
        print("[LargeHangarBudget] page derivation @10k: Catches \(Self.ms(recent)) ms, Sets \(Self.ms(sets)) ms")
        #expect(recent < Budget.recentDerive10k,
                "The Catches page derivation took \(recent) s at 10k rows, over a ~10x-headroom ceiling of \(Budget.recentDerive10k) s")
        #expect(sets < Budget.setsDerive10k,
                "The Sets page derivation took \(sets) s at 10k rows, over a ~10x-headroom ceiling of \(Budget.setsDerive10k) s")
    }

    /// A plain re-render (segment switch, search keystroke, a parent body
    /// pass) hashes nothing and derives nothing.
    @Test func plainRerenderIsACacheHitWithoutHashing() {
        let rows = Self.hangar10k
        let store = RecentStore()
        Self.sink &+= recent(store, rows)
        let before = Self.fastest { Self.sink &+= CatchFingerprint.of(rows) }   // the old per-render cost, per page
        let after = Self.fastest { Self.sink &+= self.recent(store, rows) }
        print("[LargeHangarBudget] plain re-render of one page @10k: before \(Self.ms(before)) ms (content hash), after \(Self.ms(after)) ms (identity check)")
        #expect(store.computeCount == 1)
        #expect(store.hashCount == 1, "a re-render hashed the Hangar")
        #expect(after < Budget.rerender10k,
                "A plain re-render took \(after) s at 10k rows, over the ceiling of \(Budget.rerender10k) s")
    }

    /// A backfill-style write to a row while the Catches list is scrolling:
    /// no hash and no derivation on the main thread until the scroll stops,
    /// then exactly one of each, for the visible page only.
    @Test func writeDuringAScrollDoesNotRederiveUntilIdle() async {
        let fresh = newCatch(icao: "f00d03")
        let rows = [fresh] + Self.hangar10k
        let scroll = HangarScrollActivity()
        let visible = RecentStore()
        let hidden = HangarDerivedStore<SetsBrowser.Scored>()
        func hiddenValue(active: Bool) {
            Self.sink &+= hidden.value(for: rows, isActive: active, scroll: scroll) { rows, _ in
                SetsBrowser.computeScored(rows)
            }.count
        }
        Self.sink &+= recent(visible, rows, scroll: scroll)
        hiddenValue(active: false)

        // What the same write cost before: every page re-hashed and re-derived.
        let before = Self.fastest {
            Self.sink &+= CatchFingerprint.of(rows)
            Self.sink &+= HangarRecentView.derive(rows).0.count
            Self.sink &+= CatchFingerprint.of(rows)
            Self.sink &+= SetsBrowser.computeScored(rows).count
            Self.sink &+= TrophyInputsToken.of(rows)
        }

        scroll.setScrolling(true, id: "recent")
        fresh.originIcao = "KSFO"          // the fill
        fresh.destIcao = "KLAX"
        try? await Task.sleep(for: .milliseconds(600))
        let during = Self.fastest {
            Self.sink &+= self.recent(visible, rows, scroll: scroll)   // the re-render the write causes
            hiddenValue(active: false)
        }
        #expect(visible.computeCount == 1 && visible.hashCount == 1, "the visible page re-derived mid-scroll")
        #expect(hidden.computeCount == 1 && hidden.hashCount == 1, "a hidden page re-derived mid-scroll")

        scroll.setScrolling(false, id: "recent")
        let clock = ContinuousClock()
        var idle = Duration.zero
        for _ in 0..<300 where visible.hashCount == 1 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        // Catches reads the route for its search index, so it re-derived.
        #expect(visible.computeCount == 2, "exactly one re-derive once the scroll stopped")
        // Time one more pass like it: write during a scroll, let the store
        // notice, then run the deferred pass by hand.
        scroll.setScrolling(true, id: "recent")
        fresh.originIcao = "KOAK"
        try? await Task.sleep(for: .milliseconds(200))
        idle = clock.measure { visible.refreshIfStale() }
        scroll.setScrolling(false, id: "recent")
        #expect(visible.computeCount == 3)
        #expect(hidden.computeCount == 1, "a hidden page stays stale until shown")
        hiddenValue(active: true)
        for _ in 0..<300 where hidden.hashCount == 1 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(hidden.hashCount == 2)
        print("[LargeHangarBudget] one field write @10k, main thread: before \(Self.ms(before)) ms at once (plus Trophies.inputs \(Self.ms(Self.fullInputsPass10k)) ms unless memoized); after \(Self.ms(during)) ms during the scroll, then \(Self.ms(Self.seconds(idle))) ms once it stops (visible page only)")
    }

    private static func ms(_ seconds: Double) -> String {
        seconds < 0.01 ? String(format: "%.2f", seconds * 1000) : String(Int(seconds * 1000))
    }

    private static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    // MARK: - 3. Growth (2.5k → 10k under 10x)

    @Test func trophyInputsScalesLinearly() {
        let small = Self.hangar2500
        let large = Self.hangar10k
        let tSmall = Self.fastest { Self.sink &+= Trophies.inputs(from: small).totalCatches }
        let tLarge = Self.fastest { Self.sink &+= Trophies.inputs(from: large).totalCatches }
        let ratio = tLarge / tSmall
        print("[LargeHangarBudget] Trophies.inputs 2.5k \(Int(tSmall * 1000)) ms → 10k \(Int(tLarge * 1000)) ms (\(ratio)x)")
        #expect(ratio < 10, "4x the rows cost \(ratio)x (linear ≈ 4x, quadratic ≈ 16x) — something went quadratic")
    }

    // No growth check for HangarGrouping: at ~110-220 ms per 10k it sits at
    // the noise floor (one calibration run measured 20k FASTER than 10k), so
    // a ratio on it would flap. Its absolute budget above still guards it.

    /// Ceilings in seconds, ~10x the Debug iPhone 17 simulator measurement
    /// at 10k rows (min of 3, 2026-10-22, with five other builders' test runs
    /// sharing the Mac): inputs 0.60-0.95 s, grouping 0.11-0.20 s, match
    /// keys 0.03-0.06 s (floored at 1 s — too short to bound tightly without
    /// flaps). The roster-bump upgrade launch (an inputs pass plus a ~10k-row
    /// prefix pass; a single run, not min of 3, because a second run would
    /// find the ledger already stamped) measured 1.84 s on 2026-10-24 with a
    /// simulator build running alongside, so its ceiling is ~10x that. The
    /// clock is not what catches a launch running the full date search: 20
    /// passes measured ~9 s, under it. The pass counts catch that.
    /// Deliberately generous: these gate the required CI check on a
    /// shared runner. If one ever trips on noise, raise it; the pass-count
    /// tests above are the precise guard.
    private enum Budget {
        static let inputs10k = 10.0
        static let grouping10k = 2.0
        static let matchKeys10k = 1.0
        static let searchKeystroke10k = 0.5
        static let upgradeLaunch10k = 20.0
        // 2026-12 (see "2b"), ~10x the Debug iPhone Air simulator at 10k rows
        // on 2026-12-12 with three other sessions' builds sharing the Mac:
        // content hash 0.20-0.24 s, Catches derivation 0.21-0.22 s, Sets
        // 0.32-0.35 s. A plain re-render measured 2-8 ms; its ceiling only
        // catches the per-render hash coming back (0.2 s), which the
        // hash-count assertion catches exactly.
        static let hash10k = 2.5
        static let recentDerive10k = 2.5
        static let setsDerive10k = 3.5
        static let rerender10k = 0.1
    }
}
