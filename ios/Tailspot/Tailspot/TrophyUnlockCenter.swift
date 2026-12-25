//
//  TrophyUnlockCenter.swift
//  Tailspot
//
//  The @MainActor owner of the unlock-moment queue: diffs the Hangar
//  against the `UserDefaultsTrophyLedger`, holds the pending celebration
//  events (and the one-time recap), and commits acknowledgments.
//
//  Owned once at the app root (`@StateObject`) so it survives the Hangar
//  sheet lifecycle and seeds exactly once. The celebration overlay
//  (`TrophyUnlockView`) reads `head` / `pendingRecap` and drives the queue
//  via `markShown` / `advance` / `dismissRecap`.
//
//  Pure-state class — uses `@Published` without importing SwiftUI, so it
//  imports Combine explicitly (CLAUDE.md convention).
//

import Foundation
import Combine
import SwiftData

/// The one-time "trophy case" recap shown on the very first seed (every
/// earned trophy, e.g. an older install meeting the unlock machinery), so
/// that user gets one celebratory moment instead of a per-trophy flood. A
/// roster-bump reseed uses it only when it grants MORE than three trophies
/// (see `enqueueNewUnlocks`); three or fewer get ordinary unlock cards.
/// Carries the trophies
/// themselves so the recap sheet can render them, not just a count.
nonisolated struct TrophyRecap: Equatable, Sendable {
    /// The recapped achievements, in roster order (earned secrets included
    /// — earning reveals them, house rule).
    let achievements: [Achievement]
    /// True when this recap covers only what a roster update newly granted
    /// (not the whole case), so the sheet says "new" instead of implying
    /// this is everything the player holds.
    var isUpdate = false
    var earned: Int { achievements.count }
}

/// Content token for everything `Trophies.inputs` reads, so a caller can
/// memoize the inputs and skip the full-Hangar pass when nothing changed.
///
/// `CatchFingerprint` covers the row fields the Hangar views read, but
/// `Trophies.inputs` reads three more things it doesn't hash:
///  • `guessCorrect` — the bonus round sets it AFTER the row is saved, and
///    it drives Sharp Eye / Hot Streak;
///  • `caughtDayKey` — the frozen streak day (nil on legacy rows, which
///    then bucket in the CURRENT time zone);
///  • the current time zone itself — the hour-of-day trophies (night,
///    red-eye, dawn, weekend) read `caughtAt` through a calendar in the
///    phone's zone, so flying home can change them without a row edit.
/// Plus the two UserDefaults-backed stores (whether each easter-egg event
/// has occurred, cached leaderboard standing). Missing any of these would
/// serve stale inputs, and a stale input is a missed (or late) celebration.
///
/// ORDER-INDEPENDENT: each row is hashed on its own and the row hashes are
/// summed, so the same rows in any order give the same token. The callers
/// fetch in different orders (the app root's and the Trophies tab's
/// `@Query` are unsorted, Profile's is newest-first), and `Trophies.inputs`
/// itself doesn't care about order (its streak/window helpers sort by time
/// first). An order-sensitive token would make the shared `TrophyInputsMemo`
/// miss every time a different screen asked.
///
/// Cost: one cheap hashing pass over the rows — a few field reads each,
/// far less than one `inputs` pass (no rarity/type lookups, no set
/// matching, no calendar math).
enum TrophyInputsToken {
    static func of(
        _ catches: [Catch],
        events: TrophyEventStore = TrophyEventStore(),
        standing: LeaderboardStandingCache = LeaderboardStandingCache(),
        timeZone: TimeZone = .current
    ) -> Int {
        of(rowsToken: rowsToken(catches),
           storesToken: storesToken(events: events, standing: standing, timeZone: timeZone))
    }

    /// The row half: the O(n) hashing pass. Split out so the Trophies tab
    /// can run it only when a row changed (`HangarDerivedStore`), not on
    /// every render.
    static func rowsToken(_ catches: [Catch]) -> Int {
        // `&+=` is wrapping addition: overflow wraps around instead of
        // trapping, which is what a hash sum wants. Addition commutes, so
        // the sum doesn't depend on row order.
        var rowSum = 0
        for c in catches {
            var row = Hasher()
            CatchFingerprint.combine(c, into: &row)
            row.combine(c.guessCorrect)
            row.combine(c.caughtDayKey)
            rowSum &+= row.finalize()
        }
        var hasher = Hasher()
        hasher.combine(catches.count)
        hasher.combine(rowSum)
        return hasher.finalize()
    }

