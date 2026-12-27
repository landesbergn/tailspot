//
//  CatchCountParityTests.swift
//  TailspotTests
//
//  Numbers that appear on more than one screen must agree: the catch count
//  and the streak. Plus two whole-Hangar checks on the trophies: the work
//  one pass does, and that every trophy can be earned.
//

import Foundation
import Testing
@testable import Tailspot

@Suite("One number everywhere")
struct CatchCountParityTests {

    /// Monday 2026-11-02, noon in the current zone.
    private static let monday = Calendar.current.date(
        from: DateComponents(year: 2026, month: 11, day: 2, hour: 12))!

    private func makeCatch(_ icao: String, callsign: String, at date: Date,
                           typecode: String? = "B738") -> Catch {
        Catch(icao24: icao, callsign: callsign, model: nil, manufacturer: nil, caughtAt: date,
              observerLat: 37.8, observerLon: -122.27, slantDistanceMeters: 5000,
              typecode: typecode)
    }

    // Past bug (#529): the Hangar pill said 858 catches and the filter sheet
    // 791, because some screens counted records and some counted airframes.
    // The fixture gives records, planes and catches three different totals.
    @Test("every surface that says N catches says the same N")
    func everySurfaceCountsCatchesTheSame() throws {
        func day(_ n: Int, _ minutes: Double = 0) -> Date {
            Calendar.current.date(byAdding: .day, value: n, to: Self.monday)!
                .addingTimeInterval(minutes * 60)
        }
        let rows = [
            makeCatch("aaa", callsign: "SWA1", at: day(0)),
            makeCatch("aaa", callsign: "SWA2", at: day(0, 30)),   // same plane, same day
            makeCatch("AAA", callsign: "SWA3", at: day(2)),       // same plane, later day
            makeCatch("bbb", callsign: "UAL1", at: day(1)),
            makeCatch("bbb", callsign: "UAL2", at: day(1, 90)),
            makeCatch("ccc", callsign: "DAL1", at: day(3)),
        ]
        let catches = 4
        #expect(rows.count == 6 && Set(rows.map { $0.icao24.lowercased() }).count == 3)
        #expect(Streaks.catchCount(rows) == catches)

        let weekStart = Streaks.dayKey(for: Self.monday)
        let recap = try #require(WeeklyRecap.week(startingAt: weekStart, catches: rows, currentStreak: 0))
        let surfaces: [String: Int] = [
            "Profile": ProfileStats(catches: rows).totalCatches,
            "Hangar cards": HangarGrouping.group(rows, by: .catches).reduce(0) { $0 + $1.rows.count },
            "Trophy progress": Trophies.inputs(from: rows).catchCount,
            "Weekly recap": recap.catchCount,
            "Weekly reminder": HangarBackgroundWork.reminderFacts(
                rows: rows, weekStartKey: weekStart, timeZone: .current).weekCatchCount,
        ]
        for (surface, count) in surfaces {
            #expect(count == catches, "\(surface) counts \(count)")
        }
        let centurion = try #require(Trophies.roster.first { $0.id == "centurion" })
        #expect(centurion.progress(Trophies.inputs(from: rows)) == catches)
    }

    // Past bug (2026-08-21): Profile showed a 12-day streak and the next
    // reveal said 26. The reveal works the number out before the new row is
    // in its list; Profile reads the list afterwards.
    @Test("the reveal's streak is the Profile's streak after the catch")
    func revealAndProfileAgreeOnTheStreak() {
        let now = Self.monday
        func daysAgo(_ n: Int) -> Date { Calendar.current.date(byAdding: .day, value: -n, to: now)! }
        for gaps in [[1, 2, 3], [0, 1, 2], [2, 3], [], [1, 3, 4]] {
            let prior = gaps.map { makeCatch("d\($0)", callsign: "X\($0)", at: daysAgo($0)) }
            let fresh = makeCatch("new", callsign: "NEW1", at: now)
            let reveal = Streaks.summary(catches: prior,
                                         assumingCatchOn: Streaks.dayKey(for: now), asOf: now)
            let profile = ProfileDerived(catches: prior + [fresh], now: now).streak
            #expect(reveal == profile, "caught \(gaps) days ago")
        }
    }

