//
//  HangarDerivedCache.swift
//  Tailspot
//
//  Memoization for the Hangar pages' derived data (grouped rows, set
//  progress, trophy inputs).
//
//  Why this exists (2026-07-19 field report: segment switches lag): the
//  Sets / Recent / Trophies segment selection lives in HangarView, so
//  EVERY switch re-evaluates HangarView's body — and with it all three
//  kept-alive @Query pages. Each page's body used to re-run its full
//  derivation (HangarGrouping over all catches, set progress across all
//  families, Trophies.inputs) on the main thread mid-transition, every
//  switch, even though the catch data hadn't changed.
//
//  Two generations of the fix live here:
//
//   • `CatchFingerprint` + `DerivedCacheBox` (2026-07): a cache keyed by a
//     CONTENT fingerprint of the catches, hashed in the body. No staleness
//     risk, but the hash itself is a pass over every catch on every render.
//     Still used where a screen renders rarely (Set detail).
//
//   • `HangarDerivedStore` + `HangarScrollActivity` (2026-12, field report:
//     the Catches list stutters and stops on a Hangar of thousands): the
//     three Hangar pages, and Profile (2026-12-31). The fingerprint is
//     still what decides "changed", but it is evaluated when a change
//     signal fires, not per render, and a field write waits for the scroll
//     to stop. `metrickit_hang` stacks from a big Hangar put the hangs in
//     `HangarRecentView.body` → the old
//     per-render `derived` getter.
//

import Foundation
import SwiftData
import SwiftUI

/// Order-sensitive content hash over every `Catch` field the Hangar's
/// derived views read (row grouping/dedupe, sets matching, rarity,
/// trophy inputs). A few string hashes per row: far cheaper than the
/// derivations it guards, but still a pass over every catch (measured in
/// LargeHangarBudgetTests), so the Hangar pages no longer run it per body
/// eval — see `HangarDerivedStore`.
///
/// Over-inclusive on purpose: hashing a field no derivation reads costs
/// a spurious recompute (rare, harmless); missing one would serve stale
/// rows. Excluded only: photo focus/filename (render-path concerns with
/// their own caches) and the observer coordinates (no derivation reads
/// them).
enum CatchFingerprint {
    static func of(_ catches: [Catch]) -> Int {
        var hasher = Hasher()
        hasher.combine(catches.count)
        for c in catches { combine(c, into: &hasher) }
        return hasher.finalize()
    }

    /// The per-row field list, shared with `TrophyInputsToken` (which hashes
    /// rows one at a time to stay order-independent) so the two can't drift.
    /// `inout Hasher`: the caller's hasher is mutated in place, not copied.
    static func combine(_ c: Catch, into hasher: inout Hasher) {
        hasher.combine(c.icao24)
        hasher.combine(c.callsign)
        hasher.combine(c.model)
        hasher.combine(c.manufacturer)
        hasher.combine(c.operatorName)
        hasher.combine(c.caughtAt)
        hasher.combine(c.slantDistanceMeters)
        hasher.combine(c.rarity)
        hasher.combine(c.aircraftType)
        hasher.combine(c.registration)
        hasher.combine(c.typecode)
        hasher.combine(c.category)
        hasher.combine(c.altitudeMeters)
        hasher.combine(c.velocityMps)
        hasher.combine(c.originIcao)
        hasher.combine(c.destIcao)
        // The IATA display codes are filled later than the ICAO pair (the
        // backfill's translation fill), and the search index reads them.
        hasher.combine(c.originIata)
        hasher.combine(c.destIata)
        hasher.combine(c.placeName)
        hasher.combine(c.country)
        hasher.combine(c.suspectReason)
        // The notable flag can change after the row exists (the upload
        // response); the search index and the trophy inputs both read it.
        hasher.combine(c.notableKind)
        hasher.combine(c.notableLabel)
        hasher.combine(c.notableName)
        // The server's answer (ServerScore.swift) lands after the row exists
        // and moves the tier, the points and first-of-type.
        hasher.combine(c.serverSyncedAt)
        hasher.combine(c.serverRarity)
        hasher.combine(c.serverPoints)
        hasher.combine(c.serverFirstOfType)
        hasher.combine(c.serverGuessCorrect)
        hasher.combine(c.serverPressSize)
    }
}

