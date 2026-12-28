//
//  Trophies.swift
//  Tailspot
//
//  Achievement / trophy system. The types model a multi-tier
//  ladder (bronze / silver / gold / platinum) climbed by hitting
//  threshold values derived from the user's caught planes, but every
//  achievement in the roster is now BINARY: one `.gold` tier at one
//  threshold (see `Trophies.handRoster`). The
//  current tier is the highest threshold whose `at` value the
//  user's progress equals or exceeds; the next tier is the lowest
//  threshold strictly above progress.
//
//  Trophy progression is a *derived* state — computed from the
//  Hangar contents, not persisted separately. That keeps the spec
//  simple (no out-of-sync drift between "you have X trophies" and
//  "you have N catches") and makes the implementation testable as
//  a pure function.
//

import Foundation

// MARK: - Tiers

/// Trophy tier (the "metal" of the trophy). Bronze → Silver → Gold
/// → Platinum, in ascending order of unlock difficulty.
nonisolated enum TrophyTier: String, CaseIterable, Equatable, Sendable {
    case bronze
    case silver
    case gold
    case platinum

    /// Display label rendered under or beside the trophy.
    var label: String {
        switch self {
        case .bronze:   return "BRONZE"
        case .silver:   return "SILVER"
        case .gold:     return "GOLD"
        case .platinum: return "PLATINUM"
        }
    }

    /// Outer-ring color (the metal itself).
    var outerHex: UInt32 {
        switch self {
        case .bronze:   return 0xC26B3F
        case .silver:   return 0xC5D0DA
        case .gold:     return 0xFFC74A
        case .platinum: return 0xA9F4FF
        }
    }

    /// Inner well color (dark metal, paired with the outer ring).
    var innerHex: UInt32 {
        switch self {
        case .bronze:   return 0x7D3F1F
        case .silver:   return 0x6C7986
        case .gold:     return 0x9C6E00
        case .platinum: return 0x005A73
        }
    }

    /// Rank index, ascending: bronze=0 … platinum=3. Used by the unlock
    /// ledger to compare "tier you've been shown" against current tier.
    var ordinal: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

// MARK: - Achievement definitions

/// One step on a multi-tier achievement ladder.
nonisolated struct AchievementTier: Equatable, Sendable {
    let tier: TrophyTier
    /// Threshold value: progress must equal or exceed this to unlock.
    let at: Int
}

/// A single achievement. The type allows multiple tiers, but every one
/// in the roster unlocks at a single threshold + tier.
nonisolated struct Achievement: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let summary: String
    /// For the few trophies whose copy quotes an altitude or speed: the
    /// summary re-phrased in the user's display units. nil = `summary` is
    /// unit-free. Views read `displaySummary` (UnitPreferences.swift).
    let unitSummary: (@Sendable (DisplayUnits) -> String)?
    /// Tiers in ascending order of `at`.
    let tiers: [AchievementTier]

    /// Secret achievements show as a locked `???` placeholder (no name or
    /// details) until earned, then reveal with a moment. Non-secret
    /// achievements show their real identity. Defaults to false (visible).
    let secret: Bool

    /// The progress metric this achievement tracks. Resolved against
    /// a `TrophyProgressInputs` value (totals derived from the Hangar
    /// contents) at evaluation time. Marked `@Sendable` because
    /// `Achievement` claims Sendable conformance; the closures in
    /// `Trophies.all` only read fields off the passed-in inputs (no
    /// captured state), so they're trivially Sendable in practice.
    let progress: @Sendable (TrophyProgressInputs) -> Int

    /// Explicit init so `secret` can default — and sits *before* the trailing
    /// `progress` closure, keeping `Achievement(... progress: { ... })` call
    /// sites tidy.
    init(
        id: String,
        title: String,
        summary: String,
        unitSummary: (@Sendable (DisplayUnits) -> String)? = nil,
        tiers: [AchievementTier],
        secret: Bool = false,
        progress: @escaping @Sendable (TrophyProgressInputs) -> Int
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.unitSummary = unitSummary
        self.tiers = tiers
        self.secret = secret
        self.progress = progress
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    /// `summary` in the given units — the plain `summary` unless this
    /// achievement carries a `unitSummary`.
    func summary(units: DisplayUnits) -> String {
        unitSummary?(units) ?? summary
    }
}

/// All the totals an achievement might want to read, pre-computed
/// once over the Hangar so each per-achievement evaluation is O(1).
nonisolated struct TrophyProgressInputs: Sendable {
    /// Catch RECORDS. TrophyUnlockCenter compares it to `catches.count` and
    /// watches it grow to notice a new catch. Not what a trophy counts.
    let totalCatches: Int
    /// Catches as every count shows them: one per plane per day
    /// (`Streaks.catchCount`). The Logbook trophies read this.
    let catchCount: Int
    let uniqueAirframes: Int
    let wideBodyCatches: Int
    let regionalCatches: Int
    let heritageCatches: Int
    let rareTierCatches: Int        // strictly .rare
    let epicTierCatches: Int        // strictly .epic
    let legendaryTierCatches: Int   // strictly .legendary
    let rarePlusUnique: Int         // unique icao24 at .rare or higher
    let longestSlantKm: Double
    /// Most distinct airframes caught in ONE press (Constellation at 2,
    /// Triplet at 3, the most one press can catch). Multi-catch writes every
    /// row of a press with the same `caughtAt`, so this is the largest group
    /// of distinct icao24 sharing an identical timestamp. Only NEW rows count: a same-day duplicate in
    /// the press writes no row, matching `catch_performed.multi_n`.
    let bestMultiCatchCount: Int
    /// Caught between civil dusk and civil dawn (placeholder — v1
    /// approximates by "caughtAt local hour 20–6"; refine later with
    /// proper solar-position calc).
    let nightCatches: Int
    // Metrics added with the trophy-roster expansion (2026-06-16). Defaulted
    // in the initializer so the existing call sites (tests, `.zero`) compile
    // unchanged.
    let narrowBodyCatches: Int      // resolved type == .narrow
    let uniqueOperators: Int        // distinct non-empty operator names
    let uniquePlaces: Int           // distinct non-empty catch locations
    let completedSets: Int          // fully-collected make/model families
    let distinctDays: Int           // distinct calendar days with a catch
    // Metrics added with the trophies/unlock-moments round (2026-06-20).
    // Defaulted in the initializer so existing call sites compile unchanged.
    let distinctCountries: Int      // distinct non-empty observer countries
    let farCatchCount: Int          // catches at slant distance >= 25 km
    let redEyeCatches: Int          // caughtAt hour in [2, 5)
    let bestBurstWithinTenMin: Int  // max catches inside any 10-min window
    let hasRepeatAirframeAcrossDays: Bool  // an icao24 caught on >= 2 days
    let longestDayStreak: Int       // longest run of consecutive catch-days
    // Metrics added with the 2026-06-21 trophy expansion.
    let caughtTags: Set<String>     // aircraft tags (heavymetal, freighter, …)
    let highestAltitudeM: Double    // max recorded catch altitude (m)
    let fastestVelocityMps: Double  // max recorded catch ground speed (m/s)
    let bestCatchesInOneDay: Int    // most catches in any single day
    let dayPartsCovered: Int        // distinct of {night, morning, afternoon, evening}
    // Metrics added with the 2026-06-21 second trophy batch.
    let lowestAltitudeM: Double     // min recorded catch altitude (m); .greatestFiniteMagnitude if none
    let maxCatchesAtOnePlace: Int   // most catches at any single place
    let distinctTypes: Int          // distinct resolved aircraft types
    /// `distinctTypes` plus heritage when a vintage catch stands in for it
    /// (no typecode resolves to `.heritage`, so the table can never supply
    /// the seventh type). Full Deck ONLY — Variety Pack and the Hangar's
    /// type chips stay on the table's own types, so one vintage GA catch
    /// can't count twice there.
    let fullDeckTypes: Int
    let weekendDaysHit: Int         // distinct weekend days caught on (0–2)
    let hadDawnCatch: Bool          // a catch in the 4–7 AM window
    let hadConsecutiveSameOperator: Bool  // two time-adjacent catches, same airline
    // Metrics added with the grounded easter egg (2026-07-09). The first
    // EVENT-based input: no `Catch` row exists (tapping a parked plane
    // rightly creates none), so it derives from `TrophyEventStore`, not the
    // Hangar. Defaulted in the initializer — the established zero-churn
    // pattern for existing call sites.
    // External facts can be cleared on a copy for historical catch-prefix
    // evaluation; today's event/standing must not leak into an older catch.
    var triedGroundedCatch: Bool    // ever tapped a parked (on-ground) plane
    // Metrics added with the 2026-07-10 roster expansion (game-layer PR4).
    // `totalPoints` is the OFFLINE approximation of lifetime score — the sum
    // of each catch's current base points (resolvedRarity.basePoints), the
    // same math as `ProfileStats.totalPoints`. It deliberately excludes
    // server-side bonuses (first-of-type, guess) so it never depends on the
    // network; the server total is only ever >= this, so a points trophy
    // earned offline is always honestly earned.
    let totalPoints: Int            // Σ resolvedRarity.basePoints across catches
    // Guess metrics (route-only guessing; kind is always "route"). Derived
    // from the frozen local verdicts on catch rows: a row participates only
    // when it was ANSWERED (`guessCorrect != nil`; SKIP leaves all guess
    // fields nil, so skipped rounds neither count nor break a streak).
    let correctGuesses: Int         // rows with guessCorrect == true
    let bestGuessStreak: Int        // longest caughtAt-ordered run of correct answers
    // SERVER-fact metrics (dynamic-leaderboards PR3, 2026-07-11). Unlike
    // every input above, these are NOT derived from the Hangar — they're the
    // backend's word (weekly crowning / all-time-#1 ledger), read from the
    // `LeaderboardStandingCache` snapshot of the last leaderboard fetch.
    // The app never infers a win locally. Defaulted (zero-churn pattern):
    // fresh installs and offline devices read the cached (or zero) values.
    var weeklyWins: Int             // weekly-champion crowns (server count)
    var everToppedAllTime: Bool     // ever held #1 on the all-time board
    // Notable-airframe metrics (2026-11): from the server's flag stored on
    // catch rows (`Catch.notableInfo`, NotablePlane.swift). Nothing to do
    // with `Rarity.isNotable` (rare-or-better).
    let notableAirframes: Int       // distinct icao24 carrying the flag
    // Sailplanes (2026-12): distinct gliders, by `Trophies.isSailplane`.
    let sailplaneAirframes: Int     // distinct icao24 that are sailplanes

    init(
        totalCatches: Int,
        uniqueAirframes: Int,
        wideBodyCatches: Int,
        regionalCatches: Int,
        heritageCatches: Int,
        rareTierCatches: Int,
        epicTierCatches: Int,
        legendaryTierCatches: Int,
        rarePlusUnique: Int,
        longestSlantKm: Double,
        bestMultiCatchCount: Int,
        nightCatches: Int,
        narrowBodyCatches: Int = 0,
        uniqueOperators: Int = 0,
        uniquePlaces: Int = 0,
        completedSets: Int = 0,
        distinctDays: Int = 0,
        distinctCountries: Int = 0,
        farCatchCount: Int = 0,
        redEyeCatches: Int = 0,
        bestBurstWithinTenMin: Int = 0,
        hasRepeatAirframeAcrossDays: Bool = false,
        longestDayStreak: Int = 0,
        caughtTags: Set<String> = [],
        highestAltitudeM: Double = 0,
        fastestVelocityMps: Double = 0,
        bestCatchesInOneDay: Int = 0,
        dayPartsCovered: Int = 0,
        lowestAltitudeM: Double = .greatestFiniteMagnitude,
        maxCatchesAtOnePlace: Int = 0,
        distinctTypes: Int = 0,
        fullDeckTypes: Int? = nil,
        weekendDaysHit: Int = 0,
        hadDawnCatch: Bool = false,
        hadConsecutiveSameOperator: Bool = false,
        triedGroundedCatch: Bool = false,
        totalPoints: Int = 0,
        correctGuesses: Int = 0,
        bestGuessStreak: Int = 0,
        weeklyWins: Int = 0,
        everToppedAllTime: Bool = false,
        notableAirframes: Int = 0,
        sailplaneAirframes: Int = 0,
        // Defaults to the record count: a Hangar with no same-day repeats.
        catchCount: Int? = nil
    ) {
        self.totalCatches = totalCatches
        self.catchCount = catchCount ?? totalCatches
        self.uniqueAirframes = uniqueAirframes
        self.wideBodyCatches = wideBodyCatches
        self.regionalCatches = regionalCatches
        self.heritageCatches = heritageCatches
        self.rareTierCatches = rareTierCatches
        self.epicTierCatches = epicTierCatches
        self.legendaryTierCatches = legendaryTierCatches
        self.rarePlusUnique = rarePlusUnique
        self.longestSlantKm = longestSlantKm
        self.bestMultiCatchCount = bestMultiCatchCount
        self.nightCatches = nightCatches
        self.narrowBodyCatches = narrowBodyCatches
        self.uniqueOperators = uniqueOperators
        self.uniquePlaces = uniquePlaces
        self.completedSets = completedSets
        self.distinctDays = distinctDays
        self.distinctCountries = distinctCountries
        self.farCatchCount = farCatchCount
        self.redEyeCatches = redEyeCatches
        self.bestBurstWithinTenMin = bestBurstWithinTenMin
        self.hasRepeatAirframeAcrossDays = hasRepeatAirframeAcrossDays
        self.longestDayStreak = longestDayStreak
        self.caughtTags = caughtTags
        self.highestAltitudeM = highestAltitudeM
        self.fastestVelocityMps = fastestVelocityMps
        self.bestCatchesInOneDay = bestCatchesInOneDay
        self.dayPartsCovered = dayPartsCovered
        self.lowestAltitudeM = lowestAltitudeM
        self.maxCatchesAtOnePlace = maxCatchesAtOnePlace
        self.distinctTypes = distinctTypes
        self.fullDeckTypes = fullDeckTypes ?? distinctTypes
        self.weekendDaysHit = weekendDaysHit
        self.hadDawnCatch = hadDawnCatch
        self.hadConsecutiveSameOperator = hadConsecutiveSameOperator
        self.triedGroundedCatch = triedGroundedCatch
        self.totalPoints = totalPoints
        self.correctGuesses = correctGuesses
        self.bestGuessStreak = bestGuessStreak
        self.weeklyWins = weeklyWins
        self.everToppedAllTime = everToppedAllTime
        self.notableAirframes = notableAirframes
        self.sailplaneAirframes = sailplaneAirframes
    }

    static let zero = TrophyProgressInputs(
        totalCatches: 0, uniqueAirframes: 0,
        wideBodyCatches: 0, regionalCatches: 0, heritageCatches: 0,
        rareTierCatches: 0, epicTierCatches: 0, legendaryTierCatches: 0,
        rarePlusUnique: 0, longestSlantKm: 0,
        bestMultiCatchCount: 0, nightCatches: 0
    )
}

// MARK: - The roster

nonisolated enum Trophies {

    /// Monotonic roster GENERATION, stamped onto `UserDefaultsTrophyLedger`
    /// when the ledger is (re)seeded. When a stored stamp is behind this
    /// value, the roster grew since that device last seeded — the unlock
    /// center then RESEEDS (silently acknowledging any newly-added trophies
    /// the user already qualifies for) and queues one ordinary "NEW TROPHY"
    /// card per newly-acknowledged trophy (the same card a live unlock gets),
    /// or the one-time recap when that is more than three.
    /// (The recap sheet is also used for the first-ever seed of an unseeded
    /// ledger, which can cover a whole Hangar.)
    ///
    /// History: 0 = never stamped (any ledger written before this existed),
    /// 1 = reserved for the original 2026-06-20 binary roster, 2 = the
    /// 2026-07-10 expansion (points milestones + guess trophies), 3 = the
    /// 2026-07-11 leaderboard-winner trophies (Top Flight / Dynasty / Chart
    /// Topper — a device whose server facts already carry wins, e.g. the
    /// historical crown backfill, absorbed them into one recap on the build
    /// that shipped them), 4 = the 2026-10-21 wiring fix that made
    /// Constellation, Heritage, Living History and Full Deck earnable
    /// (multi-catch shipped and vintage catches now count as heritage).
    /// 5 = the trophies rebuild (tracks/levels): 13 new levels appended to
    /// existing tracks (300 airframes, 60/100 airlines, 150 wide-bodies, …).
    /// Since roster 4 a roster-bump reseed acknowledges ONLY the trophies the
    /// user newly qualifies for and fires `trophy_unlocked` with
    /// `via: "reseed"` once per grant. Up to three grants queue an ordinary
    /// "NEW TROPHY" card each; MORE than three queue the one-time recap
    /// instead (a roster that adds many levels must not flood a big Hangar
    /// with cards). Everyone with nothing new sees nothing.
    /// Bump this whenever a roster change should grant already-qualified
    /// users their new trophies on next launch.
    /// 6: endless generated levels for the volume tracks.
    /// 7: sailplanes (2026-12): the secret Silent Flight and the three
    /// Sailplanes levels.
    /// 8: Triplet (three planes in one press) replaced Quintet (five).
    static let rosterVersion = 8

    /// The whole roster: the hand-authored achievements, then the generated
    /// levels of the endless tracks (`TrophyTracks.endlessTops`). A
    /// generated level reuses its track's top hand-set achievement's metric.
    static let roster: [Achievement] = handRoster + generatedLevels

    static let generatedLevels: [Achievement] = {
        let byID = Dictionary(handRoster.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Achievement] = []
        for track in TrophyTracks.all where track.endless {
            let hand = track.handLevelCount
            guard hand > 0, let top = byID[track.levelIDs[hand - 1]] else { continue }
            for (i, id) in track.levelIDs.enumerated().dropFirst(hand) {
                guard let at = TrophyTracks.generatedThresholds[id] else { continue }
                out.append(Achievement(
                    id: id, title: TrophyTracks.levelTitle(track.name, level: i + 1),
                    summary: track.goalCopy(at), tiers: [.init(tier: .gold, at: at)],
                    progress: top.progress))
            }
        }
        return out
    }()

    /// The hand-authored roster. Every achievement is BINARY — earned or not,
    /// no tier ramp (the single `.gold` tier only drives the uniform hex
    /// color). Count families are split into separate milestone achievements
    /// (Noah, 2026-06-20). `secret: true` ones show as a masked `???` until
    /// earned; the rest are always visible so the user can chase them.
    static let handRoster: [Achievement] = [
        // ── Catch count ──
        // A catch is one plane on one day (`catchCount`), the number the
        // Hangar and the Profile show. (`totalCatches`, the record count, is
        // what TrophyUnlockCenter uses to notice a new catch.)
        Achievement(id: "firstcatch", title: "First Catch", summary: "Catch your first plane",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { $0.catchCount }),
        Achievement(id: "spotter", title: "Plane Spotter", summary: "Reach 5 catches",
                    tiers: [.init(tier: .gold, at: 5)],
                    progress: { $0.catchCount }),
        Achievement(id: "catcher", title: "Catcher", summary: "Reach 25 catches",
                    tiers: [.init(tier: .gold, at: 25)],
                    progress: { $0.catchCount }),
        Achievement(id: "centurion", title: "Centurion", summary: "Reach 100 catches",
                    tiers: [.init(tier: .gold, at: 100)],
                    progress: { $0.catchCount }),
        Achievement(id: "veteran", title: "Sky Veteran", summary: "Reach 500 catches",
                    tiers: [.init(tier: .gold, at: 500)],
                    progress: { $0.catchCount }),

        // ── Lifetime points (2026-07-10 expansion) ──
        // Progress reads the offline approximation (Σ base points — see
        // `TrophyProgressInputs.totalPoints`), so these earn without a network
        // round-trip and can only undercount the server's authoritative total.
        Achievement(id: "fourfigures", title: "Four Figures", summary: "Bank 1,000 lifetime points",
                    tiers: [.init(tier: .gold, at: 1000)],
                    progress: { $0.totalPoints }),
        Achievement(id: "highroller", title: "High Roller", summary: "Bank 5,000 lifetime points",
                    tiers: [.init(tier: .gold, at: 5000)],
                    progress: { $0.totalPoints }),
        Achievement(id: "points3", title: "Fortune", summary: "Bank 25,000 lifetime points",
                    tiers: [.init(tier: .gold, at: 25000)],
                    progress: { $0.totalPoints }),

        // ── Bonus round (route guessing — 2026-07-10 expansion) ──
        // Counts CORRECT answered rounds off the frozen local verdicts
        // (`Catch.guessCorrect`); guessing is route-only, so no kind filter.
        Achievement(id: "calledit", title: "Called It", summary: "Nail your first route call",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { min(1, $0.correctGuesses) }),
        Achievement(id: "clairvoyant", title: "Clairvoyant", summary: "Nail 10 route calls",
                    tiers: [.init(tier: .gold, at: 10)],
                    progress: { $0.correctGuesses }),
        Achievement(id: "calls3", title: "Oracle", summary: "Nail 50 route calls",
                    tiers: [.init(tier: .gold, at: 50)],
                    progress: { $0.correctGuesses }),

        // ── Leaderboard wins (dynamic-leaderboards PR3, 2026-07-11) ──
        // SERVER-truth trophies: progress reads the cached facts from the
        // last leaderboard fetch (`TrophyProgressInputs.weeklyWins` /
        // `.everToppedAllTime` ← `LeaderboardStandingCache`) — the backend
        // alone decides wins (Monday crowning, midnight US Eastern, shared crowns count each
        // sharer, no winner floor). Offline the cache persists; a fresh
        // install with no server contact shows both locked. Dynasty (3 wins,
        // secret) lives in the secrets block below.
        Achievement(id: "topflight", title: "Top Flight", summary: "Win a weekly leaderboard",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { min(1, $0.weeklyWins) }),
        Achievement(id: "charttopper", title: "Chart Topper", summary: "Hold #1 on the all-time board",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { $0.everToppedAllTime ? 1 : 0 }),

        // ── Wide-body ──
        Achievement(id: "heavy", title: "Wide Awake", summary: "Catch 10 wide-bodies",
                    tiers: [.init(tier: .gold, at: 10)],
                    progress: { $0.wideBodyCatches }),
        Achievement(id: "heavy2", title: "Heavy Hitter", summary: "Catch 50 wide-bodies",
                    tiers: [.init(tier: .gold, at: 50)],
                    progress: { $0.wideBodyCatches }),
        Achievement(id: "heavy3", title: "Jumbo Jet Set", summary: "Catch 150 wide-bodies",
                    tiers: [.init(tier: .gold, at: 150)],
                    progress: { $0.wideBodyCatches }),

        // ── Narrow-body ──
        Achievement(id: "narrow", title: "Single Aisle", summary: "Catch 25 narrow-bodies",
                    tiers: [.init(tier: .gold, at: 25)],
                    progress: { $0.narrowBodyCatches }),
        Achievement(id: "narrow2", title: "Workhorse", summary: "Catch 120 narrow-bodies",
                    tiers: [.init(tier: .gold, at: 120)],
                    progress: { $0.narrowBodyCatches }),
        Achievement(id: "narrow3", title: "Fleet Regular", summary: "Catch 400 narrow-bodies",
                    tiers: [.init(tier: .gold, at: 400)],
                    progress: { $0.narrowBodyCatches }),

        // ── Regional ──
        Achievement(id: "regional", title: "Regional Pilot", summary: "Catch 15 regional jets",
                    tiers: [.init(tier: .gold, at: 15)],
                    progress: { $0.regionalCatches }),
        Achievement(id: "regional2", title: "Puddle Jumper", summary: "Catch 60 regional jets",
                    tiers: [.init(tier: .gold, at: 60)],
                    progress: { $0.regionalCatches }),
        Achievement(id: "regional3", title: "Commuter Legend", summary: "Catch 150 regional jets",
                    tiers: [.init(tier: .gold, at: 150)],
                    progress: { $0.regionalCatches }),

        // ── Unique airframes ──
        Achievement(id: "world", title: "Collector", summary: "Catalogue 25 unique airframes",
                    tiers: [.init(tier: .gold, at: 25)],
                    progress: { $0.uniqueAirframes }),
        Achievement(id: "world2", title: "World Tour", summary: "Catalogue 100 unique airframes",
                    tiers: [.init(tier: .gold, at: 100)],
                    progress: { $0.uniqueAirframes }),
        Achievement(id: "world3", title: "Globe Trotter", summary: "Catalogue 300 unique airframes",
                    tiers: [.init(tier: .gold, at: 300)],
                    progress: { $0.uniqueAirframes }),

        // ── Airlines ──
        Achievement(id: "airlines", title: "Frequent Flyer", summary: "Collect 10 airlines",
                    tiers: [.init(tier: .gold, at: 10)],
                    progress: { $0.uniqueOperators }),
        Achievement(id: "airlines2", title: "Airline Buff", summary: "Collect 30 airlines",
                    tiers: [.init(tier: .gold, at: 30)],
                    progress: { $0.uniqueOperators }),
        Achievement(id: "airlines3", title: "Route Network", summary: "Collect 60 airlines",
                    tiers: [.init(tier: .gold, at: 60)],
                    progress: { $0.uniqueOperators }),
        Achievement(id: "airlines4", title: "Airline Atlas", summary: "Collect 100 airlines",
                    tiers: [.init(tier: .gold, at: 100)],
                    progress: { $0.uniqueOperators }),

        // ── Places ──
        Achievement(id: "places", title: "Globetrotter", summary: "Spot from 10 locations",
                    tiers: [.init(tier: .gold, at: 10)],
                    progress: { $0.uniquePlaces }),
        Achievement(id: "places2", title: "Wanderer", summary: "Spot from 25 locations",
                    tiers: [.init(tier: .gold, at: 25)],
                    progress: { $0.uniquePlaces }),
        Achievement(id: "places3", title: "Nomad", summary: "Spot from 50 locations",
                    tiers: [.init(tier: .gold, at: 50)],
                    progress: { $0.uniquePlaces }),

        // ── Sets ──
        Achievement(id: "setcollector", title: "Set Collector", summary: "Complete 3 sets",
                    tiers: [.init(tier: .gold, at: 3)],
                    progress: { $0.completedSets }),
        Achievement(id: "setmaster", title: "Set Master", summary: "Complete 8 sets",
                    tiers: [.init(tier: .gold, at: 8)],
                    progress: { $0.completedSets }),
        Achievement(id: "sets3", title: "Set Legend", summary: "Complete 15 sets",
                    tiers: [.init(tier: .gold, at: 15)],
                    progress: { $0.completedSets }),

        // ── Rare-or-better airframes ──
        Achievement(id: "rarehunter", title: "Rare Hunter", summary: "Find 5 rare-or-better airframes",
                    tiers: [.init(tier: .gold, at: 5)],
                    progress: { $0.rarePlusUnique }),
        Achievement(id: "rarehunter2", title: "Treasure Hunter", summary: "Find 25 rare-or-better airframes",
                    tiers: [.init(tier: .gold, at: 25)],
                    progress: { $0.rarePlusUnique }),
        Achievement(id: "rarehunter3", title: "Master Hunter", summary: "Find 75 rare-or-better airframes",
                    tiers: [.init(tier: .gold, at: 75)],
                    progress: { $0.rarePlusUnique }),

        // ── Days out ──
        Achievement(id: "regular", title: "Regular", summary: "Catch on 10 different days",
                    tiers: [.init(tier: .gold, at: 10)],
                    progress: { $0.distinctDays }),
        Achievement(id: "devotee", title: "Devotee", summary: "Catch on 40 different days",
                    tiers: [.init(tier: .gold, at: 40)],
                    progress: { $0.distinctDays }),
        Achievement(id: "days3", title: "Fixture", summary: "Catch on 100 different days",
                    tiers: [.init(tier: .gold, at: 100)],
                    progress: { $0.distinctDays }),

        // ── Night ──
        Achievement(id: "night", title: "Night Owl", summary: "Catch 5 after sundown",
                    tiers: [.init(tier: .gold, at: 5)],
                    progress: { $0.nightCatches }),
        Achievement(id: "night2", title: "Nocturnal", summary: "Catch 25 after sundown",
                    tiers: [.init(tier: .gold, at: 25)],
                    progress: { $0.nightCatches }),
        Achievement(id: "night3", title: "Night Shift", summary: "Catch 100 after sundown",
                    tiers: [.init(tier: .gold, at: 100)],
                    progress: { $0.nightCatches }),

        // ── Heritage ──
        Achievement(id: "heritage", title: "Heritage", summary: "Catch a heritage aircraft",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { $0.heritageCatches }),
        Achievement(id: "heritage2", title: "Living History", summary: "Catch 5 heritage aircraft",
                    tiers: [.init(tier: .gold, at: 5)],
                    progress: { $0.heritageCatches }),

        // ── Notable airframes (2026-11) ──
        // Star Sighting: catch a plane the server flags as notable (a head
        // of state's transport, a team charter, ...). One trophy, a feat.
        // Hard on purpose: most skies never see one.
        Achievement(id: "notable", title: "Star Sighting", summary: "Catch a notable plane",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { $0.notableAirframes }),

        // ── Sailplanes (2026-12) ──
        // Distinct gliders. The first one is the secret Silent Flight (in the
        // secrets block below), so this ladder starts at five, and its track
        // stays off the Trophies tab until that first catch
        // (`TrophyTrack.hiddenUntilStarted`): a visible "Sailplanes 0 of 5"
        // would give the secret away. Hard on purpose: 10 of the first
        // 41,077 catches were sailplanes.
        Achievement(id: "soaring", title: "Thermal Hunter", summary: "Catch 5 different sailplanes",
                    tiers: [.init(tier: .gold, at: 5)],
                    progress: { $0.sailplaneAirframes }),
        Achievement(id: "soaring2", title: "Cloud Street", summary: "Catch 15 different sailplanes",
                    tiers: [.init(tier: .gold, at: 15)],
                    progress: { $0.sailplaneAirframes }),
        Achievement(id: "soaring3", title: "Wave Rider", summary: "Catch 30 different sailplanes",
                    tiers: [.init(tier: .gold, at: 30)],
                    progress: { $0.sailplaneAirframes }),

        // ── Rarity one-shots ──
        Achievement(id: "firstrare", title: "First Rare", summary: "Catch a rare-tier plane",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { min(1, $0.rareTierCatches) }),
        Achievement(id: "epic", title: "Epic Encounter", summary: "Catch an epic-tier plane",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { min(1, $0.epicTierCatches) }),
        Achievement(id: "legendary", title: "Legendary", summary: "Catch a legendary plane",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { min(1, $0.legendaryTierCatches) }),

        // ── Catch-a-kind (visible goals) ──
        Achievement(id: "heavymetal", title: "Heavy Metal", summary: "Catch a 747, A380 or A340",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { $0.caughtTags.contains("heavymetal") ? 1 : 0 }),
        Achievement(id: "freighter", title: "Heavy Hauler", summary: "Catch a freighter",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { $0.caughtTags.contains("freighter") ? 1 : 0 }),
        Achievement(id: "bizjet", title: "Business Class", summary: "Catch a business jet",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { $0.caughtTags.contains("bizjet") ? 1 : 0 }),
        Achievement(id: "turboprop", title: "Spinning Props", summary: "Catch a turboprop",
                    tiers: [.init(tier: .gold, at: 1)],
                    progress: { $0.caughtTags.contains("turboprop") ? 1 : 0 }),

        // ── Collection / habit (visible) ──
        Achievement(id: "varietypack", title: "Variety Pack", summary: "Catch 5 different aircraft types",
                    tiers: [.init(tier: .gold, at: 5)],
                    progress: { $0.distinctTypes }),
        Achievement(id: "fulldeck", title: "Full Deck", summary: "Catch all 7 aircraft types",
                    tiers: [.init(tier: .gold, at: 7)],
                    progress: { $0.fullDeckTypes }),
        Achievement(id: "homebody", title: "Homebody", summary: "Make 10 catches from one spot",
                    tiers: [.init(tier: .gold, at: 10)],
                    progress: { $0.maxCatchesAtOnePlace }),

        // ── Secret — a masked "???" in the list until earned. ──
        Achievement(id: "mrworldwide", title: "Mr. Worldwide", summary: "Catch planes in two countries",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.distinctCountries >= 2 ? 1 : 0 }),
        Achievement(id: "hattrick", title: "Hat Trick", summary: "Catch three planes within ten minutes",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.bestBurstWithinTenMin >= 3 ? 1 : 0 }),
        Achievement(id: "redeye", title: "Red Eye", summary: "Catch one between 2 and 5 AM",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { min(1, $0.redEyeCatches) }),
        Achievement(id: "repeat", title: "Repeat Customer", summary: "Catch the same airframe on two different days",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.hasRepeatAirframeAcrossDays ? 1 : 0 }),
        Achievement(id: "streak", title: "Streak", summary: "Catch on seven days in a row",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.longestDayStreak >= 7 ? 1 : 0 }),
        // 25 km = 15.5 mi (15.53; the copy rounds, the threshold doesn't).
        Achievement(id: "longshot", title: "Long Lens", summary: "Five catches past 25 km",
                    unitSummary: { u in
                        u.distance == .kilometers ? "Five catches past 25 km" : "Five catches past 15.5 mi"
                    },
                    tiers: [.init(tier: .gold, at: 5)], secret: true,
                    progress: { $0.farCatchCount }),
        Achievement(id: "multi", title: "Constellation", summary: "Catch 2+ planes in one frame",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.bestMultiCatchCount >= 2 ? 1 : 0 }),
        // Replaced Quintet (five in one frame) on 2026-12-27: a press catches
        // at most `maxCatchTargets` planes, so five was out of reach.
        Achievement(id: "triplet", title: "Triplet", summary: "Catch 3 planes in one frame",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.bestMultiCatchCount >= 3 ? 1 : 0 }),
        Achievement(id: "military", title: "Brass Hat", summary: "Catch a military aircraft",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.caughtTags.contains("military") ? 1 : 0 }),
        Achievement(id: "helicopter", title: "Whirlybird", summary: "Catch a helicopter",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.caughtTags.contains("helicopter") ? 1 : 0 }),
        Achievement(id: "sailplane", title: "Silent Flight", summary: "Catch a sailplane",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { min(1, $0.sailplaneAirframes) }),
        // "Sky High" (renamed from "Mile High", 2026-08-16). The id stays
        // "milehigh": TrophyLedger/recap history is keyed by id, and a new id
        // would re-fire the unlock for existing holders. Threshold is the exact
        // conversion — 40,000 ft = 12,192 m; the old rounded 12_000 m unlocked
        // at 39,370 ft (field report, 2026-08-16).
        // The unit copy is hand-written, not derived from the threshold: 914 m
        // formats as "2,999 ft", and the copy should say the round number the
        // threshold was chosen from. 12,192 m / 914 m ARE the exact figures.
        Achievement(id: "milehigh", title: "Sky High", summary: "Catch one above 40,000 ft",
                    unitSummary: { u in
                        u.altitude == .feet ? "Catch one above 40,000 ft" : "Catch one above 12,192 m"
                    },
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.highestAltitudeM >= 12_192 ? 1 : 0 }),
        // 268 m/s = 521 kt = 600 mph = 965 km/h. The cards used to say kt while
        // this copy said mph; with a speed unit the copy follows the cards.
        Achievement(id: "speeddemon", title: "Speed Demon", summary: "Catch one doing 600+ mph",
                    unitSummary: { u in
                        switch u.speed {
                        case .knots: "Catch one doing 520+ kt"
                        case .mph: "Catch one doing 600+ mph"
                        case .kph: "Catch one doing 965+ km/h"
                        }
                    },
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.fastestVelocityMps >= 268 ? 1 : 0 }),
        Achievement(id: "marathon", title: "Marathon", summary: "Catch 10 planes in one day",
                    tiers: [.init(tier: .gold, at: 10)], secret: true,
                    progress: { $0.bestCatchesInOneDay }),
        Achievement(id: "aroundclock", title: "Around the Clock", summary: "Catch in all four parts of the day",
                    tiers: [.init(tier: .gold, at: 4)], secret: true,
                    progress: { $0.dayPartsCovered }),
        // Same exact-conversion fix as Sky High: 3,000 ft = 914 m (the rounded
        // 1_000 m was ~280 ft more generous than the copy).
        Achievement(id: "ondeck", title: "On the Deck", summary: "Catch one below 3,000 ft",
                    unitSummary: { u in
                        u.altitude == .feet ? "Catch one below 3,000 ft" : "Catch one below 914 m"
                    },
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.lowestAltitudeM <= 914 ? 1 : 0 }),
        Achievement(id: "weekend", title: "Weekend Warrior", summary: "Catch on a Saturday and a Sunday",
                    tiers: [.init(tier: .gold, at: 2)], secret: true,
                    progress: { $0.weekendDaysHit }),
        Achievement(id: "dawn", title: "Dawn Patrol", summary: "Catch one between 4 and 7 AM",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.hadDawnCatch ? 1 : 0 }),
        Achievement(id: "doubleheader", title: "Doubleheader", summary: "Catch the same airline twice in a row",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.hadConsecutiveSameOperator ? 1 : 0 }),
        // Hot Streak (2026-07-10 expansion): three correct route calls IN A
        // ROW — consecutive over answered rounds in caughtAt order (a wrong
        // answer resets; a catch with no round, or a SKIP, doesn't break it).
        Achievement(id: "hotstreak", title: "Hot Streak", summary: "Three correct route calls in a row",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.bestGuessStreak >= 3 ? 1 : 0 }),
        // Dynasty (dynamic-leaderboards PR3): three weekly crowns, off the
        // same server-fact input as Top Flight. Secret — masked `???` until
        // earned, the Hot Streak treatment. Deliberately not chained behind
        // Top Flight: secret achievements are always listed, masked, and the
        // 3-win threshold subsumes the 1-win gate anyway.
        Achievement(id: "dynasty", title: "Dynasty", summary: "Win 3 weekly leaderboards",
                    tiers: [.init(tier: .gold, at: 3)], secret: true,
                    progress: { $0.weeklyWins }),
        // The grounded easter egg (wishlist #9): tapping a parked plane
        // creates no Catch row (correctly), so this derives from the
        // event-based `triedGroundedCatch` input, not the Hangar.
        Achievement(id: "groundstop", title: "Ground Stop", summary: "Try to catch a parked plane",
                    tiers: [.init(tier: .gold, at: 1)], secret: true,
                    progress: { $0.triedGroundedCatch ? 1 : 0 }),
    ]

    // MARK: - Evaluation

    #if DEBUG
    /// Full-Hangar passes that ran on the main thread, for the test that
    /// counts what one Profile render costs. Only touched on main.
    nonisolated(unsafe) static var mainThreadInputsPasses = 0
    #endif

    /// Compute the input totals from a flat list of catches, plus the
    /// event-based inputs from `events` and the server-fact inputs from
    /// `standing` (both defaulted to their standard-defaults stores so the
    /// existing call sites — Profile, Hangar trophies, unlock center — pick
    /// up event badges and leaderboard-win facts with zero churn; tests
    /// inject suite-scoped stores).
    static func inputs(
        from catches: [Catch],
        events: TrophyEventStore = TrophyEventStore(),
        standing: LeaderboardStandingCache = LeaderboardStandingCache()
    ) -> TrophyProgressInputs {
        #if DEBUG
        if Thread.isMainThread { mainThreadInputsPasses += 1 }
        #endif
        var unique = Set<String>()
        var rarePlusUnique = Set<String>()
        var operators = Set<String>()
        var places = Set<String>()
        // Day-bucketed metrics key off `Streaks.dayKey` — the FROZEN
        // insert-time local-day label, not a re-derivation of `caughtAt` in
        // whatever zone the phone is in now. One owner for "what day is this
        // catch on" means the streak trophy, the Profile streak card and the
        // reminder planner can never disagree (they used to: the trophy
        // bucketed in the current zone, so a flight home could rewrite it).
        // These keys sort chronologically as strings, which is all the day
        // metrics below need.
        var days = Set<String>()
        var countries = Set<String>()
        var wide = 0, narrow = 0, regional = 0
        // Heritage counts distinct AIRFRAMES (icao24, the `uniqueAirframes`
        // rule), so one resident Cub caught on five days is one, not five.
        var heritageAirframes = Set<String>()
        var rare = 0, epic = 0, legendary = 0
        var longest: Double = 0
        var night = 0, far = 0, redEye = 0
        var tags = Set<String>()
        var highestAlt: Double = 0, fastestVel: Double = 0
        var lowestAlt = Double.greatestFiniteMagnitude
        var dayCounts: [String: Int] = [:]  // catches per day → best-in-day
        var dayParts = Set<String>()       // distinct {night, morning, afternoon, evening}
        var placeCounts: [String: Int] = [:]  // catches per place → best-at-one-place
        var types = Set<String>()          // distinct resolved aircraft types
        var weekendDays = Set<Int>()       // distinct weekend weekdays caught on
        var hadDawn = false
        var opTimeline: [(Date, String)] = []  // (time, operator) → consecutive check
        // Per-airframe day set (repeat-customer) and all catch timestamps
        // (burst) — derived after the loop.
        var icaoDays: [String: Set<String>] = [:]
        var catchKeys = Set<String>()      // plane + day: the catch count
        var timestamps: [Date] = []
        // Rows per exact catch instant. Every row from one press shares
        // `caughtAt`; only instants with 2+ rows get a distinct-airframe set
        // (after the loop), so a 4,000-catch Hangar of single presses
        // allocates no per-instant sets.
        var rowsPerInstant: [Date: Int] = [:]
        // One match key per DISTINCT set of match strings (exactly
        // `CardSets.distinctMatchKeys(for:)`), plus each catch's index into
        // it. Built here, in the same pass, so the per-catch key derivation
        // still happens exactly once.
        var keyGroups: [CardSets.CatchMatchKey] = []
        var keyGroupIndex: [KeyStrings: Int] = [:]
        var groupOfCatch: [Int] = []
        groupOfCatch.reserveCapacity(catches.count)
        var totalPoints = 0
        // (time, correct) for ANSWERED bonus rounds only — skipped/never-
        // offered rounds leave guessCorrect nil and don't participate.
        var guessTimeline: [(Date, Bool)] = []
        var notableAirframes = Set<String>()
        var sailplaneAirframes = Set<String>()
        let calendar = Calendar(identifier: .gregorian)

        for c in catches {
            unique.insert(c.icao24)
            if c.notableInfo != nil {
                notableAirframes.insert(c.icao24)
            }
            if isSailplane(typecode: c.typecode, category: c.category) {
                sailplaneAirframes.insert(c.icao24)
            }
            let r = c.resolvedRarity
            let t = c.resolvedType
            totalPoints += r.basePoints
            if let correct = c.guessCorrect {
                guessTimeline.append((c.caughtAt, correct))
            }
            switch r {
            case .rare:      rare += 1; rarePlusUnique.insert(c.icao24)
            case .epic:      epic += 1; rarePlusUnique.insert(c.icao24)
            case .legendary: legendary += 1; rarePlusUnique.insert(c.icao24)
            default: break
            }
            switch t {
            case .narrow:   narrow += 1
            case .wide:     wide += 1
            case .regional: regional += 1
            case .heritage: heritageAirframes.insert(c.icao24)
            default: break
            }
            if let op = c.operatorName?.trimmingCharacters(in: .whitespacesAndNewlines), !op.isEmpty {
                operators.insert(op)
                opTimeline.append((c.caughtAt, op.lowercased()))
            }
            if let place = c.placeName?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty {
                places.insert(place)
                placeCounts[place, default: 0] += 1
            }
            if let country = c.country?.trimmingCharacters(in: .whitespacesAndNewlines), !country.isEmpty {
                countries.insert(country)
            }
            let day = Streaks.dayKey(for: c)
            days.insert(day)
            dayCounts[day, default: 0] += 1
            icaoDays[c.icao24, default: []].insert(day)
            catchKeys.insert(Streaks.catchKey(for: c))
            timestamps.append(c.caughtAt)
            rowsPerInstant[c.caughtAt, default: 0] += 1
            let key = CardSets.matchKey(for: c)
            let strings = KeyStrings(typecode: key.typecode, rawModel: key.rawModelLowercased,
                                     canonical: key.canonicalLowercased,
                                     listedAirframe: key.listedAirframe)
            if let existing = keyGroupIndex[strings] {
                groupOfCatch.append(existing)
            } else {
                keyGroupIndex[strings] = keyGroups.count
                groupOfCatch.append(keyGroups.count)
                keyGroups.append(key)
            }
            let km = c.slantDistanceMeters / 1000
            if km > longest { longest = km }
            if km >= 25 { far += 1 }
            let hour = calendar.component(.hour, from: c.caughtAt)
            if hour >= 20 || hour < 6 { night += 1 }
            if hour >= 2 && hour < 5 { redEye += 1 }
            dayParts.insert(dayPart(forHour: hour))
            if hour >= 4 && hour < 7 { hadDawn = true }
            tags.formUnion(aircraftTags(model: c.model, manufacturer: c.manufacturer,
                                        typecode: c.typecode, operatorName: c.operatorName,
                                        type: t, category: c.category))
            types.insert(t.rawValue)
            if let alt = c.altitudeMeters {
                if alt > highestAlt { highestAlt = alt }
                if alt > 0 && alt < lowestAlt { lowestAlt = alt }  // skip ground/bad zeros
            }
            if let vel = c.velocityMps, vel > fastestVel { fastestVel = vel }
            let weekday = calendar.component(.weekday, from: c.caughtAt)
            if weekday == 1 || weekday == 7 { weekendDays.insert(weekday) }
        }

        // Repeat customer: any airframe caught on two or more distinct days.
        let hasRepeat = icaoDays.values.contains { $0.count >= 2 }
        // Hat Trick: most catches inside any 10-minute (600 s) sliding window.
        let bestBurst = maxCountWithinWindow(timestamps, seconds: 600)
        // Streak: longest run of consecutive calendar days with a catch —
        // the streak engine's own computation, so the secret 7-day trophy and
        // the Profile card count the same run.
        // Covered days (StreakCover.swift) bridge here exactly as they do on
        // the Profile, so "best 9" there is never two short runs here.
        let longestStreak = Streaks.longestStreak(days: days, covered: Streaks.coveredDays())
        // Doubleheader: two time-adjacent catches share an operator.
        let consecutiveOp = hasConsecutiveSameOperator(opTimeline)

        // Fully-collected make/model families — drives the Set Master trophy.
        // Derive the per-catch match keys ONCE and share them across every
        // family: without this, each family re-derived the same per-catch
        // strings (canonical()/lowercased()) while scanning all catches for
        // its mostly-locked entries — tens of thousands of allocations per
        // `inputs()` call. `progress(of:againstKeys:)` reuses the single pass.
        // Distinct keys only (identical result): with every key, this loop
        // was nearly all of `inputs()` on a 4,600-catch Hangar (~2.7 s).
        // `keyGroups` holds exactly `CardSets.distinctMatchKeys(for:)` (first
        // key per distinct match strings, in catch order), built inside the
        // main loop above so the heritage check below can reuse it.
        let completedSets = CardSets.families.reduce(into: 0) { acc, set in
            let p = CardSets.progress(of: set, againstKeys: keyGroups)
            if p.total > 0 && p.caught == p.total { acc += 1 }
        }

        // Heritage: no typecode in AircraftTypes.json resolves to the
        // `.heritage` type (the generator never emits it), so Heritage,
        // Living History and Full Deck were unreachable. The curated
        // "Vintage & warbirds" family is already declared `.heritage`, so a
        // catch that fills one of its slots counts as a heritage catch —
        // minus the modern airframes its name tokens also match.
        // Checked once per DISTINCT key (a dozen entries × a few hundred
        // keys), never per catch — `inputs` was the 1.2.0 launch-hang site.
        var vintageGroup = [Bool](repeating: false, count: keyGroups.count)
        if let vintage = CardSets.families.first(where: { $0.id == heritageFamilyID }) {
            for (i, key) in keyGroups.enumerated() where !isModernLookalike(key) {
                vintageGroup[i] = vintage.entries.contains { CardSets.matches(key: key, entry: $0) }
            }
        }
        // One cheap index pass, only when something needs it: collect the
        // vintage airframes, and the distinct airframes of each multi-row
        // instant (a restored duplicate row — same icao24, same instant —
        // must not turn one catch into a multi-catch).
        let anyVintage = vintageGroup.contains(true)
        let anyMultiRow = rowsPerInstant.values.contains { $0 >= 2 }
        var bestMultiCatch = catches.isEmpty ? 0 : 1
        if anyVintage || anyMultiRow {
            var pressGroups: [Date: Set<String>] = [:]
            for (i, c) in catches.enumerated() {
                if vintageGroup[groupOfCatch[i]], !isModernManufacturer(c.manufacturer) {
                    heritageAirframes.insert(c.icao24)
                }
                if anyMultiRow, (rowsPerInstant[c.caughtAt] ?? 0) >= 2 {
                    pressGroups[c.caughtAt, default: []].insert(c.icao24)
                }
            }
            bestMultiCatch = max(bestMultiCatch, pressGroups.values.map(\.count).max() ?? 0)
        }
        // Full Deck only: a vintage catch stands in for the seventh type
        // even though its card still shows its table type (GA). Variety
        // Pack keeps `types.count`, so the same catch never counts as two.
        let fullDeckTypes = types.count
            + (!heritageAirframes.isEmpty && !types.contains(AircraftType.heritage.rawValue) ? 1 : 0)

        return TrophyProgressInputs(
            totalCatches: catches.count,
            uniqueAirframes: unique.count,
            wideBodyCatches: wide,
            regionalCatches: regional,
            heritageCatches: heritageAirframes.count,
            rareTierCatches: rare,
            epicTierCatches: epic,
            legendaryTierCatches: legendary,
            rarePlusUnique: rarePlusUnique.count,
            longestSlantKm: longest,
            bestMultiCatchCount: bestMultiCatch,
            nightCatches: night,
            narrowBodyCatches: narrow,
            uniqueOperators: operators.count,
            uniquePlaces: places.count,
            completedSets: completedSets,
            distinctDays: days.count,
            distinctCountries: countries.count,
            farCatchCount: far,
            redEyeCatches: redEye,
            bestBurstWithinTenMin: bestBurst,
            hasRepeatAirframeAcrossDays: hasRepeat,
            longestDayStreak: longestStreak,
            caughtTags: tags,
            highestAltitudeM: highestAlt,
            fastestVelocityMps: fastestVel,
            bestCatchesInOneDay: dayCounts.values.max() ?? 0,
            dayPartsCovered: dayParts.count,
            lowestAltitudeM: lowestAlt,
            maxCatchesAtOnePlace: placeCounts.values.max() ?? 0,
            distinctTypes: types.count,
            fullDeckTypes: fullDeckTypes,
            weekendDaysHit: weekendDays.count,
            hadDawnCatch: hadDawn,
            hadConsecutiveSameOperator: consecutiveOp,
            triedGroundedCatch: events.hasOccurred(.groundedCatchAttempt),
            totalPoints: totalPoints,
            correctGuesses: guessTimeline.filter(\.1).count,
            bestGuessStreak: bestGuessStreak(guessTimeline),
            weeklyWins: standing.weeklyWins,
            everToppedAllTime: standing.everToppedAllTime,
            notableAirframes: notableAirframes.count,
            sailplaneAirframes: sailplaneAirframes.count,
            catchCount: catchKeys.count
        )
    }

    /// A sailplane, for Silent Flight and the Sailplanes levels: the
    /// airframe broadcasts the glider emitter category (B1), or its typecode
    /// fills a slot of the Sailplanes set. The typecode list is the set's
    /// own (`CardSets.sailplaneTypecodes`), so the two never disagree; the
    /// category also counts a glider the registry has no type for.
    static func isSailplane(typecode: String?, category: String?) -> Bool {
        if EmitterCategory(rawValue: category) == .glider { return true }
        guard let tc = typecode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !tc.isEmpty else { return false }
        return CardSets.sailplaneTypecodes.contains(tc)
    }

    /// Longest run of consecutive `true` verdicts over the answered-round
    /// timeline, ordered by catch time (Hot Streak). The timeline already
    /// excludes unanswered catches, so a plain catch (or a SKIP) between two
    /// correct calls doesn't break a streak — only a wrong answer resets it.
    static func bestGuessStreak(_ timeline: [(Date, Bool)]) -> Int {
        var best = 0
        var run = 0
        // Ties at one instant (a multi-catch press) break wrong-answer first,
        // so the result never depends on the caller's fetch order: the
        // shared `TrophyInputsMemo` serves screens that fetch differently.
        for (_, correct) in timeline.sorted(by: { ($0.0, $0.1 ? 1 : 0) < ($1.0, $1.1 ? 1 : 0) }) {
            run = correct ? run + 1 : 0
            best = max(best, run)
        }
        return best
    }

    /// The curated family whose slots count as heritage catches.
    static let heritageFamilyID = "fam-vintage"

    /// The three strings `CardSets.matches(key:entry:)` reads. Two catches
    /// with equal strings match exactly the same set entries, so the set
    /// math only needs one key per distinct value (the same rule as
    /// `CardSets.distinctMatchKeys`). `Hashable` lets it be a dictionary key.
    private struct KeyStrings: Hashable {
        let typecode: String?
        let rawModel: String
        let canonical: String
        /// See `CardSets.CatchMatchKey.listedAirframe`: nil for ordinary planes.
        let listedAirframe: String?
    }

    /// Modern airframes whose names hit a "Vintage & warbirds" token: the
    /// CubCrafters Carbon Cub / Sport Cub / XCub ("carbon cub"), the
    /// Beechcraft T-6 Texan II and AT-6 Wolverine ("texan", "at-6"), and the
    /// Fly Synthesis Texan microlight. Excluded from HERITAGE credit only;
    /// set membership is unchanged. The Piper PA-18 Super Cub is NOT
    /// excluded — whether it counts as heritage is an open taste call.
    static let modernLookalikeTypecodes: Set<String> = ["CC11", "CC19", "TEX2", "TEXA"]
    static let modernLookalikeTokens = ["carbon cub", "xcub", "sport cub", "cubcrafters", "cub crafters",
                                        "texan ii", "texan 2", "wolverine"]

    static func isModernLookalike(_ key: CardSets.CatchMatchKey) -> Bool {
        if let tc = key.typecode?.uppercased(), modernLookalikeTypecodes.contains(tc) { return true }
        return modernLookalikeTokens.contains {
            key.rawModelLowercased.contains($0) || key.canonicalLowercased.contains($0)
        }
    }

    /// Texan II builders (Raytheon → Hawker Beechcraft → Beechcraft →
    /// Textron) and CubCrafters: a "T-6A Texan" row with no typecode from
    /// one of these is the modern trainer, not the North American warbird.
    /// Read per catch (manufacturer isn't part of the match key).
    static func isModernManufacturer(_ manufacturer: String?) -> Bool {
        guard let m = manufacturer?.lowercased(), !m.isEmpty else { return false }
        return ["beech", "raytheon", "textron", "cubcrafters", "cub crafters"].contains { m.contains($0) }
    }

    /// True if any two time-adjacent catches share the same operator
    /// (Doubleheader). Sorts the (time, operator) timeline and scans neighbors.
    /// Ties at one instant (a multi-catch press) sort by operator, so the
    /// answer doesn't depend on fetch order (the shared `TrophyInputsMemo`
    /// serves screens that fetch differently). That also makes two
    /// same-operator planes in one press count, as they already did whenever
    /// the fetch happened to put them side by side.
    static func hasConsecutiveSameOperator(_ timeline: [(Date, String)]) -> Bool {
        let sorted = timeline.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        for i in 1..<max(1, sorted.count) where i < sorted.count {
            if sorted[i].1 == sorted[i - 1].1 { return true }
        }
        return false
    }

    /// Which part of the day an hour falls in (for the Around the Clock trophy).
    static func dayPart(forHour hour: Int) -> String {
        switch hour {
        case 5..<12:  return "morning"
        case 12..<17: return "afternoon"
        case 17..<21: return "evening"
        default:      return "night"
        }
    }

    /// Heuristic aircraft tags derived from a catch's metadata — drives the
    /// "catch a <kind>" trophies. Tags are coarse and intentionally generous
    /// (a catch can carry several).
    static func aircraftTags(
        model: String?, manufacturer: String?, typecode: String?,
        operatorName: String?, type: AircraftType, category: String? = nil
    ) -> Set<String> {
        var tags = Set<String>()
        let hay = "\(model ?? "") \(manufacturer ?? "") \(typecode ?? "")".lowercased()
        let op = (operatorName ?? "").lowercased()

        // Iconic four-engine giants.
        if hay.contains("747") || hay.contains("a380") || hay.contains("a340") {
            tags.insert("heavymetal")
        }
        // Freighters — cargo operator, or an explicit freighter model.
        let cargoOps = ["fedex", "ups", "atlas", "cargolux", "dhl", "cargo",
                        "kalitta", "abx", "amerijet", "western global", "polar air", "national air"]
        if cargoOps.contains(where: { op.contains($0) })
            || hay.contains("freighter") || hay.contains("-f ") || hay.hasSuffix("f")
            || hay.contains("bcf") || hay.contains("scf") {
            tags.insert("freighter")
        }
        // Turboprops.
        let props = ["dash 8", "dhc-8", "q400", "atr ", "atr-", "king air", "pc-12", "pc12",
                     "caravan", "c208", "saab 340", "saab 2000", "do 228", "twin otter", "metroliner"]
        if props.contains(where: { hay.contains($0) }) { tags.insert("turboprop") }
        // Helicopters. The ADS-B emitter category (A7) is authoritative — the
        // airframe broadcasts that it IS a rotorcraft — so it wins outright. The
        // brand/typecode string match stays as a fallback for older catches with
        // no recorded category and for feeds that omit it.
        let heli = ["helicopter", "robinson", "sikorsky", "eurocopter", "airbus helicopters",
                    "bell ", "agusta", "leonardo heli", "md helicopter", "enstrom",
                    "r44", "r66", "ec1", "as35", "h125", "h135", "h145", "uh-", "ah-", "ch-"]
        if EmitterCategory(rawValue: category) == .rotorcraft
            || heli.contains(where: { hay.contains($0) }) {
            tags.insert("helicopter")
        }
        // Type-derived.
        if type == .mil { tags.insert("military") }
        if type == .biz { tags.insert("bizjet") }
        return tags
    }

    /// Max number of timestamps inside any sliding window of `seconds`.
    /// Two-pointer over the sorted sequence: each timestamp is a candidate
    /// window start, so a burst spanning a fixed-bucket boundary still
    /// counts. O(n log n) sort + O(n) sweep — cheap enough for the per-render
    /// `inputs(from:)` even at hundreds of catches.
    static func maxCountWithinWindow(_ times: [Date], seconds: TimeInterval) -> Int {
        guard !times.isEmpty else { return 0 }
        let sorted = times.sorted()
        var best = 1
        var i = 0
        for j in sorted.indices {
            while sorted[j].timeIntervalSince(sorted[i]) > seconds { i += 1 }
            best = max(best, j - i + 1)
        }
        return best
    }

}

