//
//  CatchTelemetry.swift
//  Tailspot
//
//  Catch-lifecycle analytics for the catch-confirmation-rate north-star
//  (STRATEGY.md). The catch path lives deep inside ContentView (untestable
//  in isolation) and the delete path in `CatchDeletion`, so
//  the *logic* (which event, which properties) is factored out here as
//  pure builders that unit tests can pin, with thin `@MainActor` wrappers
//  that read a `Catch` and hand off to `Analytics.capture`.
//
//  Events (via Analytics.swift):
//    - catch_performed  — fires once per processed target on a catch tap.
//                         Successful catches carry rarity/type/slant PLUS
//                         (2026-08-13) the aircraft identity, as-observed
//                         route, and tier base_points — everything honestly
//                         known at catch time. NOT here by design: place_name
//                         (reverse-geocode is async post-save) and the
//                         awarded points/bonuses (decided at reveal/upload)
//                         — both live on catch_uploaded. Duplicates (already
//                         in the Hangar, no new row) carry only
//                         icao24 + is_duplicate=true.
//    - catch_uploaded   — fires once per catch the backend accepts. Carries
//                         the aircraft IDENTITY snapshotted on the Catch
//                         (tail number, typecode, manufacturer, model,
//                         operator, type, ADS-B category, callsign) plus the
//                         authoritative rarity/points/duplicate from the
//                         server response and the bonus outcomes behind that
//                         points total (first_of_type; guess_kind +
//                         guess_correct when a round ran) — so PostHog can
//                         show *which* plane was caught and *why* it scored
//                         what it did. Airframe attributes, not user PII; the
//                         only location is the coarse reverse-geocoded
//                         place_name (no precise coordinates).
//                         A notable plane adds notable_kind, notable_name
//                         (when the server names it), notable_claimed and
//                         notable_confirmed.
//    - catch_deleted    — fires once per deleted catch (`count` is 1: since
//                         2026-11-05 a delete removes one catch, not every
//                         catch a HangarRow groups).
//
//  Authenticity gates are shadow telemetry: they never block a catch or ask
//  the user to validate one. A strong whole-frame not-sky verdict is also
//  copied onto catch_performed so private integrity review can distinguish a
//  caught plane from a gate sample without joining on timing.
//
//  THE CATCH-TAP SEQUENCE (verified against the code paths in ContentView and
//  against production event streams, 2026-08-31 — keep new instrumentation
//  consistent with this shape):
//
//    catch_local_gate            gate telemetry, once per target
//      ├─ catch_blocked_outdoors  gate 1 (indoor) raised suspicion
//      ├─ catch_blocked_size      gate 2 (angular size) raised suspicion
//      └─ catch_uncertain_aim     aim confidence was low
//           ↓
//    catch_detector_gate         L4 detector verdict (shadow), once per searched plane
//           ↓
//    catch_performed             ONE per processed target — the catch is
//                                committed locally and a `Catch` row exists.
//                                Duplicates fire this too, with
//                                is_duplicate=true and no other properties.
//           ↓
//    first_plane_catch           only on the tap that took the Hangar from
//                                empty; latched once per install.
//           ↓
//    catch_suspected             combined shadow signal for an affected row.
//                                Fires AFTER catch_performed and has no UI or
//                                upload effect.
//           ↓
//    catch_pipeline_timing       end of the synchronous tap work.
//           ↓  (the reveal is presented; a guess round may run here —
//              guess_round_shown / _answered / _skipped)
//    catch_uploaded              the backend accepted the catch. `duplicate`
//                                here is the SERVER's verdict, and is the flag
//                                that makes a row count as a valid catch.
//
//  Two traps worth stating explicitly, because both are easy to get backwards:
//   - `catch_uncertain_aim`, `catch_blocked_outdoors` and `catch_blocked_size`
//     are NOT dead ends. They are silent shadow signals and the catch proceeds
//     normally. The only true dead end is `grounded_catch_attempt` (a tap
//     on a parked plane: no `Catch` row is ever created).
//   - catch_performed > catch_uploaded is EXPECTED, not loss. Duplicates fire
//     performed but never upload.
//

import Foundation