/// Token-keyed memo cell for a view's derived data. Held in `@State` so
/// the SAME box survives body re-evaluations; mutating a reference type's
/// properties during a body eval is legal (it's not a state write, so it
/// can't invalidate or loop). On a token match `value(for:compute:)` is
/// a comparison + return; on a miss it runs `compute` once and stores.
final class DerivedCacheBox<Value> {
    private var token: Int?
    private var cached: Value?

    func value(for token: Int, compute: () -> Value) -> Value {
        if self.token == token, let cached { return cached }
        let fresh = compute()
        self.token = token
        self.cached = fresh
        return fresh
    }
}

#if DEBUG
/// Reads of any Hangar page's derived data, for the test that proves
/// scrolling a list makes none (a page reads it once per body, never per
/// row).
@MainActor
enum HangarDerivedReads {
    static var count = 0
}
#endif

// MARK: - Scroll activity

/// Whether any Hangar list is being scrolled right now. Owned by
/// `HangarView`, handed to its pages through the environment. Work that
/// would stall the main thread (re-deriving the rows of a 10k-catch Hangar,
/// writing backfilled fields) waits on `waitForIdle()` so it lands between
/// scrolls, not during one.
@MainActor
final class HangarScrollActivity {
    /// Ids of the scroll views currently dragging or coasting.
    private var scrolling: Set<String> = []

    var isScrolling: Bool { !scrolling.isEmpty }

    func setScrolling(_ active: Bool, id: String) {
        if active { scrolling.insert(id) } else { scrolling.remove(id) }
    }

    /// Returns once no list has scrolled for `settle`. Also returns when the
    /// calling task is cancelled, so a caller that must finish its work on
    /// the way out (the backfill) can.
    func waitForIdle(
        settle: Duration = .milliseconds(250),
        poll: Duration = .milliseconds(100)
    ) async {
        while !Task.isCancelled {
            if isScrolling {
                try? await Task.sleep(for: poll)
                continue
            }
            try? await Task.sleep(for: settle)
            if !isScrolling { return }
        }
    }
}

extension EnvironmentValues {
    /// The enclosing Hangar's scroll tracker; nil outside the Hangar (the
    /// Profile's Sets screen), where deferred work just runs on the next turn.
    @Entry var hangarScrollActivity: HangarScrollActivity? = nil
}

extension View {
    /// Reports this scroll view's dragging/coasting to the Hangar's
    /// `HangarScrollActivity`, under `id`.
    func reportsHangarScroll(id: String) -> some View {
        modifier(HangarScrollReporter(id: id))
    }
}

private struct HangarScrollReporter: ViewModifier {
    let id: String
    @Environment(\.hangarScrollActivity) private var activity

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase in
                activity?.setScrolling(phase != .idle, id: id)
            }
            .onDisappear { activity?.setScrolling(false, id: id) }
    }
}

// MARK: - Derived store

/// A Hangar page's derived data (grouped rows, set progress, trophy
/// content), recomputed when the catches CHANGE instead of checked on every
/// render.
///
/// `DerivedCacheBox` keys on a content fingerprint the page hashes in its
/// body. At 10k catches that hash alone is tens of milliseconds per render,
/// and any write to a catch re-ran it plus the full derivation on all three
/// kept-alive pages at once, wherever the user was in a scroll. This store
/// keeps the fingerprint as the source of truth but only evaluates it when
/// something says the catches may have changed:
///
///  • the rows themselves differ from last time (an insert or a delete):
///    recomputed at once, in the body, as before. A row that is gone must
///    leave the list in the same frame.
///  • a field of a row changed (Observation fires for the fields the
///    fingerprint read), or any model context saved: the store is marked
///    stale and re-checks LATER: once the page is the visible one and no
///    list is scrolling. Until then the page keeps showing what it has.
///    Rows render their own text live from the `Catch`, so the only thing
///    that can lag is ordering, search matches and counts, by well under a
///    second after the scroll stops.
///
/// A re-check hashes first and recomputes only if the hash moved, so a save
/// that touched nothing the page reads (an upload stamp) costs one hashing
/// pass at idle and no re-render.
///
/// Held in `@State`. A plain render (segment switch, search keystroke) costs
/// one identity comparison of the row array.
@MainActor
@Observable
final class HangarDerivedStore<Value> {
    /// Bumped when a deferred refresh installs a new value. Read in
    /// `value(for:)`, so the page's body re-evaluates and picks it up.
    private var deferredRevision = 0