    /// The other half: the time zone and the UserDefaults-backed stores.
    /// A handful of reads, cheap enough for every render.
    static func storesToken(
        events: TrophyEventStore = TrophyEventStore(),
        standing: LeaderboardStandingCache = LeaderboardStandingCache(),
        timeZone: TimeZone = .current
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(timeZone.identifier)
        // The longest-streak input bridges covered days, which change
        // without a row changing.
        hasher.combine(StreakCoverStore.stateToken())
        // `hasOccurred`, not `count(of:)`: the inputs only read whether an
        // event ever happened, and `record` bumps the counter on EVERY call.
        // Hashing the count made each grounded tap a guaranteed memo miss
        // (a hashing pass plus a full pass); hashing the flag makes only the
        // first tap — the one that can earn Ground Stop — miss.
        for event in TrophyEventStore.Event.allCases {
            hasher.combine(events.hasOccurred(event))
        }
        hasher.combine(standing.weeklyWins)
        hasher.combine(standing.everToppedAllTime)
        return hasher.finalize()
    }

    /// The full token from its two halves.
    static func of(rowsToken: Int, storesToken: Int) -> Int {
        var hasher = Hasher()
        hasher.combine(rowsToken)
        hasher.combine(storesToken)
        return hasher.finalize()
    }
}

/// One memoized `Trophies.inputs` result, keyed by `TrophyInputsToken`,
/// shared by everything that needs the inputs for the live Hangar: the
/// app-root `TrophyUnlockCenter`, the Hangar's Trophies tab and Profile.
///
/// Why shared: the center already computes the inputs at launch and after
/// each catch, but the Trophies tab and Profile each kept their own memo in
/// view `@State`, which dies when their sheet closes. So every Hangar or
/// Profile open re-ran the full pass the center had just done (~1 s on the
/// main thread at 10k catches in a Debug build). With one shared entry, an
/// open after the center's diff is a token compare.
///
/// One entry is enough: all three callers ask about the same Hangar, so
/// they all want the latest token. Tests build their own instance (the
/// center's default) so they never see the app's cached inputs.
@MainActor
final class TrophyInputsMemo {
    static let shared = TrophyInputsMemo()

    private var entry: (token: Int, inputs: TrophyProgressInputs)?

    /// `nonisolated` so it can be a default argument (`= TrophyInputsMemo()`
    /// on the center's init): Swift evaluates default arguments outside the
    /// main actor. Safe, since it only sets `entry` to nil.
    nonisolated init() {}

    func cached(for token: Int) -> TrophyProgressInputs? {
        guard let entry, entry.token == token else { return nil }
        return entry.inputs
    }

    func store(_ inputs: TrophyProgressInputs, for token: Int) {
        entry = (token, inputs)
    }

    /// The cached inputs for `token`, or `compute()`'s result (stored).
    func inputs(for token: Int, compute: () -> TrophyProgressInputs) -> TrophyProgressInputs {
        if let hit = cached(for: token) { return hit }
        let fresh = compute()
        store(fresh, for: token)
        return fresh
    }
}

@MainActor
final class TrophyUnlockCenter: ObservableObject {
    /// FIFO queue of newly-crossed trophies awaiting their moment.
    @Published private(set) var pendingEvents: [TrophyUnlockEvent] = []
    /// A pending one-time recap, or nil. Presented before the queue.
    @Published private(set) var pendingRecap: TrophyRecap?
    /// The "almost there" card: a track the just-finished catch moved to
    /// within two of its next level. Set only when the catch COUNT grew since
    /// the previous evaluation (so sheet closes, relaunches and restores
    /// never produce one; the first evaluation after launch never does), only
    /// when that catch unlocked nothing, and once per level. Presented after
    /// the recap and the unlock cards; cleared by `dismissNearMiss()`.
    @Published private(set) var pendingNearMiss: TrophyNearMiss?
    /// Inputs of the previous `enqueueNewUnlocks` evaluation, the "before" of
    /// the next near miss. Reuses the memoized inputs: no extra full pass.
    private var previousInputs: TrophyProgressInputs?