// MARK: - Per-achievement evaluation

// `nonisolated` does not propagate from the struct to its extensions under
// Xcode 26's MainActor-by-default isolation, so this extension must opt out
// explicitly — otherwise these pure evaluators become implicitly @MainActor
// and can't be called from `nonisolated` callers like `TrophyUnlock`.
nonisolated extension Achievement {

    /// The single threshold this binary achievement is earned at.
    var threshold: Int { tiers.first?.at ?? 1 }

    /// Earned once progress reaches the threshold. Every achievement is a
    /// single binary bar now (no tier ramp).
    func isEarned(inputs: TrophyProgressInputs) -> Bool {
        currentProgress(inputs: inputs) >= threshold
    }

    /// A single-tier achievement (every one in the roster today).
    var isOneShot: Bool { tiers.count == 1 }

    /// Current value of the progress metric.
    func currentProgress(inputs: TrophyProgressInputs) -> Int {
        progress(inputs)
    }

    /// Highest tier whose threshold the user has met, or nil if
    /// none have been reached yet.
    func currentTier(inputs: TrophyProgressInputs) -> TrophyTier? {
        let p = currentProgress(inputs: inputs)
        var unlocked: TrophyTier?
        for step in tiers where p >= step.at {
            unlocked = step.tier
        }
        return unlocked
    }

    /// Next tier still to reach, or nil when all tiers are unlocked.
    func nextTier(inputs: TrophyProgressInputs) -> AchievementTier? {
        let p = currentProgress(inputs: inputs)
        return tiers.first { p < $0.at }
    }

    /// True when no tier has been unlocked yet.
    func isLocked(inputs: TrophyProgressInputs) -> Bool {
        currentTier(inputs: inputs) == nil
    }
}