    @ObservationIgnored private var value: Value?
    @ObservationIgnored private var rows: [Catch] = []
    @ObservationIgnored private var rowsWereAttached = false
    @ObservationIgnored private var extraToken = 0
    @ObservationIgnored private var fingerprint = 0
    @ObservationIgnored private var stale = false
    /// The store is stale only because a context saved (no hashed field is
    /// known to have changed).
    @ObservationIgnored private var saveOnly = false
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var scroll: HangarScrollActivity?
    @ObservationIgnored private var hash: ([Catch]) -> Int = CatchFingerprint.of
    @ObservationIgnored private var compute: (([Catch], Int) -> Value)?
    /// Invalidates Observation callbacks registered by earlier hashes.
    @ObservationIgnored private var trackingGeneration = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var saveObserver: NotificationObserver?

    /// How many times the derivation has run. Not observable; a page reads
    /// it after `value(for:)` to key work on "the content changed". Tests
    /// read it to pin that a write does not re-derive mid-scroll.
    @ObservationIgnored private(set) var computeCount = 0
    /// How many hashing passes have run (sync misses and deferred checks).
    @ObservationIgnored private(set) var hashCount = 0

    /// The derived value for `catches`.
    ///
    /// - Parameters:
    ///   - extraToken: anything else the derivation depends on that is cheap
    ///     to read per render (the trophy stores, the time zone). A change
    ///     recomputes at once.
    ///   - isActive: whether this page is the visible one. A stale inactive
    ///     page stays stale until it is shown.
    ///   - scroll: the Hangar's scroll tracker; deferred re-checks wait on it.
    ///   - hash: content hash over every field `compute` reads.
    ///   - compute: the derivation. Gets the rows and their hash.
    func value(
        for catches: [Catch],
        extraToken: Int = 0,
        isActive: Bool = true,
        scroll: HangarScrollActivity? = nil,
        hash: (([Catch]) -> Int)? = nil,
        compute: @escaping ([Catch], Int) -> Value
    ) -> Value {
        #if DEBUG
        HangarDerivedReads.count += 1
        #endif
        _ = deferredRevision
        let becameActive = isActive && !self.isActive
        self.isActive = isActive
        self.scroll = scroll
        // nil means the full content fingerprint. Resolved here, not as a
        // default argument, which is evaluated outside the main actor.
        self.hash = hash ?? { CatchFingerprint.of($0) }
        self.compute = compute
        observeSavesOnce()

        if let value, extraToken == self.extraToken, Self.sameRows(catches, rows) {
            if stale, isActive, becameActive || refreshTask == nil { scheduleRefresh() }
            return value
        }
        if let value, extraToken == self.extraToken, Self.sameMembers(catches, rows) {
            // The same catches in another order: a refetch is free to
            // reorder rows that tie on the sort key (one multi-catch press
            // shares a `caughtAt`). Nothing was inserted or deleted, so
            // this waits like a field write does.
            rows = catches
            stale = true
            saveOnly = false
            if isActive, becameActive || refreshTask == nil { scheduleRefresh() }
            return value
        }
        // First use, an insert or delete, or a changed extra input: now.
        refreshTask?.cancel()
        refreshTask = nil
        rows = catches
        rowsWereAttached = catches.first?.modelContext != nil
        self.extraToken = extraToken
        let fresh = recompute(catches, fingerprint: trackedHash(catches))
        return fresh
    }