    private let ledger: UserDefaultsTrophyLedger
    private let roster: [Achievement]
    /// Event-based trophy inputs (e.g. the grounded easter egg's
    /// `triedGroundedCatch`) — injectable so tests stay suite-isolated.
    private let events: TrophyEventStore
    /// Server-fact trophy inputs (weekly wins / ever-topped-all-time, cached
    /// from leaderboard fetches) — injectable for the same suite isolation.
    private let standing: LeaderboardStandingCache
    /// Which "almost there" cards have been shown (one per level).
    private let nearStore: TrophyNearStore
    /// The roster generation this build ships (injectable for tests). See
    /// `Trophies.rosterVersion` for the stamp/reseed contract.
    private let rosterVersion: Int
    /// Achievement dates the last synchronous pass ran out of budget for —
    /// drained by `finishAchievementDates()` off the launch path.
    private var pendingDateBackfill: (catches: [Catch], inputs: TrophyProgressInputs)?
    /// Memoized inputs, keyed by `TrophyInputsToken`. Most re-diffs see an
    /// unchanged Hangar — every sheet close, every grounded tap after the
    /// first — and on a big Hangar each full `Trophies.inputs` pass is
    /// hundreds of ms on the main thread (0.42 s at 4,600 catches). A token
    /// match reuses the inputs, so those re-diffs cost a hashing pass
    /// instead. The app passes `TrophyInputsMemo.shared`, so the Trophies tab
    /// and Profile reuse what this center computed (and vice versa).
    private let inputsMemo: TrophyInputsMemo
    /// The token the last bounded date pass ran for. A screen can fill the
    /// shared memo too, so "memo hit" no longer means "dates already
    /// attempted for these inputs"; this does.
    private var datesToken: Int?
    /// Whether the last bounded date pass (for `datesToken`) found nothing
    /// left to date. A hit skips that pass, which is only safe
    /// when the dates are done or the remainder is still parked: a
    /// `finishAchievementDates` run takes the parked work and may stop early
    /// (cancelled with its view, or a row deleted mid-run), and without this
    /// flag no later hit would re-park it, so those trophies would never get
    /// a date until some unrelated row change busted the memo.
    private var memoDatesDone = false

    #if DEBUG
    /// How many full-Hangar `Trophies.inputs` passes this center has run
    /// (memo misses). Test-only instrumentation: LargeHangarBudgetTests pins
    /// "an unchanged diff does 0 passes, one new catch does exactly 1" so
    /// the next per-catch cost slip fails a test instead of a big Hangar.
    private(set) var fullInputsPasses = 0
    /// Full passes that ran on a background context (the big-Hangar launch
    /// diff). Not counted in `fullInputsPasses`, which is main-thread work.
    private(set) var offMainInputsPasses = 0
    #endif

    init(
        ledger: UserDefaultsTrophyLedger = UserDefaultsTrophyLedger(),
        roster: [Achievement] = Trophies.roster,
        events: TrophyEventStore = TrophyEventStore(),
        standing: LeaderboardStandingCache = LeaderboardStandingCache(),
        nearStore: TrophyNearStore = TrophyNearStore(),
        rosterVersion: Int = Trophies.rosterVersion,
        inputsMemo: TrophyInputsMemo = TrophyInputsMemo()
    ) {
        self.nearStore = nearStore
        self.inputsMemo = inputsMemo
        self.ledger = ledger
        self.roster = roster
        self.events = events
        self.standing = standing
        self.rosterVersion = rosterVersion
    }

    var head: TrophyUnlockEvent? { pendingEvents.first }
    var hasPending: Bool { pendingRecap != nil || !pendingEvents.isEmpty || pendingNearMiss != nil }
    /// A real celebration (unlock cards or the recap) is queued. Excludes
    /// the near-miss nudge, which is "so close", not a win — the rating ask
    /// follows a celebration but not a near miss.
    var hasPendingCelebration: Bool { pendingRecap != nil || !pendingEvents.isEmpty }

    /// Commit-on-shown, like `markShown`: the level never gets a second card.
    func markNearMissShown(_ near: TrophyNearMiss) {
        #if DEBUG
        if nearMissIsSample { return }
        #endif
        guard !nearStore.shown.contains(near.achievement.id) else { return }
        nearStore.markShown([near.achievement.id] + near.alsoClose)
        Analytics.capture(TrophyAnalytics.nearShown, TrophyAnalytics.nearShownProperties(near))
    }