    // MARK: Trophies

    // Past bug (1.1.1): the set check scanned every catch for every locked
    // slot, 2.7 s on a big Hangar at launch and on every catch. Counted, not
    // timed: the work may grow with the types caught, not with the catches.
    @Test("a trophy pass does no more set matching on a ten times bigger Hangar")
    func setMatchingDoesNotGrowWithTheHangar() {
        let types = ["B738", "A320", "B77W", "C172", "E75L", "A388"]
        func comparisons(_ count: Int) -> Int {
            let rows = (0..<count).map { i in
                makeCatch(String(format: "e%05x", i), callsign: "T\(i)",
                          at: Self.monday.addingTimeInterval(Double(i) * 60),
                          typecode: types[i % types.count])
            }
            let work = CardSets.MatchWork()
            CardSets.$matchWork.withValue(work) { _ = Trophies.inputs(from: rows) }
            return work.comparisons
        }
        let small = comparisons(60)
        #expect(small > 0)
        #expect(comparisons(600) == small)
    }

    /// Trophies nobody can earn today, each with the reason.
    private static let unearnable = [
        // KNOWN GAP, found 2026-12-27: a press catches at most
        // `maxCatchTargets` (3) planes under the live catch rule, and the
        // trophy asks for 5. Raising the cap or changing the trophy is a
        // product decision; delete this line when it is made.
        "quintet": "needs 5 planes in one press, the press is capped at 3",
    ]

    // Past bugs (PRs #355-#370): Heritage, Living History, Full Deck and
    // Constellation shipped unearnable, because nothing in the real data ever
    // produced the number they read. Here a spotter catches every type in the
    // catalog, in presses as big as the app allows, at all hours, everywhere.
    @Test("every hand-made trophy can be earned from a Hangar the app can produce")
    func everyTrophyIsReachable() throws {
        let extras = Array(repeating: "B738", count: 400) + Array(repeating: "B77W", count: 150)
            + Array(repeating: "E75L", count: 150)
        let types = AircraftNaming.table.keys.sorted() + extras
        let operators = (0..<110).map { "Airline \($0)" } + ["FedEx"]
        let midnight = Calendar.current.startOfDay(for: Self.monday)
        let rows = types.enumerated().map { i, typecode in
            let press = i / maxCatchTargets
            let day = Calendar.current.date(byAdding: .day, value: press / 8, to: midnight)!
            let name = AircraftNaming.table[typecode]
            let row = Catch(
                icao24: i == types.count - 1 ? "f00000" : String(format: "f%05x", i),
                callsign: "T\(i)", model: name?.model, manufacturer: name?.make,
                operatorName: operators[(i / 2) % operators.count],
                caughtAt: day.addingTimeInterval(Double((press * 5) % 24) * 3600),
                observerLat: 37.8, observerLon: -122.27,
                slantDistanceMeters: i % 10 == 0 ? 26_000 : 5000, typecode: typecode,
                altitudeMeters: i % 2 == 0 ? 500 : 12_500, velocityMps: 280,
                placeName: "Place \(i % 60)", country: i % 2 == 0 ? "US" : "ID")
            if i < 60 { row.guessCorrect = true }
            return row
        }
        rows[0].setNotable(NotablePlane(kind: "team", label: "Team plane", name: nil))

        let defaults = try #require(UserDefaults(suiteName: "reachable.\(UUID().uuidString)"))
        let events = TrophyEventStore(defaults: defaults)
        events.record(.groundedCatchAttempt)
        let standing = LeaderboardStandingCache(defaults: defaults)
        standing.update(from: MyStanding(rank: 1, points: 1, weeklyWins: 3, everToppedAllTime: true))

        let inputs = Trophies.inputs(from: rows, events: events, standing: standing)
        let locked = Trophies.handRoster.filter { !$0.isEarned(inputs: inputs) }.map(\.id)
        #expect(Set(locked) == Set(Self.unearnable.keys))
    }
}
