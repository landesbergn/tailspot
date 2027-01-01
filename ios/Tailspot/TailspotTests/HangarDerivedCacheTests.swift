//
//  HangarDerivedCacheTests.swift
//  TailspotTests
//
//  Pins the Hangar memoization seam: the fingerprint must be stable for
//  unchanged data (that's what makes segment switches cache hits) and
//  must change when any derivation-relevant field changes (that's what
//  makes the cache staleness-free — a backfill fill or delete forces a
//  recompute with no counter plumbing).
//

import Testing
import Foundation
import SwiftData
@testable import Tailspot

@MainActor
struct HangarDerivedCacheTests {

    // Unmanaged @Model instances — deliberately NO ModelContainer/insert.
    // The fingerprint only reads stored fields, and a container created
    // inside a test must be retained for the life of every context/model
    // that touches it or SwiftData traps later on a change-notification
    // timer (this crashed the whole suite run on 2026-07-19).
    private func makeCatch(icao24: String) -> Catch {
        Catch(
            icao24: icao24, callsign: "UAL1", model: "737-800", manufacturer: "Boeing",
            caughtAt: Date(timeIntervalSince1970: 1_700_000_000),
            observerLat: 37.87, observerLon: -122.27, slantDistanceMeters: 5000
        )
    }

    @Test func fingerprintStableForUnchangedData() {
        let catches = [makeCatch(icao24: "a1b2c3"), makeCatch(icao24: "d4e5f6")]
        #expect(CatchFingerprint.of(catches) == CatchFingerprint.of(catches))
    }

    @Test func fingerprintChangesOnBackfillStyleFieldEdit() {
        let c = makeCatch(icao24: "a1b2c3")
        let before = CatchFingerprint.of([c])
        c.typecode = "B738"   // what CatchBackfill fills — must bust the cache
        #expect(CatchFingerprint.of([c]) != before)
    }

    @Test func fingerprintChangesOnInsertAndOrder() {
        let a = makeCatch(icao24: "a1b2c3")
        let b = makeCatch(icao24: "d4e5f6")
        #expect(CatchFingerprint.of([a]) != CatchFingerprint.of([a, b]))
        // Order-sensitive on purpose: grouped rows are order-derived.
        #expect(CatchFingerprint.of([a, b]) != CatchFingerprint.of([b, a]))
    }

    @Test func cacheBoxRecomputesOnlyOnTokenChange() {
        let box = DerivedCacheBox<Int>()
        var computes = 0
        #expect(box.value(for: 1) { computes += 1; return 10 } == 10)
        #expect(box.value(for: 1) { computes += 1; return 99 } == 10)  // hit: stale closure ignored
        #expect(computes == 1)
        #expect(box.value(for: 2) { computes += 1; return 20 } == 20)  // miss: recompute
        #expect(computes == 2)
    }

    // MARK: - HangarDerivedStore (change-driven, not hashed per render)