    func dismissNearMiss() {
        if pendingNearMiss != nil { pendingNearMiss = nil }
        #if DEBUG
        nearMissIsSample = false
        #endif
    }

    /// Diff the Hangar against the ledger and queue newly-crossed trophies.
    ///
    /// Two paths bypass the diff and (re)seed instead:
    ///  • an UNSEEDED ledger (first launch with the unlock machinery), so no
    ///    path — catch flow or tab-open fallback — can flood an existing
    ///    tester; `pending()` never runs against an unseeded ledger.
    ///  • a STALE ROSTER STAMP (`ledger.rosterVersion < rosterVersion`): the
    ///    roster grew since this device last seeded, so newly-added trophies
    ///    the user already qualifies for (e.g. Four Figures on an existing
    ///    2,000-point Hangar) are acknowledged in the ledger and each one is
    ///    queued as an ordinary "NEW TROPHY" card, the same card a live
    ///    unlock gets (with "SKIP ALL" when several are pending) — or, when
    ///    the reseed newly acknowledges MORE THAN THREE (a roster that adds
    ///    many levels at once), as the one-time recap instead of a card
    ///    flood. Only what
    ///    the reseed newly acknowledged (earned now, not in the previous
    ///    ledger) is queued — a user with nothing new sees nothing — and
    ///    each fires `trophy_unlocked` with `via: "reseed"` here (the card's
    ///    `markShown` then stays silent because the tier is already
    ///    acknowledged), so the bump's effect is visible in analytics.
    /// Both stamp the current roster version. The one-time "trophy case"
    /// recap is queued by the first-ever seed (it can cover a whole Hangar,
    /// where per-trophy cards would flood) and by a reseed that grants more
    /// than three, and only when something is earned — a fresh install never
    /// sees it.
    /// Callers should fire this once at app launch so the seed lands before
    /// the user's first crossing.
    ///
    /// Memoized: when the Hangar (and the event/standing stores) haven't
    /// changed since the inputs were last computed (here, or by a screen
    /// sharing the `TrophyInputsMemo`), they are reused and the
    /// bounded date pass is skipped — it already ran for these exact inputs
    /// — unless it left work that is no longer parked (a backfill that was
    /// interrupted), in which case it runs again to re-park the rest. The
    /// ledger diff itself always
    /// runs (it's cheap), so acknowledgments made since the last call count.
    ///
    /// Trade-off: the token is hashed on EVERY call, including the two that
    /// are certain to miss after a catch (the count task, then the
    /// post-geocode re-diff, which only fires when the geocoder stamped
    /// something). So the catch path pays two hashing passes on top of the
    /// full passes it already ran (LargeHangarBudgetTests logs the split).
    /// Skipping the hash on a count change was considered and rejected: the
    /// memo would then hold no token, and the next sheet close would pay a
    /// full pass instead of a hit — a launch diff followed by one sheet close
    /// would be two full passes every session. A save-notification or
    /// generation counter would remove the hash entirely; not built yet.
    func enqueueNewUnlocks(from catches: [Catch]) {
        let token = TrophyInputsToken.of(catches, events: events, standing: standing)
        let inputs = inputsMemo.cached(for: token) ?? computeInputs(catches, token: token)
        applyDiff(inputs: inputs, token: token, catches: catches)
    }

    /// A Hangar at least this big gets its FIRST diff of the launch computed
    /// off the main thread (`enqueueLaunchUnlocks`). Below it the pass is a
    /// few milliseconds and the synchronous path keeps its guarantee that
    /// the seed lands before a brand-new user's first catch.
    static let offMainLaunchThreshold = 500