nonisolated enum CatchTelemetry {

    static let performedEvent = "catch_performed"
    /// A tap on or near a labeled plane under the frame rule (2026-12-12):
    /// `outcome` is skip / restore / unassert / unassert_skip / promote /
    /// ignored_near_miss / ignored_not_in_press. The skip rate, and how
    /// often a tap on a lit plane still does nothing, both read off this.
    static let labelTapEvent = "plane_label_tap"
    /// A press made while one or more skipped planes were on screen.
    static let pressWithSkipsEvent = "catch_press_with_skips"
    static let uploadedEvent = "catch_uploaded"
    static let deletedEvent = "catch_deleted"
    // Gate-positive shadow streams. Names remain for dashboard continuity
    // with the pre-2026-07-04 blocking era; they do not describe current UI.
    static let blockedOutdoorsEvent = "catch_blocked_outdoors"
    /// Strong whole-frame label-suppression state entering / clearing. Event
    /// names remain for historical dashboard continuity; there is no visible
    /// indoor hint in current builds.
    static let indoorHintShownEvent = "indoor_hint_shown"
    static let indoorHintClearedEvent = "indoor_hint_cleared"
    static let blockedSizeEvent = "catch_blocked_size"
    // Uncertain-aim flag (2026-07-13). Fires when a center catch is flagged as
    // maybe-the-wrong-plane (off-crosshair + small under a poor compass) — the
    // calibration stream for the confidence floor.
    static let uncertainAimEvent = "catch_uncertain_aim"
    // Lever 2 (localized sky gate). `catch_local_gate` fires on EVERY catch
    // (shadow + enforce) with the per-target verdict + features — the
    // calibration stream for the on-device texture threshold.
    static let localGateEvent = "catch_local_gate"
    // Lever 4 (detector soft-gate). `catch_detector_gate` fires for every
    // searched plane (each single catch, and each plane of a frame-mode
    // multi-plane press; shadow + enforce) with the verdict + envelope
    // signals — the calibration stream that decides when enforcement is safe
    // to flip (watch the in-envelope no-detection rate on real catches).
    static let detectorGateEvent = "catch_detector_gate"
    // Combined authenticity shadow signal. The kept/discarded names are
    // retained as historical analytics constants only; new builds do not emit
    // them because the post-catch question is retired.
    static let suspectedEvent = "catch_suspected"
    static let suspectKeptEvent = "catch_suspect_kept"
    static let suspectDiscardedEvent = "catch_suspect_discarded"
    // Bonus-round engagement funnel (game-layer PR3). `guess_round_shown`
    // fires when the reveal's in-card guess chips pop in; `_answered` carries the
    // kind + local verdict (the per-device accuracy stream that watches for
    // 100%-correct cheat outliers — plan §A4) + elapsed ms; `_skipped` records
    // the quiet opt-out. Together they feed the catches-per-spotter analysis of
    // whether the guessing hook actually works.
    static let guessRoundShownEvent = "guess_round_shown"
    static let guessRoundAnsweredEvent = "guess_round_answered"
    static let guessRoundSkippedEvent = "guess_round_skipped"
    /// A fresh single catch had a route the quiz could have asked about, but
    /// the server marked it low confidence, so no round was offered. Fired
    /// before the cadence roll, so about two in three of these would have
    /// become rounds. Sizes what the confidence gate costs.
    static let guessRoundSuppressedEvent = "guess_round_suppressed"
    // Activation milestone: the user's very FIRST catch ever (the Hangar was
    // empty before this tap). The single most load-bearing activation edge —
    // ~36 openers → 5 catchers/30d (PLAN §9 #3) — so it gets a first-class
    // event funnels can pivot on, not a HogQL reconstruction over
    // catch_performed. Fired at most once per install (UserDefaults latch;
    // a reinstall wipes the Hangar AND the latch together, so "first catch
    // in this Hangar" stays true).
    static let firstCatchEvent = "first_plane_catch"
    static let firstCatchFiredKey = "tailspot.telemetry.firstCatchFired"
    // Grounded easter egg (2026-07-09): the user tapped a parked plane in
    // the AR view. No catch is attempted (grounded planes are never
    // catchable) — the toast + this event ARE the feature's output, and the
    // event doubles as the how-often-does-this-happen signal for the
    // "Ground Stop" secret badge.
    static let groundedAttemptEvent = "grounded_catch_attempt"

    // MARK: - Pure property builders (unit-tested)

    /// Properties for a successful catch of a single airframe.
    ///
    /// Since 2026-08-13 this also carries WHAT was caught — the aircraft
    /// identity + as-observed route off the fresh `Catch` row, and the tier's
    /// `base_points` — so PostHog can answer "which plane / which flight /
    /// worth what" directly on the north-star event. Deliberately absent:
    /// `place_name` (the reverse-geocode is async post-save, so it isn't known
    /// yet — it lives on `catch_uploaded`; PostHog's GeoIP covers coarse
    /// where), and the bonus/points TOTAL (first-of-type + guess bonuses are
    /// decided at reveal/upload — the server-authoritative `points` lives on
    /// `catch_uploaded`). Identity/route params follow the omit-blank rule.
    static func performedProperties(
        icao24: String,
        rarity: String,
        aircraftType: String,
        slantKm: Double,
        visualConfirmEnabled: Bool,
        visualFixConfidence: Float?,
        multiN: Int = 1,
        angularSizeArcmin: Double? = nil,
        detectorVerdict: DetectorGateVerdict? = nil,
        skyVerdict: SkyVerdict? = nil,
        basePoints: Int? = nil,
        registration: String? = nil,
        typecode: String? = nil,
        manufacturer: String? = nil,
        model: String? = nil,
        operatorName: String? = nil,
        callsign: String? = nil,
        category: String? = nil,
        originIcao: String? = nil,
        destIcao: String? = nil,
        catchMode: CatchMode? = nil,
        catchUuid: String? = nil,
        notableKind: String? = nil,
        notableInView: Int? = nil
    ) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = [
            "icao24": .string(icao24),
            "rarity": .string(rarity),
            "aircraft_type": .string(aircraftType),
            "slant_km": .double(slantKm),
            "is_duplicate": .bool(false),
            // Visual-confirmation context (2026-06-26 go-live): is the feature
            // on, and did the caught plane have a live detector fix at catch
            // time + how confident. The wild "is it actually helping?" signal.
            "visual_confirm_enabled": .bool(visualConfirmEnabled),
            "visual_fix_active": .bool(visualFixConfidence != nil),
            // Anti-cheat (PR1): how many planes this one tap caught (L1 should
            // drive it toward 1 — the spray firehose is gone), and the caught
            // plane's apparent angular size (L3 — catches should trend bigger /
            // closer). Together they watch the fix without a new dashboard.
            "multi_n": .int(multiN),
        ]
        // Which catch this is (`Catch.serverUuid`, the backend's catch uuid
        // too). Joins `catch_card_turned` and `catch_uploaded` to this row.
        addNonBlank("catch_uuid", catchUuid, to: &props)
        if let c = visualFixConfidence { props["visual_fix_confidence"] = .double(Double(c)) }
        if let a = angularSizeArcmin { props["angular_size_arcmin"] = .double(a) }
        // L4 detector soft-gate verdict for this target; omitted when the
        // gate didn't run (a legacy zone cluster, no photo) so absent means
        // "not judged".
        if let v = detectorVerdict { props["detector_verdict"] = .string(v.rawValue) }
        // Whole-frame sky verdict at the exact catch moment. Unlike the
        // one-per-tap gate stream, this makes repeated strong indoor catches
        // directly queryable per caught row. Ambiguous results remain visible
        // in aggregate; only `notSky` enters the strict review queue.
        if let v = skyVerdict { props["sky_verdict"] = .string(v.rawValue) }
        // The tier's base value at catch time — the pre-bonus floor of what
        // this catch is worth (server-authoritative total on catch_uploaded).
        if let basePoints { props["base_points"] = .int(basePoints) }
        // Aircraft identity + as-observed route, same vocabulary as
        // catch_uploaded so the two events join cleanly in HogQL.
        addNonBlank("registration", registration, to: &props)
        addNonBlank("typecode", typecode, to: &props)
        addNonBlank("manufacturer", manufacturer, to: &props)
        addNonBlank("model", model, to: &props)
        addNonBlank("operator_name", operatorName, to: &props)
        addNonBlank("callsign", callsign, to: &props)
        addNonBlank("category", category, to: &props)
        addNonBlank("origin_icao", originIcao, to: &props)
        addNonBlank("dest_icao", destIcao, to: &props)
        // Catch-mode A/B (2026-09-02): which interaction produced this catch
        // — "frame" (frame-is-the-catch, PR #229) or "legacy" (the shipped
        // zones-and-pins model), so the two streams split in HogQL. Omitted
        // when the caller didn't say (older call sites / tests). Absent on
        // every build before the flag (2026-10-25) means the SHIPPED rule —
        // all pre-flag App Store traffic is legacy, never "frame".
        if let catchMode { props["catch_mode"] = .string(catchMode.rawValue) }
        // The server's notable-airframe category ("team", "government", ...)
        // when the caught plane carried the flag at the press. Absent for an
        // ordinary plane.
        addNonBlank("notable_kind", notableKind, to: &props)
        // How many starred (notable) planes were on screen at the press,
        // caught or not. With `notable_kind` this says whether a star in
        // view was the plane that got caught.
        if let notableInView { props["notable_in_view"] = .int(notableInView) }
        return props
    }

    /// Insert only when the value is non-nil and non-blank — a missing
    /// airframe field should be an absent key, never "" or null (matching
    /// `Catch.preferredAirframeField`'s blank-is-absent rule), so PostHog
    /// only sees keys we actually know.
    private static func addNonBlank(
        _ key: String, _ value: String?, to props: inout [String: AnalyticsValue]
    ) {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return }
        props[key] = .string(trimmed)
    }

    /// Properties for the activation milestone (`first_plane_catch`): the
    /// identity of the plane that converted this user, in the same vocabulary
    /// as catch_performed / catch_uploaded so the three join cleanly.
    ///
    /// Carries the full airframe identity (2026-08-31) — tail number, typecode,
    /// manufacturer, model, operator, ADS-B category, callsign — so "what kind
    /// of catch converts a user" is answerable from this event alone instead of
    /// requiring a join back to `catch_uploaded`.
    ///
    /// Deliberately carries NO duplicate flag. The audit list asked for
    /// `duplicate: false` on the reasoning that a first catch cannot be a
    /// duplicate — which is exactly why it is useless: a property that is
    /// `false` on every event that will ever be emitted carries no
    /// information, and it would have introduced a THIRD spelling of a
    /// concept that already has two (see the naming note on
    /// `duplicateProperties`). Absence says the same thing for free.
    ///
    /// NOT here, because they do not exist yet at this instant — `fireFirstCatch`
    /// runs on the catch tap, before the upload round-trip:
    ///   - `points` / `first_of_type` — decided by the server at upload.
    ///   - `place_name` — the reverse-geocode is async and lands post-save.
    ///   - `guess_kind` / `guess_correct` — the guess round runs at the reveal.
    /// Sending them here would mean sending zeros and blanks, which reads as
    /// "a 0-point catch in nowhere" rather than "not known yet". They live on
    /// this same catch's `catch_uploaded`, joinable on `icao24` + person.
    ///
    /// Nil/blank fields are OMITTED, matching `uploadedProperties`.
    static func firstCatchProperties(
        icao24: String,
        rarity: String,
        aircraftType: String,
        slantKm: Double,
        registration: String? = nil,
        typecode: String? = nil,
        manufacturer: String? = nil,
        model: String? = nil,
        operatorName: String? = nil,
        category: String? = nil,
        callsign: String? = nil
    ) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = [
            "icao24": .string(icao24),
            "rarity": .string(rarity),
            "aircraft_type": .string(aircraftType),
            "slant_km": .double(slantKm),
        ]
        addNonBlank("registration", registration, to: &props)
        addNonBlank("typecode", typecode, to: &props)
        addNonBlank("manufacturer", manufacturer, to: &props)
        addNonBlank("model", model, to: &props)
        addNonBlank("operator_name", operatorName, to: &props)
        addNonBlank("category", category, to: &props)
        addNonBlank("callsign", callsign, to: &props)
        return props
    }

    /// Properties for a grounded-plane tap (`grounded_catch_attempt`):
    /// icao24 only — no location, no airframe fields; the plane was never
    /// caught, so there is nothing else honest to attach.
    static func groundedAttemptProperties(icao24: String) -> [String: AnalyticsValue] {
        ["icao24": .string(icao24)]
    }

    /// Fired once per grounded-plane tap, alongside the parked-plane toast.
    static func fireGroundedAttempt(icao24: String) {
        Analytics.capture(groundedAttemptEvent, groundedAttemptProperties(icao24: icao24))
    }

    /// Properties for a duplicate-catch tap — the target is already in the
    /// Hangar, so no `Catch` row exists to read rarity/type from. We still
    /// record the attempt (it IS a capture attempt — part of the funnel
    /// denominator) flagged as a duplicate.
    ///
    /// NAMING TRAP, do not "fix" by renaming (2026-08-31). Two different
    /// concepts sit behind two near-identical property names:
    ///   - `is_duplicate` on **catch_performed** — the LOCAL verdict: this
    ///     airframe is already in this device's Hangar under the narrowed
    ///     duplicate rule. ~34% of taps (1788 true / 3479 false over 90 d).
    ///   - `duplicate` on **catch_uploaded** — the SERVER's verdict on the
    ///     upload. ~1.8% (59 true / 3288 false over the same window).
    /// They are an 18x rate apart and answer different questions, so a query
    /// that treats them as one property will be badly wrong. Renaming either
    /// would split its own history across two keys and break shipped builds
    /// that keep sending the old name for months — the same reason
    /// `manufacturer` was kept over `make`. Document, don't rename.
    static func duplicateProperties(icao24: String) -> [String: AnalyticsValue] {
        [
            "icao24": .string(icao24),
            "is_duplicate": .bool(true),
        ]
    }

    /// Properties for a server-confirmed catch upload (`catch_uploaded`).
    ///
    /// Carries the aircraft IDENTITY captured on the `Catch` so PostHog can
    /// answer "which specific plane was caught" — tail number, typecode,
    /// manufacturer, model, operator, derived type, ADS-B emitter category,
    /// and callsign. `rarity`/`points`/`duplicate` come from the authoritative
    /// server response (rarity falls back to the local resolved value when the
    /// server omits it), and `first_of_type`/`guess_kind`/`guess_correct`
    /// unpack the bonuses inside that points total. These are airframe
    /// attributes, NOT user PII — the only location is the coarse
    /// reverse-geocoded `place_name` (no coordinates).
    ///
    /// Nil/blank string fields are OMITTED (matching `deletedProperties` and
    /// `Catch.preferredAirframeField`'s blank-is-absent rule) — never sent as
    /// null or a placeholder, so PostHog only sees keys we actually know.
    ///
    /// The manufacturer key is `manufacturer`, NOT `make` (settled 2026-08-31;
    /// don't re-propose the rename). `make` is the shorter aviation-convention
    /// spelling, but renaming the property would: split every historical
    /// `catch_uploaded` across two keys with no backfill; break shipped builds,
    /// which keep sending `manufacturer` from users' phones for months (the
    /// API-changes-are-additive rule in CLAUDE.md applies to analytics keys
    /// too); and buy nothing a dashboard rename can't. If a doc or dashboard
    /// says `make`, fix the doc — the event is the source of truth.
    static func uploadedProperties(
        icao24: String,
        rarity: String,
        points: Int,
        duplicate: Bool,
        registration: String?,
        typecode: String?,
        manufacturer: String?,
        model: String?,
        operatorName: String?,
        aircraftType: String?,
        category: String?,
        callsign: String?,
        placeName: String?,
        firstOfType: Bool? = nil,
        guessKind: String? = nil,
        guessCorrect: Bool? = nil,
        guessLocalCorrect: Bool? = nil,
        catchUuid: String? = nil,
        notableKind: String? = nil,
        notableName: String? = nil,
        notableClaimed: Bool = false,
        notableConfirmed: Bool? = nil,
        originIcao: String? = nil,
        destIcao: String? = nil
    ) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = [
            "icao24": .string(icao24),
            "rarity": .string(rarity),
            "points": .int(points),
            "duplicate": .bool(duplicate),
        ]
        // Notable planes: the category the server stored, whether the app
        // claimed the catch as notable, and the server's answer to that
        // claim (absent on a server that predates the feature). Keys are
        // absent on an ordinary catch.
        // The flight's route, so one event answers "which flight was it".
        addNonBlank("origin_icao", originIcao, to: &props)
        addNonBlank("dest_icao", destIcao, to: &props)
        addNonBlank("notable_kind", notableKind, to: &props)
        // Who or what the plane is ("Kylie Jenner", "United States Coast
        // Guard"), when the server names it. The Notable planes dashboard
        // reads this for its "notable_for" column.
        addNonBlank("notable_name", notableName, to: &props)
        if notableClaimed { props["notable_claimed"] = .bool(true) }
        if let notableConfirmed, notableClaimed {
            props["notable_confirmed"] = .bool(notableConfirmed)
        }
        addNonBlank("registration", registration, to: &props)
        addNonBlank("typecode", typecode, to: &props)
        addNonBlank("manufacturer", manufacturer, to: &props)
        addNonBlank("model", model, to: &props)
        addNonBlank("operator_name", operatorName, to: &props)
        addNonBlank("aircraft_type", aircraftType, to: &props)
        addNonBlank("category", category, to: &props)
        addNonBlank("callsign", callsign, to: &props)
        addNonBlank("place_name", placeName, to: &props)
        addNonBlank("catch_uuid", catchUuid, to: &props)
        // Bonus outcomes behind the awarded `points` (2026-08-13): the
        // server's first-of-type verdict (+50% already inside points), and —
        // only when a guess round actually ran — its kind + verdict. All
        // omitted when unknown, so absent means "not applicable / old
        // backend", never false-by-default.
        if let firstOfType { props["first_of_type"] = .bool(firstOfType) }
        addNonBlank("guess_kind", guessKind, to: &props)
        if let guessCorrect { props["guess_correct"] = .bool(guessCorrect) }
        // The reveal's own verdict, and whether the server disagreed with it
        // (the app showed a bonus the server did not pay, or the reverse).
        if let guessLocalCorrect {
            props["guess_local_correct"] = .bool(guessLocalCorrect)
            if let guessCorrect {
                props["guess_verdict_mismatch"] = .bool(guessLocalCorrect != guessCorrect)
            }
        }
        return props
    }

    /// Where a `catch_deleted` came from. `suspectDiscard` is retained for
    /// historical analytics compatibility; current builds only emit explicit
    /// Hangar deletes.
    enum DeleteSource: String {
        /// Historical post-catch review discard; no longer emitted.
        case suspectDiscard = "suspect_discard"
        /// The user deleted a catch from the Hangar. Housekeeping, not a verdict
        /// on trustworthiness.
        case hangarDelete = "hangar_delete"
    }

    /// Properties for a delete. `count` is the number of `Catch` rows
    /// deleted (the one caller, `CatchDeletion`, passes 1). `rarity` is omitted when
    /// unknown rather than sent as a placeholder.
    ///
    /// `source` (2026-08-31) separates the two callers — see `DeleteSource`.
    /// Additive: events from builds already on users' phones simply have no
    /// `source`, so treat absent as "unknown", never as either value.
    static func deletedProperties(
        icao24: String,
        count: Int,
        rarity: String?,
        source: DeleteSource? = nil
    ) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = [
            "icao24": .string(icao24),
            "count": .int(count),
        ]
        if let rarity { props["rarity"] = .string(rarity) }
        if let source { props["source"] = .string(source.rawValue) }
        return props
    }

    /// Properties for the v1 whole-frame gate events (`catch_blocked_outdoors`,
    /// `indoor_hint_shown`): the verdict + raw scene signals, so the
    /// false-positive rate can be watched and the corpus re-scored.
    static func outdoorGateProperties(
        verdict: SkyVerdict,
        features: SkyFeatures?,
        gpsAccuracyMeters: Double?
    ) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = ["verdict": .string(verdict.rawValue)]
        if let f = features {
            props["edge_density"] = .double(f.edgeDensity)
            props["tile_variance"] = .double(f.tileVariance)
            props["warmth"] = .double(f.warmth)
            props["mean_luminance"] = .double(f.meanLuminance)
        } else {
            props["features_available"] = .bool(false)
        }
        if let g = gpsAccuracyMeters { props["gps_accuracy_m"] = .double(g) }
        return props
    }

    /// Properties for the angular-size-floor event (Lever 3, `catch_blocked_size`):
    /// the flagged target's apparent size + slant, so the floor can be tuned
    /// from real flags.
    static func sizeGateProperties(
        arcmin: Double, slantKm: Double, blockedCount: Int = 1
    ) -> [String: AnalyticsValue] {
        [
            "angular_size_arcmin": .double(arcmin),
            "slant_km": .double(slantKm),
            "blocked_count": .int(blockedCount),
            "floor_arcmin": .double(ObservedAircraft.catchSizeFloorArcminutes),
        ]
    }

    // MARK: - Bonus-round property builders (unit-tested)

    /// What the round was built on, for `guess_round_shown` / `_answered` /
    /// `_suppressed`: enough to measure how often the quiz's "correct answer"
    /// is wrong, cut by where the route came from and which server check
    /// passed it, and enough to check a single round by hand against a
    /// flight tracker (callsign + both endpoints + the asked one).
    struct GuessRouteContext: Equatable, Sendable {
        var check: RouteCheck? = nil
        /// "origin" / "destination": which end the question asked about.
        var askedEndpoint: String? = nil
        /// The ICAO ident the quiz treated as correct.
        var askedIcao: String? = nil
        var callsign: String? = nil
        var originIcao: String? = nil
        var destIcao: String? = nil

        init(check: RouteCheck? = nil, askedEndpoint: String? = nil, askedIcao: String? = nil,
             callsign: String? = nil, originIcao: String? = nil, destIcao: String? = nil) {
            self.check = check
            self.askedEndpoint = askedEndpoint
            self.askedIcao = askedIcao
            self.callsign = callsign
            self.originIcao = originIcao
            self.destIcao = destIcao
        }

        init(question: GuessRoundQuestion?, callsign: String?,
             originIcao: String?, destIcao: String?) {
            self.init(check: question?.routeCheck,
                      askedEndpoint: question?.route.endpoint.rawValue,
                      askedIcao: question?.correctValue,
                      callsign: callsign, originIcao: originIcao, destIcao: destIcao)
        }
    }

    /// The shared route-context properties. Everything is omit-when-absent,
    /// so a round on a server that predates the check reports only what it
    /// knows (and `route_confidence` is simply missing, not "unknown").
    static func guessRouteProperties(_ context: GuessRouteContext?) -> [String: AnalyticsValue] {
        guard let context else { return [:] }
        var props: [String: AnalyticsValue] = [:]
        addNonBlank("asked_endpoint", context.askedEndpoint, to: &props)
        addNonBlank("asked_icao", context.askedIcao, to: &props)
        addNonBlank("callsign", context.callsign, to: &props)
        addNonBlank("origin_icao", context.originIcao, to: &props)
        addNonBlank("dest_icao", context.destIcao, to: &props)
        if let check = context.check {
            props["route_source"] = .string(check.source.rawValue)
            addNonBlank("route_confidence", check.confidence, to: &props)
            addNonBlank("route_filing", check.filing, to: &props)
            addNonBlank("route_check", check.check, to: &props)
            if let v = check.trackErrDeg { props["route_track_err_deg"] = .double(v) }
            if let v = check.corridorKm { props["route_corridor_km"] = .double(v) }
            if let v = check.endKm { props["route_end_km"] = .double(v) }
        }
        return props
    }

    /// Properties for `guess_round_shown` — the round kind offered, plus the
    /// route context.
    static func guessRoundShownProperties(
        kind: GuessKind, route: GuessRouteContext? = nil
    ) -> [String: AnalyticsValue] {
        var props = guessRouteProperties(route)
        props["kind"] = .string(kind.rawValue)
        return props
    }

    /// Properties for `guess_round_answered` — the kind, the LOCAL verdict, and
    /// (when measured) how long the user took. `elapsedMs` is omitted when nil,
    /// matching the omit-blank convention elsewhere in this file.
    static func guessRoundAnsweredProperties(
        kind: GuessKind, correct: Bool, elapsedMs: Int? = nil,
        route: GuessRouteContext? = nil
    ) -> [String: AnalyticsValue] {
        var props = guessRouteProperties(route)
        props["kind"] = .string(kind.rawValue)
        props["correct"] = .bool(correct)
        if let elapsedMs { props["elapsed_ms"] = .int(elapsedMs) }
        return props
    }

    /// Properties for `guess_round_suppressed` — the route context of the
    /// round the confidence gate declined to offer.
    static func guessRoundSuppressedProperties(
        route: GuessRouteContext
    ) -> [String: AnalyticsValue] {
        var props = guessRouteProperties(route)
        props["kind"] = .string(GuessKind.route.rawValue)
        return props
    }

    /// Properties for `guess_round_skipped` — the kind the user opted out of.
    static func guessRoundSkippedProperties(
        kind: GuessKind, elapsedMs: Int? = nil
    ) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = ["kind": .string(kind.rawValue)]
        if let elapsedMs { props["elapsed_ms"] = .int(elapsedMs) }
        return props
    }

    // MARK: - Fire wrappers (read MainActor-isolated `Catch`, then capture)

    static func labelTapProperties(
        outcome: LabelTapOutcome, icao24: String, pressSizeBefore: Int
    ) -> [String: AnalyticsValue] {
        ["outcome": .string(outcome.name), "icao24": .string(icao24),
         "press_size_before": .int(pressSizeBefore)]
    }

    static func fireLabelTap(outcome: LabelTapOutcome, icao24: String, pressSizeBefore: Int) {
        Analytics.capture(labelTapEvent, labelTapProperties(
            outcome: outcome, icao24: icao24, pressSizeBefore: pressSizeBefore))
    }

    static func firePressWithSkips(skipped: Int, caught: Int) {
        Analytics.capture(pressWithSkipsEvent, [
            "skipped_count": .int(skipped), "caught_count": .int(caught),
        ])
    }

    @MainActor static func firePerformed(
        _ row: Catch,
        visualConfirmEnabled: Bool,
        visualFixConfidence: Float?,
        multiN: Int = 1,
        angularSizeArcmin: Double? = nil,
        detectorVerdict: DetectorGateVerdict? = nil,
        catchMode: CatchMode? = nil,
        skyVerdict: SkyVerdict? = nil,
        notableInView: Int? = nil
    ) {
        Analytics.capture(performedEvent, performedProperties(
            icao24: row.icao24,
            rarity: row.resolvedRarity.rawValue,
            aircraftType: row.resolvedType.rawValue,
            slantKm: row.slantDistanceMeters / 1000,
            visualConfirmEnabled: visualConfirmEnabled,
            visualFixConfidence: visualFixConfidence,
            multiN: multiN,
            angularSizeArcmin: angularSizeArcmin,
            detectorVerdict: detectorVerdict,
            skyVerdict: skyVerdict,
            basePoints: row.resolvedRarity.basePoints,
            registration: row.registration,
            typecode: row.typecode,
            manufacturer: row.manufacturer,
            model: row.model,
            operatorName: row.operatorName,
            callsign: row.callsign,
            category: row.category,
            originIcao: row.originIcao,
            destIcao: row.destIcao,
            catchMode: catchMode,
            // Minted by runCatch before the save.
            catchUuid: row.serverUuid,
            notableKind: row.claimsNotable ? row.notableInfo?.kind : nil,
            notableInView: notableInView
        ))
    }

    /// Per-stage catch-pipeline timings (capture-lag work, 2026-08-13):
    /// where the tap→reveal path actually spends its time in the field, so
    /// latency work is steered by measurements instead of estimates. One
    /// event per capture tap that ran the pipeline. `mode`: "shell" (early
    /// loading reveal), "settled" (single card built at pipeline end),
    /// "multi_shell" (a multi-catch presented at the tap, 2026-11-13),
    /// "multi" (a multi-catch built at pipeline end: every build before
    /// that, and the fallback since), or "none" (nothing presented). `snapMs`/`composeMs` are nil
    /// when that stage didn't run (no photo / multi-target snap skip);
    /// `snapPasses` is the detector model passes behind `snapMs`, summed
    /// over the press's targets (the passes are nearly all of the snap's cost);
    /// `presentMs` is tap→reveal-on-screen, `totalMs` tap→pipeline-done.
    @MainActor static func firePipelineTiming(
        mode: String,
        shutterMs: Int,
        snapMs: Int?,
        snapPasses: Int? = nil,
        composeMs: Int?,
        presentMs: Int,
        totalMs: Int,
        catchMode: CatchMode? = nil
    ) {
        var props: [String: AnalyticsValue] = [
            "mode": .string(mode),
            "shutter_ms": .int(shutterMs),
            "present_ms": .int(presentMs),
            "total_ms": .int(totalMs),
        ]
        if let snapMs { props["snap_ms"] = .int(snapMs) }
        if let snapPasses { props["snap_passes"] = .int(snapPasses) }
        if let composeMs { props["compose_ms"] = .int(composeMs) }
        // Catch-mode A/B (2026-09-02) — the D1·2 condition is "timing
        // unchanged vs. the shipped model", so the two must be separable.
        if let catchMode { props["catch_mode"] = .string(catchMode.rawValue) }
        Analytics.capture("catch_pipeline_timing", props)
    }

    /// Fire `first_plane_catch` once per install. The caller decides
    /// "the Hangar was empty before this tap"; the latch here makes the
    /// event idempotent across any double-fire path.
    @MainActor static func fireFirstCatch(_ row: Catch) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: firstCatchFiredKey) else { return }
        defaults.set(true, forKey: firstCatchFiredKey)
        Analytics.capture(firstCatchEvent, firstCatchProperties(
            icao24: row.icao24,
            rarity: row.resolvedRarity.rawValue,
            aircraftType: row.resolvedType.rawValue,
            slantKm: row.slantDistanceMeters / 1000,
            registration: row.registration,
            typecode: row.typecode,
            manufacturer: row.manufacturer,
            model: row.model,
            operatorName: row.operatorName,
            category: row.category,
            callsign: row.callsign
        ))
    }

    @MainActor static func fireDuplicate(icao24: String) {
        Analytics.capture(performedEvent, duplicateProperties(icao24: icao24))
    }

    /// Fire `catch_uploaded` after the backend accepts a catch. Reads the
    /// aircraft identity off the `Catch` (MainActor-isolated SwiftData row)
    /// and the rarity/points/duplicate off the server response. Rarity prefers
    /// the server value (authoritative re-tiering) and falls back to the
    /// locally resolved tier when the response omits it.
    @MainActor static func fireUploaded(_ row: Catch, response: UploadCatchResponse,
                                        notableClaimed: Bool = false) {
        Analytics.capture(uploadedEvent, uploadedProperties(
            icao24: row.icao24,
            rarity: response.rarity ?? row.resolvedRarity.rawValue,
            points: response.points,
            duplicate: response.duplicate,
            registration: row.registration,
            typecode: row.typecode,
            manufacturer: row.manufacturer,
            model: row.model,
            operatorName: row.operatorName,
            aircraftType: row.resolvedType.rawValue,
            category: row.category,
            callsign: row.callsign,
            placeName: row.placeName,
            firstOfType: response.firstOfType,
            guessKind: row.guessKind,
            // Guess verdict only when a round actually ran on this catch —
            // the backend echoes guessCorrect=false for guess-less catches,
            // which must NOT land as a recorded wrong answer. Server verdict
            // preferred; frozen local verdict as fallback (old backend).
            guessCorrect: row.guessKind != nil
                ? (response.guessCorrect ?? row.guessCorrect) : nil,
            // What the reveal showed, next to the server's verdict above, so
            // the disagreement rate is one PostHog breakdown away.
            guessLocalCorrect: row.guessKind != nil ? row.guessCorrect : nil,
            catchUuid: row.serverUuid,
            notableKind: response.notable.plane?.kind,
            notableName: response.notable.plane?.name,
            notableClaimed: notableClaimed,
            notableConfirmed: response.notable == .unknown ? nil : response.notable.plane != nil,
            originIcao: row.originIcao,
            destIcao: row.destIcao
        ))
    }

    @MainActor static func fireDeleted(icao24: String,
                                       count: Int,
                                       rarity: String?,
                                       source: DeleteSource? = nil) {
        Analytics.capture(deletedEvent, deletedProperties(
            icao24: icao24, count: count, rarity: rarity, source: source
        ))
    }

    /// Fired when the whole-frame check reads `.notSky` at catch time. This is
    /// a shadow integrity signal and never blocks or prompts.
    static func fireBlockedOutdoors(
        verdict: SkyVerdict, features: SkyFeatures?, gpsAccuracyMeters: Double?
    ) {
        Analytics.capture(blockedOutdoorsEvent, outdoorGateProperties(
            verdict: verdict, features: features, gpsAccuracyMeters: gpsAccuracyMeters
        ))
    }

    /// Fired when ambient labels become suppressed (whole-frame verdict has
    /// read `.notSky` for the sustained streak). Same payload shape as
    /// `catch_blocked_outdoors` so both surfaces analyze identically in
    /// HogQL (warmth/luminance banding, the night-false-positive audit).
    static func fireIndoorHintShown(features: SkyFeatures?, gpsAccuracyMeters: Double?) {
        Analytics.capture(indoorHintShownEvent, outdoorGateProperties(
            verdict: .notSky, features: features, gpsAccuracyMeters: gpsAccuracyMeters
        ))
    }

    /// Fired when ambient label suppression clears — how long it lasted. A
    /// burst of short enter/clear pairs is the flapping signature; a long
    /// interval over an active catching session is a label blackout.
    static func fireIndoorHintCleared(shownSeconds: Int) {
        Analytics.capture(indoorHintClearedEvent, [
            "shown_seconds": .int(shownSeconds),
        ])
    }

    /// Fired when the angular-size floor suspects a target (too small-and-
    /// distant to resolve). `blockedCount` ≥ 1 — on a multi-tap it's how many
    /// targets the floor flagged.
    static func fireBlockedSize(arcmin: Double, slantKm: Double, blockedCount: Int = 1) {
        Analytics.capture(blockedSizeEvent, sizeGateProperties(
            arcmin: arcmin, slantKm: slantKm, blockedCount: blockedCount
        ))
    }

    /// Fired when a center (non-tapped) catch is flagged uncertain-aim: the
    /// target's crosshair offset, apparent size, compass accuracy, and the
    /// computed confidence — so the floor can be tuned from real flags.
    static func fireUncertainAim(
        offsetDeg: Double, arcmin: Double, headingAccuracyDeg: Double, confidence: Double
    ) {
        Analytics.capture(uncertainAimEvent, [
            "offset_deg": .double(offsetDeg),
            "angular_size_arcmin": .double(arcmin),
            "heading_accuracy_deg": .double(headingAccuracyDeg),
            "confidence": .double(confidence),
        ])
    }

    /// Properties for the localized-sky-gate events (L2): the verdict + the
    /// patch features + whether it would block and whether enforcement is on,
    /// so the on-device texture threshold can be calibrated from real catches.
    static func localGateProperties(
        verdict: SkyVerdict, features: LocalSkyFeatures,
        wouldBlock: Bool, enforcing: Bool
    ) -> [String: AnalyticsValue] {
        [
            "verdict": .string(verdict.rawValue),
            "patch_texture": .double(features.patchTexture),
            "patch_warmth": .double(features.patchWarmth),
            "patch_lum": .double(features.patchLum),
            "sky_fraction": .double(features.skyFraction),
            "would_block": .bool(wouldBlock),
            "enforcing": .bool(enforcing),
        ]
    }

    /// Fired once per catch target with the L2 verdict — on every catch, in
    /// shadow and enforce mode. The calibration stream for the texture floor.
    static func fireLocalGate(
        verdict: SkyVerdict, features: LocalSkyFeatures,
        wouldBlock: Bool, enforcing: Bool
    ) {
        Analytics.capture(localGateEvent, localGateProperties(
            verdict: verdict, features: features, wouldBlock: wouldBlock, enforcing: enforcing
        ))
    }

    /// Properties for the detector-soft-gate events (L4): the verdict + the
    /// envelope signals + how the plane was (or wasn't) corroborated, so the
    /// footprint/luminance envelope can be calibrated from real catches
    /// before enforcement flips on.
    static func detectorGateProperties(
        verdict: DetectorGateVerdict,
        snapHit: Bool,
        liveFix: Bool,
        expectedFootprintPx: Double?,
        meanLuminance: Double?,
        enforcing: Bool,
        targets: Int = 1,
        snapConflict: Bool = false
    ) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = [
            "verdict": .string(verdict.rawValue),
            "snap_hit": .bool(snapHit),
            "live_fix": .bool(liveFix),
            "would_flag": .bool(verdict == .noDetection),
            "enforcing": .bool(enforcing),
            // How many planes the press targeted, and whether this plane's
            // detection was claimed by a nearer target. `targets` counts
            // Hangar duplicates too, unlike `multi_n` on `catch_performed`,
            // which counts new catches only. Both are absent on builds
            // before per-plane verdicts: read them as 1 / false, and filter
            // single catches with coalesce(targets, 1) = 1.
            "targets": .int(targets),
            "snap_conflict": .bool(snapConflict),
        ]
        if let f = expectedFootprintPx { props["expected_footprint_px"] = .double(f) }
        if let l = meanLuminance { props["mean_luminance"] = .double(l) }
        return props
    }

    /// Fired once per searched target with the L4 verdict, in shadow and
    /// enforce mode: every single catch, and each plane of a frame-mode
    /// multi-plane press. The calibration stream that gates flipping
    /// enforcement.
    static func fireDetectorGate(
        verdict: DetectorGateVerdict,
        snapHit: Bool,
        liveFix: Bool,
        expectedFootprintPx: Double?,
        meanLuminance: Double?,
        enforcing: Bool,
        targets: Int = 1,
        snapConflict: Bool = false
    ) {
        Analytics.capture(detectorGateEvent, detectorGateProperties(
            verdict: verdict, snapHit: snapHit, liveFix: liveFix,
            expectedFootprintPx: expectedFootprintPx,
            meanLuminance: meanLuminance, enforcing: enforcing,
            targets: targets, snapConflict: snapConflict
        ))
    }

    // MARK: - Bonus-round fire wrappers

    /// Fired when the reveal's in-card guess chips pop in (ContentView's `onGuessShown`).
    @MainActor static func fireGuessRoundShown(kind: GuessKind, route: GuessRouteContext? = nil) {
        Analytics.capture(guessRoundShownEvent, guessRoundShownProperties(kind: kind, route: route))
    }

    /// Fired when the confidence gate declines a round (see the event's doc).
    @MainActor static func fireGuessRoundSuppressed(route: GuessRouteContext) {
        Analytics.capture(guessRoundSuppressedEvent, guessRoundSuppressedProperties(route: route))
    }

    /// Fired when the user answers — carries the local verdict + elapsed ms.
    @MainActor static func fireGuessRoundAnswered(
        kind: GuessKind, correct: Bool, elapsedMs: Int? = nil,
        route: GuessRouteContext? = nil
    ) {
        Analytics.capture(guessRoundAnsweredEvent, guessRoundAnsweredProperties(
            kind: kind, correct: correct, elapsedMs: elapsedMs, route: route
        ))
    }

    /// Fired when the user SKIPs the round.
    @MainActor static func fireGuessRoundSkipped(kind: GuessKind, elapsedMs: Int? = nil) {
        Analytics.capture(guessRoundSkippedEvent, guessRoundSkippedProperties(
            kind: kind, elapsedMs: elapsedMs
        ))
    }

    // MARK: - Combined authenticity shadow signal

    /// Properties for the shadow event: the reason plus the
    /// target's size/distance context when the size floor supplied it.
    static func suspectProperties(
        icao24: String, reason: CatchSuspicion,
        arcmin: Double? = nil, slantKm: Double? = nil
    ) -> [String: AnalyticsValue] {
        var props: [String: AnalyticsValue] = [
            "icao24": .string(icao24),
            "reason": .string(reason.rawValue),
        ]
        if let a = arcmin { props["angular_size_arcmin"] = .double(a) }
        if let s = slantKm { props["slant_km"] = .double(s) }
        return props
    }

    /// Combined shadow signal, once per affected row at catch time. It does
    /// not persist a flag, alter upload, or prompt the user.
    static func fireSuspected(
        icao24: String, reason: CatchSuspicion,
        arcmin: Double? = nil, slantKm: Double? = nil
    ) {
        Analytics.capture(suspectedEvent, suspectProperties(
            icao24: icao24, reason: reason, arcmin: arcmin, slantKm: slantKm
        ))
    }

}

/// Why the authenticity gates produced a shadow signal. Raw values remain
/// compatible with legacy `Catch.suspectReason` rows and PostHog history.
nonisolated enum CatchSuspicion: String, Sendable, CaseIterable {
    case occluded            // L2: the patch under the bracket reads building/tree
    case noDetection = "no_detection"  // L4: camera should have seen it, didn't
    case tooFar = "too_far"  // L3: below the angular-size floor
    case uncertainAim = "uncertain_aim"  // center catch off-crosshair + small under a poor compass → maybe the wrong plane
    case indoor              // whole-frame SkyCheck: not pointed at open sky

    /// Precedence when several gates fire on one target — the most specific,
    /// most actionable reason wins the combined shadow event
    /// (occluded > noDetection > tooFar > uncertainAim > indoor).
    static func preferred(_ current: CatchSuspicion?, _ new: CatchSuspicion) -> CatchSuspicion {
        guard let current else { return new }
        return current.priority >= new.priority ? current : new
    }

    private var priority: Int {
        switch self {
        case .occluded: return 5
        case .noDetection: return 4
        case .tooFar: return 3
        case .uncertainAim: return 2
        case .indoor: return 1
        }
    }
}