    /// Lets the store's MainActor hops (Observation callback, refresh task)
    /// run. Never a RunLoop spin: that stalls every MainActor test.
    private func settle(_ store: HangarDerivedStore<Int>, until done: () -> Bool) async {
        for _ in 0..<200 where !done() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func derive(_ store: HangarDerivedStore<Int>, _ catches: [Catch],
                        isActive: Bool = true, scroll: HangarScrollActivity? = nil,
                        extraToken: Int = 0) -> Int {
        store.value(for: catches, extraToken: extraToken, isActive: isActive, scroll: scroll) { rows, _ in
            rows.filter { $0.typecode != nil }.count
        }
    }

    @Test func plainRerenderNeitherHashesNorDerives() {
        let catches = [makeCatch(icao24: "a1b2c3"), makeCatch(icao24: "d4e5f6")]
        let store = HangarDerivedStore<Int>()
        #expect(derive(store, catches) == 0)
        for _ in 0..<5 { _ = derive(store, catches) }
        #expect(store.computeCount == 1)
        #expect(store.hashCount == 1, "a re-render must not hash the Hangar")
    }

    /// Profile stays alive under the Map and re-renders several times a
    /// second there; hashing 906 catches each time made the map stutter.
    @Test func profileRerenderReadsNoCatches() async {
        let c = makeCatch(icao24: "a1b2c3")
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let store = HangarDerivedStore<ProfileDerived>()
        for _ in 0..<20 { _ = ProfileDerived.current([c], in: store, now: now) }
        #expect(store.computeCount == 1)
        #expect(store.hashCount == 1)

        // The bonus-round answer lands after the row is saved.
        c.guessCorrect = true
        for _ in 0..<200 where store.computeCount < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(store.computeCount == 2, "a changed catch still updates Profile")

        // A new day changes the streak with no catch changing.
        _ = ProfileDerived.current([c], in: store, now: now.addingTimeInterval(2 * 86_400))
        #expect(store.computeCount == 3)
    }

    @Test func insertAndDeleteRederiveInTheSameRender() {
        let a = makeCatch(icao24: "a1b2c3")
        let b = makeCatch(icao24: "d4e5f6")
        b.typecode = "B738"
        let store = HangarDerivedStore<Int>()
        #expect(derive(store, [a]) == 0)
        #expect(derive(store, [b, a]) == 1)   // insert
        #expect(derive(store, [a]) == 0)      // delete: gone this frame
        #expect(store.computeCount == 3)
    }

    @Test func extraTokenChangeRederivesAtOnce() {
        let catches = [makeCatch(icao24: "a1b2c3")]
        let store = HangarDerivedStore<Int>()
        _ = derive(store, catches, extraToken: 1)
        _ = derive(store, catches, extraToken: 1)
        _ = derive(store, catches, extraToken: 2)
        #expect(store.computeCount == 2)
    }

    /// The scroll-stutter fix: a field write (a backfill fill) while a list
    /// is scrolling does NOT re-derive. The page keeps its rows until the
    /// scroll stops, then picks the change up.
    @Test func fieldWriteWhileScrollingWaitsForIdle() async {
        let c = makeCatch(icao24: "a1b2c3")
        let catches = [c, makeCatch(icao24: "d4e5f6")]
        let scroll = HangarScrollActivity()
        let store = HangarDerivedStore<Int>()
        #expect(derive(store, catches, scroll: scroll) == 0)

        scroll.setScrolling(true, id: "recent")
        c.typecode = "B738"
        try? await Task.sleep(for: .milliseconds(600))   // well past the idle settle
        #expect(derive(store, catches, scroll: scroll) == 0, "still the pre-write value")
        #expect(store.computeCount == 1, "no re-derive while the list scrolls")

        scroll.setScrolling(false, id: "recent")
        await settle(store) { store.computeCount == 2 }
        #expect(store.computeCount == 2)
        #expect(derive(store, catches, scroll: scroll) == 1)
    }

    /// A hidden page stays stale until it is shown.
    @Test func hiddenPageRederivesOnlyWhenShown() async {
        let c = makeCatch(icao24: "a1b2c3")
        let scroll = HangarScrollActivity()
        let store = HangarDerivedStore<Int>()
        _ = derive(store, [c], isActive: false, scroll: scroll)
        c.typecode = "B738"
        try? await Task.sleep(for: .milliseconds(600))
        #expect(store.computeCount == 1)
        #expect(derive(store, [c], isActive: true, scroll: scroll) == 0)   // the switch itself is instant
        await settle(store) { store.computeCount == 2 }
        #expect(derive(store, [c], isActive: true, scroll: scroll) == 1)
    }

    /// A change that touches nothing the page reads costs one hashing pass
    /// and no derivation (and so no re-render).
    @Test func irrelevantChangeHashesButDoesNotRederive() async {
        let c = makeCatch(icao24: "a1b2c3")
        let store = HangarDerivedStore<Int>()
        _ = derive(store, [c])
        NotificationCenter.default.post(name: ModelContext.didSave, object: nil)
        await settle(store) { store.hashCount >= 2 }
        // `>=`: suites run in parallel, and any other test's save posts the
        // same notification.
        #expect(store.hashCount >= 2)
        #expect(store.computeCount == 1)
    }

    /// A refetch that returns the same catches in another order is not an
    /// insert or delete: it must not re-derive in the render.
    @Test func reorderedRowsDoNotRederiveInTheRender() async {
        let a = makeCatch(icao24: "a1b2c3")
        let b = makeCatch(icao24: "d4e5f6")
        let scroll = HangarScrollActivity()
        scroll.setScrolling(true, id: "recent")
        let store = HangarDerivedStore<Int>()
        _ = derive(store, [a, b], scroll: scroll)
        _ = derive(store, [b, a], scroll: scroll)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(store.computeCount == 1 && store.hashCount == 1)
        scroll.setScrolling(false, id: "recent")
        await settle(store) { store.hashCount >= 2 }
        #expect(store.hashCount >= 2, "checked once the scroll stopped")
    }

    @Test func fingerprintCoversIataCodes() {
        let c = makeCatch(icao24: "a1b2c3")
        c.originIcao = "KSFO"; c.destIcao = "KLAX"
        let before = CatchFingerprint.of([c])
        c.originIata = "SFO"   // the backfill's translation fill; the search index reads it
        #expect(CatchFingerprint.of([c]) != before)
    }

    /// Later writes keep being noticed: the Observation registration is
    /// renewed by each hashing pass.
    @Test func secondWriteAfterARefreshIsAlsoPickedUp() async {
        let c = makeCatch(icao24: "a1b2c3")
        let store = HangarDerivedStore<Int>()
        #expect(derive(store, [c]) == 0)
        c.typecode = "B738"
        await settle(store) { store.computeCount == 2 }
        #expect(derive(store, [c]) == 1)
        c.typecode = nil
        await settle(store) { store.computeCount == 3 }
        #expect(derive(store, [c]) == 0)
    }

    @Test func scrollActivityWaitsForEveryListToStop() async {
        let scroll = HangarScrollActivity()
        scroll.setScrolling(true, id: "recent")
        scroll.setScrolling(true, id: "sets")
        scroll.setScrolling(false, id: "recent")
        #expect(scroll.isScrolling)
        var returned = false
        let waiter = Task { await scroll.waitForIdle(settle: .milliseconds(20), poll: .milliseconds(5)); returned = true }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!returned)
        scroll.setScrolling(false, id: "sets")
        await waiter.value
        #expect(returned)
    }

    /// The trophy token's two halves recombine to the token every other
    /// caller computes in one go, or the shared inputs memo would miss.
    @Test func trophyTokenHalvesMatchTheWholeToken() {
        let catches = [makeCatch(icao24: "a1b2c3"), makeCatch(icao24: "d4e5f6")]
        let whole = TrophyInputsToken.of(catches)
        let halves = TrophyInputsToken.of(
            rowsToken: TrophyInputsToken.rowsToken(catches),
            storesToken: TrophyInputsToken.storesToken())
        #expect(whole == halves)
    }
}