    /// The launch-time diff (the camera screen's catch-count task calls
    /// this). Same result as `enqueueNewUnlocks`, but for a big Hangar's
    /// first diff the full `Trophies.inputs` pass runs on a background
    /// context instead of the main thread: at launch that pass was the
    /// single biggest main-thread stall (about a second at 10k catches in a
    /// Debug build), landing just as the camera came up.
    ///
    /// Every later diff (after a catch, a sheet close) stays synchronous:
    /// the catch flow depends on the celebration being queued by the time
    /// the reveal closes.
    ///
    /// What still runs on main here: the token hash (it reads the rows the
    /// screens hold, so the memo matches them) and the ledger diff. If the
    /// task is cancelled while the background pass runs (a catch landed and
    /// the count changed), nothing is applied; the re-run handles it.
    func enqueueLaunchUnlocks(from catches: [Catch], container: ModelContainer,
                              settle: Duration = .milliseconds(350)) async {
        guard previousInputs == nil, catches.count >= Self.offMainLaunchThreshold else {
            enqueueNewUnlocks(from: catches)
            return
        }
        // The rows are held across two suspensions below. A Hangar delete
        // in between changes the count, which cancels this task, but the
        // continuation can run before the cancellation arrives, and a
        // deleted row's properties can't be read. So check the rows
        // themselves after each wait. (Rows with no context are test
        // fixtures; they have nothing to leave.)
        let attached = catches.filter { $0.modelContext != nil }
        func rowsStillValid() -> Bool {
            !Task.isCancelled && !attached.contains(where: CatchUploader.isGone)
        }
        // Let the first frames and the camera start before even the hash.
        try? await Task.sleep(for: settle)
        guard rowsStillValid() else { return }
        let token = TrophyInputsToken.of(catches, events: events, standing: standing)
        if let hit = inputsMemo.cached(for: token) {
            applyDiff(inputs: hit, token: token, catches: catches)
            return
        }
        let events = self.events, standing = self.standing
        let inputs = await HangarBackgroundWork.withAllCatches(in: container) { rows in
            Trophies.inputs(from: rows, events: events, standing: standing)
        }
        guard rowsStillValid() else { return }
        // The background context reads saved rows only. If it saw a
        // different Hangar than the screen holds (an unsaved insert), its
        // inputs don't belong to this token: do it the old way.
        guard inputs.totalCatches == catches.count, previousInputs == nil else {
            enqueueNewUnlocks(from: catches)
            return
        }
        inputsMemo.store(inputs, for: token)
        #if DEBUG
        offMainInputsPasses += 1
        #endif
        // No synchronous date probe at launch: each probe is another
        // full-Hangar pass on the main thread, and its fast path (the newest
        // catch) only matters right after a catch. Whatever is undated is
        // parked for `finishAchievementDates`, which the caller runs next.
        applyDiff(inputs: inputs, token: token, catches: catches, dateProbes: 0)
    }

    /// Everything after the inputs are known: dates, seed/reseed, queueing.
    private func applyDiff(inputs: TrophyProgressInputs, token: Int, catches: [Catch],
                           dateProbes: Int = 1) {
        // Near miss: only when the catch COUNT grew versus the previous
        // evaluation (the count task after a catch). Re-diffs at the same
        // count (post-geocode, sheet close) leave a pending card alone.
        let grewFrom = previousInputs.flatMap { inputs.totalCatches > $0.totalCatches ? $0 : nil }
        previousInputs = inputs
        if datesToken != token {
            recordDatesWithinBudget(catches: catches, inputs: inputs, token: token, probes: dateProbes)
        } else if !memoDatesDone, pendingDateBackfill == nil {
            // Resume an interrupted backfill (see `memoDatesDone`). Once the
            // dates are done this is skipped; until then each hit costs at
            // most one bounded probe, same as a miss.
            recordDatesWithinBudget(catches: catches, inputs: inputs, token: token, probes: dateProbes)
        }
        guard ledger.isSeeded else {
            TrophyUnlock.seed(inputs: inputs, roster: roster, into: ledger)
            ledger.markRosterVersion(rosterVersion)
            queueRecap(roster.filter { $0.isEarned(inputs: inputs) })
            return
        }
        guard ledger.rosterVersion >= rosterVersion else {
            // Diff BEFORE the seed overwrites the ledger: these are the
            // trophies this reseed is about to acknowledge for the first time.
            let newlyAcknowledged = TrophyUnlock.pending(inputs: inputs, roster: roster, ledger: ledger)
            TrophyUnlock.seed(inputs: inputs, roster: roster, into: ledger)
            ledger.markRosterVersion(rosterVersion)
            // Up to three grants: present each as a normal "NEW TROPHY" card.
            // The seed above already acknowledged them, so `markShown` treats
            // the card as a re-presentation and fires nothing — the reseed
            // event below is the one `trophy_unlocked` per grant. More than
            // three: one recap sheet instead of a card flood (the analytics
            // event still fires once per grant).
            let asRecap = newlyAcknowledged.count > Self.reseedCardLimit
            for event in newlyAcknowledged {
                if asRecap {
                    Analytics.capture("trophy_unlocked", Self.unlockProperties(event, via: "reseed"))
                } else if !pendingEvents.contains(event) {
                    Analytics.capture("trophy_unlocked", Self.unlockProperties(event, via: "reseed"))
                    pendingEvents.append(event)
                }
            }
            if asRecap { queueRecap(newlyAcknowledged.map(\.achievement), isUpdate: true) }
            return
        }
        let fresh = TrophyUnlock.pending(inputs: inputs, roster: roster, ledger: ledger)
        for event in fresh where !pendingEvents.contains(event) {
            pendingEvents.append(event)
        }
        if !pendingEvents.isEmpty || pendingRecap != nil {
            // A catch that unlocked something already has its moment. This
            // also drops a card queued a moment ago when a later re-diff of
            // the same catch (post-geocode) turns up an unlock.
            dismissNearMiss()
        } else if let before = grewFrom,
                  let found = TrophyNearMiss.find(before: before, after: inputs, roster: roster,
                                                  excluding: nearStore.shown) {
            // Only ever REPLACE a pending card with a found one: a second
            // count change before the card is shown (a multi-catch whose rows
            // land one at a time) must not wipe the first one's card.
            #if DEBUG
            nearMissIsSample = false
            #endif
            pendingNearMiss = found
        }
    }

