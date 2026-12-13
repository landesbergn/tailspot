//
//  GuessRound.swift
//  Tailspot
//
//  The value types for the in-card ROUTE BONUS ROUND (game-layer PR3; route-only
//  per Noah 2026-07-09; redesigned in-card per Noah 2026-07-10). The player-facing
//  UI is NOT here — it lives ON the reveal card (`RouteBonusRound` inside
//  CatchRevealView), so the guess and the reveal are one fluid surface instead of
//  a separate pre-reveal screen (the old `GuessRoundView` full-screen cover was
//  removed). What survives here is the pure, off-MainActor logic:
//
//    - `GuessRoundQuestion` — the route prompt + 4 chips + correct value the card
//      renders. Built by ContentView from `GuessOptions`.
//    - `GuessRoundPlanner` — the pure eligibility translation (catch batch shape +
//      frozen route → GuessScheduler inputs), so ContentView's sequencing stays a
//      thin, unit-tested call.
//
//  Both are `nonisolated` per repo convention (pure value data / geometry).
//

import Foundation

// MARK: - RouteCheck

/// The server's plausibility check of a route, plus where the app got the
/// route from. Decides whether the quiz may use the route as its answer key,
/// and rides on the guess telemetry so the wrong-answer rate can be cut by
/// source and by check.
///
/// Why it exists: the only free route data is a table keyed by callsign with
/// no flight date, so a filing can be stale (the number was reused for a
/// different city pair) or reversed, and the app was quizzing on whatever
/// came back. Since 2026-12-12 the server compares each filing against the
/// plane's own track and climb/descent and says "high" or "low".
nonisolated struct RouteCheck: Equatable, Sendable {
    /// Where the catch's route came from.
    enum Source: String, Sendable {
        /// On the plane in the live `/v1/aircraft` feed at catch time.
        case feed
        /// The catch-time `/v1/routes` lookup (the feed had no route yet).
        case catchTimeResolve = "catch_time_resolve"
        /// The Hangar backfill, after the fact. Never hosts a quiz today;
        /// listed so the telemetry vocabulary is complete.
        case backfill
    }

    var source: Source
    /// "high" / "low", or nil from a server that predates the check.
    var confidence: String? = nil
    /// "fixed" (two-airport filing) or "leg" (picked from a multi-leg one).
    var filing: String? = nil
    /// The server check that decided the confidence ("enroute", "arrival",
    /// "track", "climbing_at_destination", ...). Telemetry only.
    var check: String? = nil
    var trackErrDeg: Double? = nil
    var corridorKm: Double? = nil
    var endKm: Double? = nil

    /// False only when the server explicitly said "low". A missing verdict
    /// (older server) keeps the pre-check behaviour: the quiz runs.
    var allowsQuiz: Bool { confidence?.lowercased() != "low" }
}

// MARK: - GuessRoundQuestion

/// The route question the reveal card renders as its bonus round. Built by the
/// caller (ContentView) from `GuessOptions`, so the card stays a pure renderer of
/// a prompt + 4 chips + a resolution callback. `nonisolated` per repo convention
/// (pure value data wrapping a Sendable option set).
nonisolated struct GuessRoundQuestion: Equatable, Sendable {
    let route: GuessOptions.RouteQuestion
    /// Where the route came from and what the server made of it. Telemetry
    /// only once the question exists (the gate ran before it was built).
    var routeCheck: RouteCheck? = nil

    init(route: GuessOptions.RouteQuestion) {
        self.route = route
    }

    init(route: GuessOptions.RouteQuestion, routeCheck: RouteCheck?) {
        self.route = route
        self.routeCheck = routeCheck
    }

    /// The wire/stored kind — always `.route` (type guessing was cut).
    var kind: GuessKind { .route }

    /// The 4 shuffled option chips (correct answer embedded).
    var options: [GuessOptions.Option] { route.options }

    /// The correct option's `value` — the local verdict compares a tap's
    /// `value` against this (`tapped.value == correctValue`).
    var correctValue: String { route.correctValue }

    /// The prompt copy — keyed off the asked endpoint (the one farther from
    /// the observer).
    var prompt: String {
        switch route.endpoint {
        case .origin:      return "Where's it coming from?"
        case .destination: return "Where's it headed?"
        }
    }
}

// MARK: - GuessRoundPlanner

/// The pure translation from a catch batch + its single fresh row to the
/// `GuessScheduler` inputs — factored out of ContentView so the "should this
/// catch get a bonus round?" decision is unit-testable off the MainActor and
/// ContentView's sequencing stays a thin call. `nonisolated` per convention.
///
/// NOTE the round is offered ONLY for a fresh single catch (a duplicate awards
/// no points to bonus; a multi-catch owns its own `MultiCatchReveal`; a
/// legacy suspect is excluded for compatibility with rows from the retired
/// review flow). The
/// scheduler still owns cadence — this only derives its inputs.
nonisolated enum GuessRoundPlanner {

    /// The `GuessScheduler` inputs a catch batch produces.
    struct Inputs: Equatable, Sendable {
        /// Exactly one fresh row and no duplicates — the only shape eligible
        /// for a round (the batch gate).
        let isFreshSingle: Bool
        /// The row carries a legacy gate flag (`Catch.suspectReason != nil`).
        let isSuspect: Bool
        /// A route question can be built from the row's frozen endpoints AND
        /// the server did not mark the route low confidence.
        let routeAvailable: Bool
        /// A question could have been built but the server's check said the
        /// route is not a safe answer key. Telemetry only: it sizes what the
        /// confidence gate costs in rounds.
        var suppressedForConfidence: Bool = false

        /// A round can only fire when the batch is a fresh single AND a route
        /// question can render honest options. (Cadence + the suspect guard
        /// are the scheduler's call, not this flag's.)
        var canOfferRound: Bool {
            isFreshSingle && routeAvailable
        }
    }

    static func inputs(
        freshCount: Int,
        duplicateCount: Int,
        suspectReason: String?,
        originIcao: String?,
        destIcao: String?,
        routeCheck: RouteCheck? = nil
    ) -> Inputs {
        let buildable = GuessOptions.routeAvailable(originIcao: originIcao, destIcao: destIcao)
        let confident = routeCheck?.allowsQuiz ?? true
        return Inputs(
            isFreshSingle: freshCount == 1 && duplicateCount == 0,
            isSuspect: suspectReason != nil,
            routeAvailable: buildable && confident,
            suppressedForConfidence: buildable && !confident
        )
    }

    /// The check that goes with a fresh catch's route. The row took its route
    /// from the live feed when the feed had one, else from the catch-time
    /// lookup (see the row construction in ContentView.performCatch); this
    /// mirrors that choice so the check always describes the route on the row.
    static func routeCheck(feed: Aircraft?, resolved: BackendAircraft.Route?) -> RouteCheck? {
        if let feed, feed.originIcao != nil || feed.destIcao != nil {
            return feed.routeCheck ?? RouteCheck(source: .feed)
        }
        return resolved?.routeCheck(source: .catchTimeResolve)
    }
}