    /// Identity, not content: the same `Catch` objects in the same order.
    private static func sameRows(_ a: [Catch], _ b: [Catch]) -> Bool {
        guard a.count == b.count else { return false }
        // A plain loop: this runs on every render, and `zip` + a closure is
        // several times slower in an unoptimized build.
        var i = 0
        while i < a.count {
            if a[i] !== b[i] { return false }
            i += 1
        }
        return true
    }

    /// Same objects, any order. Only reached when `sameRows` said no.
    private static func sameMembers(_ a: [Catch], _ b: [Catch]) -> Bool {
        guard a.count == b.count else { return false }
        let members = Set(b.map(ObjectIdentifier.init))
        return a.allSatisfy { members.contains(ObjectIdentifier($0)) }
    }

    private func recompute(_ catches: [Catch], fingerprint: Int) -> Value {
        guard let compute else { preconditionFailure("value(for:) sets compute first") }
        let fresh = compute(catches, fingerprint)
        self.fingerprint = fingerprint
        value = fresh
        stale = false
        saveOnly = false
        computeCount += 1
        return fresh
    }

    /// Hashes the rows and asks Observation to report the next change to any
    /// field the hash read.
    private func trackedHash(_ catches: [Catch]) -> Int {
        trackingGeneration += 1
        let generation = trackingGeneration
        hashCount += 1
        return withObservationTracking {
            hash(catches)
        } onChange: { [weak self] in
            // Called from the mutating setter, before the new value lands.
            Task { @MainActor [weak self] in self?.markStale(generation: generation) }
        }
    }

    private func markStale(generation: Int? = nil) {
        if let generation, generation != trackingGeneration { return }
        guard value != nil else { return }
        let wasStale = stale
        stale = true
        if generation != nil {
            // A hashed field changed for certain: don't let an earlier
            // save-only check keep this waiting on its long settle.
            let upgrade = saveOnly
            saveOnly = false
            if isActive, refreshTask == nil || upgrade { scheduleRefresh() }
        } else {
            if !wasStale { saveOnly = true }
            if isActive, refreshTask == nil { scheduleRefresh() }
        }
    }

    /// How long the lists must rest before a re-check that only a context
    /// save asked for. Most saves touch nothing a page reads (an upload
    /// stamp), and the check is a pass over every catch, so it waits for a
    /// real pause instead of the gap between two flicks.
    static var saveOnlySettle: Duration { .seconds(2) }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        let settle: Duration = saveOnly ? Self.saveOnlySettle : .milliseconds(250)
        refreshTask = Task { [weak self, scroll] in
            if let scroll {
                await scroll.waitForIdle(settle: settle)
            } else {
                await Task.yield()
            }
            guard !Task.isCancelled else { return }
            self?.refreshNow()
        }
    }

    /// Test seam: run a pending deferred re-check now.
    func refreshIfStale() {
        refreshTask?.cancel()
        refreshNow()
    }

    private func refreshNow() {
        refreshTask = nil
        guard stale, value != nil else { return }
        // A deleted row can't be read. The delete changes the page's query,
        // so its next render recomputes from the live rows.
        let attached = rowsWereAttached
        guard !rows.contains(where: { $0.isDeleted || (attached && $0.modelContext == nil) }) else { return }
        let now = trackedHash(rows)
        guard now != fingerprint else {
            stale = false
            saveOnly = false
            return
        }
        _ = recompute(rows, fingerprint: now)
        deferredRevision += 1
    }

    private func observeSavesOnce() {
        guard saveObserver == nil else { return }
        saveObserver = NotificationObserver(name: ModelContext.didSave) { [weak self] in
            Task { @MainActor [weak self] in self?.markStale() }
        }
    }
}

/// Removes its NotificationCenter observer when released.
nonisolated final class NotificationObserver: @unchecked Sendable {
    private let token: NSObjectProtocol

    init(name: Notification.Name, handler: @escaping @Sendable () -> Void) {
        token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
            handler()
        }
    }

    deinit { NotificationCenter.default.removeObserver(token) }
}