    /// Most grants a roster-bump reseed presents as individual cards; more
    /// than this become the one-time recap.
    static let reseedCardLimit = 3

    /// After a bulk Hangar restore, silently re-align the ledger with the
    /// restored collection: acknowledge every currently-earned tier (the same
    /// seed used on first launch) and drop anything queued, so the diff task
    /// that fires when the restored rows land finds nothing to celebrate.
    /// Restored trophies live in the trophy case — they were earned long ago
    /// and must not re-toast one by one. Deliberately NO recap either: the
    /// restore success screen is the moment; a second overlay would pile on.
    func reseedAfterRestore(from catches: [Catch]) {
        let token = TrophyInputsToken.of(catches, events: events, standing: standing)
        let inputs = computeInputs(catches, token: token)
        // A restore is not a catch: re-baseline, show no near-miss card.
        previousInputs = inputs
        pendingNearMiss = nil
        recordDatesWithinBudget(catches: catches, inputs: inputs, token: token)
        TrophyUnlock.seed(inputs: inputs, roster: roster, into: ledger)
        // A restore only ever runs on an empty Hangar, so anything pending
        // predates it and is now stale relative to the seeded state.
        pendingEvents.removeAll()
    }

    /// The one place this center runs a full-Hangar `Trophies.inputs` pass;
    /// stores the result as the memo for `token`.
    private func computeInputs(_ catches: [Catch], token: Int) -> TrophyProgressInputs {
        let inputs = Trophies.inputs(from: catches, events: events, standing: standing)
        inputsMemo.store(inputs, for: token)
        #if DEBUG
        fullInputsPasses += 1
        #endif
        return inputs
    }

    /// Date what one prefix pass can — the newest-catch fast path, which
    /// covers every live unlock — and park the rest. Achievement dates must
    /// never block the caller: an upgrade with thousands of catches needs
    /// tens of full-Hangar passes (the 1.2.0 launch hang).
    private func recordDatesWithinBudget(catches: [Catch], inputs: TrophyProgressInputs, token: Int,
                                         probes: Int = 1) {
        let done = TrophyAchievementDates.recordMissing(
            from: catches, inputs: inputs, roster: roster, ledger: ledger,
            events: events, maxEvaluations: probes)
        pendingDateBackfill = done ? nil : (catches, inputs)
        datesToken = token
        memoDatesDone = done
    }

    /// Finish the dates the last `enqueueNewUnlocks`/`reseedAfterRestore`
    /// left over, yielding to the UI between passes. Call from a `.task` so
    /// it is cancelled with its view; a cancelled run keeps what it found.
    func finishAchievementDates() async {
        guard let pending = pendingDateBackfill else { return }
        pendingDateBackfill = nil
        await TrophyAchievementDates.backfill(
            from: pending.catches, inputs: pending.inputs, roster: roster,
            ledger: ledger, events: events)
    }

    /// Commit-on-shown: the instant a celebration is presented, record its
    /// tier as acknowledged. A crash mid-celebration can then at worst
    /// re-show an in-progress moment — never re-fire a fully-seen one.
    func markShown(_ event: TrophyUnlockEvent) {
        // Fire analytics exactly once per crossing. If the tier is already
        // acknowledged, this is a re-presentation (the overlay unmounted and
        // remounted — e.g. a sheet opened and closed while the event was
        // parked at the head), so commit silently without a duplicate event.
        let alreadyShown = ledger.acknowledgedOrdinal(for: event.achievementID) >= event.newTier.ordinal
        ledger.setAcknowledged(event.newTier.ordinal, for: event.achievementID)
        guard !alreadyShown else { return }
        Analytics.capture("trophy_unlocked", Self.unlockProperties(event))
    }

    /// `trophy_unlocked` properties. `via` is set only for unlocks a
    /// roster-bump reseed granted (`"reseed"`, fired at reseed time; the
    /// card shown for it later stays silent); a live unlock carries no
    /// `via`, the shape it has always had.
    static func unlockProperties(_ event: TrophyUnlockEvent, via: String? = nil) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = [
            "achievement": .string(event.achievementID),
            "title": .string(event.achievement.title),
            "tier": .string(event.newTier.rawValue),
            "kind": .string(event.kind == .badgeEarned ? "badge" : "tier_up"),
            "secret": .bool(event.achievement.secret),
        ]
        if let track = TrophyTracks.track(forAchievementID: event.achievementID),
           let level = TrophyTracks.level(ofAchievementID: event.achievementID) {
            props["track"] = .string(track.id)
            props["level"] = .int(level)
        }
        if let via { props["via"] = .string(via) }
        return props
    }

    /// Pop the head after it's been seen (tap-to-dismiss advances the queue).
    func advance() {
        if !pendingEvents.isEmpty { pendingEvents.removeFirst() }
    }

    /// Skip-all: acknowledge and clear the whole queue in one go.
    func skipAll() {
        for event in pendingEvents {
            ledger.setAcknowledged(event.newTier.ordinal, for: event.achievementID)
        }
        pendingEvents.removeAll()
    }

    #if DEBUG
    /// True while the pending card is a debug sample: showing it must not
    /// burn the real level's one card or send analytics.
    private var nearMissIsSample = false

    /// Put a near-miss card up directly (wrench panel, previews, renders).
    func debugSetNearMiss(_ near: TrophyNearMiss?) {
        nearMissIsSample = near != nil
        pendingNearMiss = near
    }

    /// Airlines II at 28 of 30, for the wrench panel.
    func debugShowSampleNearMiss() {
        guard let track = TrophyTracks.all.first(where: { $0.id == "airlines" }),
              let ach = roster.first(where: { $0.id == "airlines2" }) else { return }
        debugSetNearMiss(TrophyNearMiss(track: track, level: 2, progress: 28,
                                        goal: ach.threshold, achievement: ach))
    }
    #endif

    /// Dismiss the one-time recap. One-time-ness lives in the seeded flag +
    /// roster-version stamp (written at seed time, before presentation) — a crash mid-recap
    /// loses the moment rather than ever re-flooding, the same trade the
    /// seeding path has always made.
    func dismissRecap() {
        if let recap = pendingRecap {
            Analytics.capture("trophy_recap_shown", [
                "earned": .int(recap.earned),
                "roster_version": .int(rosterVersion),
            ])
        }
        pendingRecap = nil
    }

    private func queueRecap(_ achievements: [Achievement], isUpdate: Bool = false) {
        // Nothing to show (fresh install, or an install that never caught)
        // → no recap; the version stamp is already written, so no re-check.
        guard !achievements.isEmpty else { return }
        pendingRecap = TrophyRecap(achievements: achievements, isUpdate: isUpdate)
    }

    #if DEBUG
    /// Force a sample event onto the queue so the celebration path (anim +
    /// haptic + a11y + hidden reveal) can be exercised on-device without
    /// waiting for an organic crossing — several new trophies are hard to
    /// trigger solo. Wired into the debug overlay.
    func debugEnqueueSample(secret: Bool) {
        let id = secret ? "redeye" : "catcher"
        guard let ach = roster.first(where: { $0.id == id }) ?? roster.first else { return }
        let tier = ach.tiers.first?.tier ?? .bronze
        let event = TrophyUnlockEvent(
            achievement: ach, newTier: tier,
            kind: ach.isOneShot ? .badgeEarned : .tierUp
        )
        if !pendingEvents.contains(event) { pendingEvents.append(event) }
    }
    #endif
}
