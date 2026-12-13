//
//  CatchTelemetryTests.swift
//  TailspotTests
//
//  Pins the catch-lifecycle event shapes (CatchTelemetry). The firing
//  itself is a thin pass-through to Analytics.capture (exercised by
//  AnalyticsTests); the *logic worth pinning* is which properties each
//  event carries — the contract the catch-confirmation-rate funnel
//  depends on.
//

import Foundation
import Testing
@testable import Tailspot

@Suite("CatchTelemetry properties")
struct CatchTelemetryTests {

    @Test func firstCatchCarriesPlaneIdentityInPerformedVocabulary() {
        let p = CatchTelemetry.firstCatchProperties(
            icao24: "a1b2c3", rarity: "epic", aircraftType: "mil", slantKm: 12.4
        )
        #expect(p["icao24"]?.jsonValue as? String == "a1b2c3")
        #expect(p["rarity"]?.jsonValue as? String == "epic")
        #expect(p["aircraft_type"]?.jsonValue as? String == "mil")
        #expect((p["slant_km"]?.jsonValue as? Double) == 12.4)
        // No duplicate flag: constant-false carries no information, and the
        // concept already has two spellings (is_duplicate / duplicate).
        #expect(p["duplicate"] == nil)
        #expect(p["is_duplicate"] == nil)
    }

    @Test func firstCatchCarriesFullAirframeIdentity() {
        // The activation milestone answers "what kind of catch converts a
        // user", so it carries the same identity vocabulary as catch_uploaded.
        let p = CatchTelemetry.firstCatchProperties(
            icao24: "a1b2c3", rarity: "epic", aircraftType: "mil", slantKm: 12.4,
            registration: "N12345", typecode: "B738", manufacturer: "Boeing",
            model: "737-800", operatorName: "United", category: "A3",
            callsign: "UAL123"
        )
        #expect(p["registration"]?.jsonValue as? String == "N12345")
        #expect(p["typecode"]?.jsonValue as? String == "B738")
        #expect(p["manufacturer"]?.jsonValue as? String == "Boeing")
        #expect(p["model"]?.jsonValue as? String == "737-800")
        #expect(p["operator_name"]?.jsonValue as? String == "United")
        #expect(p["category"]?.jsonValue as? String == "A3")
        #expect(p["callsign"]?.jsonValue as? String == "UAL123")
    }

    @Test func firstCatchOmitsBlankAirframeFields() {
        // Blank-is-absent, matching uploadedProperties: PostHog should only
        // ever see keys we actually know, never a placeholder.
        let p = CatchTelemetry.firstCatchProperties(
            icao24: "a1b2c3", rarity: "common", aircraftType: "narrow", slantKm: 3.0,
            registration: nil, typecode: "  ", manufacturer: "", model: nil,
            operatorName: nil, category: nil, callsign: nil
        )
        for key in ["registration", "typecode", "manufacturer", "model",
                    "operator_name", "category", "callsign"] {
            #expect(p[key] == nil, "\(key) should be omitted when blank")
        }
        // The always-known core survives.
        #expect(p["icao24"]?.jsonValue as? String == "a1b2c3")
    }

    @Test func deleteRecordsItsSource() {
        // The two delete paths mean opposite things for the north-star, so
        // they have to be tellable apart in the data.
        let discard = CatchTelemetry.deletedProperties(
            icao24: "a1b2c3", count: 1, rarity: "rare", source: .suspectDiscard
        )
        #expect(discard["source"]?.jsonValue as? String == "suspect_discard")

        let hangar = CatchTelemetry.deletedProperties(
            icao24: "a1b2c3", count: 3, rarity: "common", source: .hangarDelete
        )
        #expect(hangar["source"]?.jsonValue as? String == "hangar_delete")
        #expect(hangar["count"]?.jsonValue as? Int == 3)
    }

    @Test func deleteOmitsSourceWhenUnknown() {
        // Additive property: events from builds already on phones carry no
        // source, so absent must stay absent rather than defaulting to either
        // value - a default would silently mislabel historical deletes.
        let p = CatchTelemetry.deletedProperties(
            icao24: "a1b2c3", count: 1, rarity: nil
        )
        #expect(p["source"] == nil)
        #expect(p["rarity"] == nil)
    }

    @Test func firstCatchOmitsPropertiesNotKnownUntilUpload() {
        // points / place_name / first_of_type / guess_* are decided at upload
        // or reveal, AFTER this event fires. Sending zeros and blanks would
        // read as "a 0-point catch in nowhere" instead of "not known yet".
        let p = CatchTelemetry.firstCatchProperties(
            icao24: "a1b2c3", rarity: "epic", aircraftType: "mil", slantKm: 12.4,
            registration: "N12345", typecode: "B738", manufacturer: "Boeing",
            model: "737-800", operatorName: "United", category: "A3",
            callsign: "UAL123"
        )
        for key in ["points", "place_name", "first_of_type",
                    "guess_kind", "guess_correct", "duplicate"] {
            #expect(p[key] == nil, "\(key) is not honestly known at catch time")
        }
    }

    @Test func performedCarriesRarityTypeSlantAndNotDuplicate() {
        let p = CatchTelemetry.performedProperties(
            icao24: "ac5c1f", rarity: "rare", aircraftType: "wide", slantKm: 7.5,
            visualConfirmEnabled: false, visualFixConfidence: nil
        )
        #expect(p["icao24"]?.jsonValue as? String == "ac5c1f")
        #expect(p["rarity"]?.jsonValue as? String == "rare")
        #expect(p["aircraft_type"]?.jsonValue as? String == "wide")
        #expect((p["slant_km"]?.jsonValue as? Double) == 7.5)
        #expect(p["is_duplicate"]?.jsonValue as? Bool == false)
        // Visual confirmation off + no fix → flags present, confidence absent.
        #expect(p["visual_confirm_enabled"]?.jsonValue as? Bool == false)
        #expect(p["visual_fix_active"]?.jsonValue as? Bool == false)
        #expect(p["visual_fix_confidence"] == nil)
    }

    @Test func performedAndUploadedCarryTheCatchUuid() {
        // The join key the catch log uses to tell whether a card was turned.
        let uuid = "C0FFEE00-0000-0000-0000-000000000001"
        let performed = CatchTelemetry.performedProperties(
            icao24: "ac5c1f", rarity: "rare", aircraftType: "wide", slantKm: 7.5,
            visualConfirmEnabled: false, visualFixConfidence: nil, catchUuid: uuid
        )
        #expect(performed["catch_uuid"]?.jsonValue as? String == uuid)
        let uploaded = CatchTelemetry.uploadedProperties(
            icao24: "ac5c1f", rarity: "rare", points: 10, duplicate: false,
            registration: nil, typecode: nil, manufacturer: nil, model: nil,
            operatorName: nil, aircraftType: nil, category: nil, callsign: nil,
            placeName: nil, catchUuid: uuid
        )
        #expect(uploaded["catch_uuid"]?.jsonValue as? String == uuid)
        let none = CatchTelemetry.performedProperties(
            icao24: "ac5c1f", rarity: "rare", aircraftType: "wide", slantKm: 7.5,
            visualConfirmEnabled: false, visualFixConfidence: nil
        )
        #expect(none["catch_uuid"] == nil)
    }

    @Test func performedCarriesIdentityRouteAndBasePoints() {
        // The 2026-08-13 enrichment: WHAT was caught rides the north-star
        // event itself, in the same vocabulary as catch_uploaded.
        let p = CatchTelemetry.performedProperties(
            icao24: "ac5c1f", rarity: "epic", aircraftType: "wide", slantKm: 7.5,
            visualConfirmEnabled: false, visualFixConfidence: nil,
            basePoints: 100,
            registration: "N628TS",
            typecode: "B77W",
            manufacturer: "Boeing",
            model: "777-300ER",
            operatorName: "United Airlines",
            callsign: "UAL1",
            category: "A5",
            originIcao: "KSFO",
            destIcao: "RJAA"
        )
        #expect(p["base_points"]?.jsonValue as? Int == 100)
        #expect(p["registration"]?.jsonValue as? String == "N628TS")
        #expect(p["typecode"]?.jsonValue as? String == "B77W")
        #expect(p["manufacturer"]?.jsonValue as? String == "Boeing")
        #expect(p["model"]?.jsonValue as? String == "777-300ER")
        #expect(p["operator_name"]?.jsonValue as? String == "United Airlines")
        #expect(p["callsign"]?.jsonValue as? String == "UAL1")
        #expect(p["category"]?.jsonValue as? String == "A5")
        #expect(p["origin_icao"]?.jsonValue as? String == "KSFO")
        #expect(p["dest_icao"]?.jsonValue as? String == "RJAA")
    }

    @Test func performedOmitsUnknownIdentityAndRoute() {
        // Nil/blank identity → absent keys (the omit-blank rule), and no
        // base_points key when the builder isn't given one.
        let p = CatchTelemetry.performedProperties(
            icao24: "ac5c1f", rarity: "rare", aircraftType: "wide", slantKm: 7.5,
            visualConfirmEnabled: false, visualFixConfidence: nil,
            registration: nil, typecode: "  ", operatorName: ""
        )
        #expect(p["base_points"] == nil)
        #expect(p["registration"] == nil)
        #expect(p["typecode"] == nil)
        #expect(p["operator_name"] == nil)
        #expect(p["origin_icao"] == nil)
        #expect(p["dest_icao"] == nil)
    }

    @Test func performedCarriesVisualFixWhenLockedOn() {
        let p = CatchTelemetry.performedProperties(
            icao24: "ac5c1f", rarity: "rare", aircraftType: "wide", slantKm: 7.5,
            visualConfirmEnabled: true, visualFixConfidence: 0.5
        )
        #expect(p["visual_confirm_enabled"]?.jsonValue as? Bool == true)
        #expect(p["visual_fix_active"]?.jsonValue as? Bool == true)
        #expect((p["visual_fix_confidence"]?.jsonValue as? Double) == 0.5)
    }

    @Test func duplicateFlagsDuplicateAndOmitsAirframeProps() {
        let p = CatchTelemetry.duplicateProperties(icao24: "ac5c1f")
        #expect(p["icao24"]?.jsonValue as? String == "ac5c1f")
        #expect(p["is_duplicate"]?.jsonValue as? Bool == true)
        // No Catch row exists for a duplicate — these must be absent.
        #expect(p["rarity"] == nil)
        #expect(p["aircraft_type"] == nil)
        #expect(p["slant_km"] == nil)
    }

    // MARK: - catch_uploaded (aircraft identity)

    @Test func uploadedCarriesFullAircraftIdentity() {
        let p = CatchTelemetry.uploadedProperties(
            icao24: "ac5c1f",
            rarity: "epic",
            points: 250,
            duplicate: false,
            registration: "N628TS",
            typecode: "B77W",
            manufacturer: "Boeing",
            model: "777-300ER",
            operatorName: "United Airlines",
            aircraftType: "wide",
            category: "A5",
            callsign: "UAL1",
            placeName: "Berkeley, CA"
        )
        // Server-authoritative fields.
        #expect(p["icao24"]?.jsonValue as? String == "ac5c1f")
        #expect(p["rarity"]?.jsonValue as? String == "epic")
        #expect(p["points"]?.jsonValue as? Int == 250)
        #expect(p["duplicate"]?.jsonValue as? Bool == false)
        // Aircraft identity off the Catch.
        #expect(p["registration"]?.jsonValue as? String == "N628TS")
        #expect(p["typecode"]?.jsonValue as? String == "B77W")
        #expect(p["manufacturer"]?.jsonValue as? String == "Boeing")
        #expect(p["model"]?.jsonValue as? String == "777-300ER")
        #expect(p["operator_name"]?.jsonValue as? String == "United Airlines")
        #expect(p["aircraft_type"]?.jsonValue as? String == "wide")
        #expect(p["category"]?.jsonValue as? String == "A5")
        #expect(p["callsign"]?.jsonValue as? String == "UAL1")
        #expect(p["place_name"]?.jsonValue as? String == "Berkeley, CA")
    }

    @Test func uploadedOmitsNilAndBlankAirframeFields() {
        let p = CatchTelemetry.uploadedProperties(
            icao24: "abc123",
            rarity: "common",
            points: 10,
            duplicate: true,
            registration: nil,
            typecode: nil,
            manufacturer: nil,
            model: nil,
            operatorName: "",          // blank → treated as absent
            aircraftType: "narrow",
            category: nil,
            callsign: "   ",           // whitespace-only → treated as absent
            placeName: nil
        )
        // Required keys always present.
        #expect(p["icao24"]?.jsonValue as? String == "abc123")
        #expect(p["rarity"]?.jsonValue as? String == "common")
        #expect(p["points"]?.jsonValue as? Int == 10)
        #expect(p["duplicate"]?.jsonValue as? Bool == true)
        #expect(p["aircraft_type"]?.jsonValue as? String == "narrow")
        // Nil/blank fields are OMITTED, never sent as "" or null.
        #expect(p["registration"] == nil)
        #expect(p["typecode"] == nil)
        #expect(p["manufacturer"] == nil)
        #expect(p["model"] == nil)
        #expect(p["operator_name"] == nil)
        #expect(p["category"] == nil)
        #expect(p["callsign"] == nil)
        #expect(p["place_name"] == nil)
    }

    @Test func uploadedTrimsWhitespaceFromValues() {
        let p = CatchTelemetry.uploadedProperties(
            icao24: "abc123", rarity: "rare", points: 50, duplicate: false,
            registration: "  N123AB  ", typecode: nil, manufacturer: nil,
            model: nil, operatorName: nil, aircraftType: "wide",
            category: nil, callsign: " SWA42 ", placeName: nil
        )
        #expect(p["registration"]?.jsonValue as? String == "N123AB")
        #expect(p["callsign"]?.jsonValue as? String == "SWA42")
    }

    @Test func uploadedCarriesBonusOutcomesWhenKnown() {
        let p = CatchTelemetry.uploadedProperties(
            icao24: "ac5c1f", rarity: "rare", points: 88, duplicate: false,
            registration: nil, typecode: nil, manufacturer: nil, model: nil,
            operatorName: nil, aircraftType: "narrow", category: nil,
            callsign: nil, placeName: nil,
            firstOfType: true, guessKind: "route", guessCorrect: true
        )
        #expect(p["first_of_type"]?.jsonValue as? Bool == true)
        #expect(p["guess_kind"]?.jsonValue as? String == "route")
        #expect(p["guess_correct"]?.jsonValue as? Bool == true)
    }

    @Test func uploadedOmitsBonusOutcomesWhenAbsent() {
        // nil bonus fields (old backend / no guess round) → absent keys,
        // never a false-by-default — the shape every pre-existing caller
        // (and the guess-less catch path) produces.
        let p = CatchTelemetry.uploadedProperties(
            icao24: "ac5c1f", rarity: "rare", points: 50, duplicate: false,
            registration: nil, typecode: nil, manufacturer: nil, model: nil,
            operatorName: nil, aircraftType: "narrow", category: nil,
            callsign: nil, placeName: nil
        )
        #expect(p["first_of_type"] == nil)
        #expect(p["guess_kind"] == nil)
        #expect(p["guess_correct"] == nil)
    }

    @Test func uploadedCarriesNotableNameOnlyWhenPresent() {
        func props(_ name: String?) -> [String: AnalyticsValue] {
            CatchTelemetry.uploadedProperties(
                icao24: "ab0a46", rarity: "rare", points: 75, duplicate: false,
                registration: nil, typecode: nil, manufacturer: nil, model: nil,
                operatorName: nil, aircraftType: "bizjet", category: nil,
                callsign: nil, placeName: nil,
                notableKind: "celebrity", notableName: name, notableClaimed: true
            )
        }
        #expect(props("Golden State Warriors")["notable_name"]?.jsonValue as? String
                == "Golden State Warriors")
        // A notable plane the server does not name sends no key.
        #expect(props(nil)["notable_name"] == nil)
        #expect(props("  ")["notable_name"] == nil)
    }

    @Test func uploadedEventNameIsStable() {
        #expect(CatchTelemetry.uploadedEvent == "catch_uploaded")
    }

    @Test func deletedCarriesCountAndRarity() {
        let p = CatchTelemetry.deletedProperties(icao24: "ac5c1f", count: 3, rarity: "epic")
        #expect(p["icao24"]?.jsonValue as? String == "ac5c1f")
        #expect(p["count"]?.jsonValue as? Int == 3)
        #expect(p["rarity"]?.jsonValue as? String == "epic")
    }

    @Test func deletedOmitsRarityWhenUnknown() {
        let p = CatchTelemetry.deletedProperties(icao24: "ac5c1f", count: 1, rarity: nil)
        #expect(p["count"]?.jsonValue as? Int == 1)
        #expect(p["rarity"] == nil)
    }

    @Test func eventNamesAreStable() {
        #expect(CatchTelemetry.performedEvent == "catch_performed")
        #expect(CatchTelemetry.deletedEvent == "catch_deleted")
    }

    // MARK: - Authenticity gate telemetry (U5)

    @Test func outdoorGatePropertiesCarryVerdictAndSignals() {
        let f = SkyFeatures(edgeDensity: 0.2, tileVariance: 0.1, warmth: 0.3, meanLuminance: 0.5)
        let p = CatchTelemetry.outdoorGateProperties(
            verdict: .notSky, features: f, gpsAccuracyMeters: 12)
        #expect(p["verdict"]?.jsonValue as? String == "notSky")
        #expect((p["edge_density"]?.jsonValue as? Double) == 0.2)
        #expect((p["tile_variance"]?.jsonValue as? Double) == 0.1)
        #expect((p["gps_accuracy_m"]?.jsonValue as? Double) == 12)
    }

    @Test func outdoorGatePropertiesHandleMissingFeaturesAndGps() {
        let p = CatchTelemetry.outdoorGateProperties(
            verdict: .uncertain, features: nil, gpsAccuracyMeters: nil)
        #expect(p["verdict"]?.jsonValue as? String == "uncertain")
        #expect(p["features_available"]?.jsonValue as? Bool == false)
        #expect(p["gps_accuracy_m"] == nil)
    }

    @Test func gateEventNamesAreStable() {
        #expect(CatchTelemetry.blockedOutdoorsEvent == "catch_blocked_outdoors")
        #expect(CatchTelemetry.indoorHintShownEvent == "indoor_hint_shown")
        #expect(CatchTelemetry.indoorHintClearedEvent == "indoor_hint_cleared")
    }

    @Test func labelSuppressionSharesTheOutdoorGatePayload() {
        // The hint's shown event reuses outdoorGateProperties verbatim
        // (the historically named helper passes verdict .notSky), so both streams
        // stay join-compatible in HogQL: same keys, same value shapes.
        let f = SkyFeatures(edgeDensity: 0.09, tileVariance: 0.03, warmth: 0.19, meanLuminance: 0.13)
        let p = CatchTelemetry.outdoorGateProperties(
            verdict: .notSky, features: f, gpsAccuracyMeters: 14)
        #expect(p["verdict"]?.jsonValue as? String == "notSky")
        #expect((p["warmth"]?.jsonValue as? Double) == 0.19)
        #expect((p["mean_luminance"]?.jsonValue as? Double) == 0.13)
        #expect((p["gps_accuracy_m"]?.jsonValue as? Double) == 14)
    }

    // MARK: - Anti-cheat telemetry (PR1: aim + size floor)

    @Test func performedDefaultsToMultiNOneAndOmitsAngularSize() {
        // Existing callers (and duplicates) get multi_n=1 and no size key.
        let p = CatchTelemetry.performedProperties(
            icao24: "ac5c1f", rarity: "rare", aircraftType: "wide", slantKm: 7.5,
            visualConfirmEnabled: false, visualFixConfidence: nil
        )
        #expect(p["multi_n"]?.jsonValue as? Int == 1)
        #expect(p["angular_size_arcmin"] == nil)
    }

    @Test func performedCarriesMultiNAndAngularSizeWhenProvided() {
        let p = CatchTelemetry.performedProperties(
            icao24: "ac5c1f", rarity: "rare", aircraftType: "wide", slantKm: 7.5,
            visualConfirmEnabled: false, visualFixConfidence: nil,
            multiN: 3, angularSizeArcmin: 8.4
        )
        #expect(p["multi_n"]?.jsonValue as? Int == 3)
        #expect((p["angular_size_arcmin"]?.jsonValue as? Double) == 8.4)
    }

    @Test func sizeGatePropertiesCarrySizeSlantAndFloor() {
        let p = CatchTelemetry.sizeGateProperties(arcmin: 1.9, slantKm: 28.7, blockedCount: 2)
        #expect((p["angular_size_arcmin"]?.jsonValue as? Double) == 1.9)
        #expect((p["slant_km"]?.jsonValue as? Double) == 28.7)
        #expect(p["blocked_count"]?.jsonValue as? Int == 2)
        #expect((p["floor_arcmin"]?.jsonValue as? Double) == ObservedAircraft.catchSizeFloorArcminutes)
    }

    @Test func sizeEventNamesAreStable() {
        #expect(CatchTelemetry.blockedSizeEvent == "catch_blocked_size")
    }

    // MARK: - Localized sky gate (L2)

    @Test func localGatePropertiesCarryVerdictFeaturesAndMode() {
        let f = LocalSkyFeatures(patchTexture: 0.05, patchWarmth: 0.12,
                                 patchLum: 0.4, skyFraction: 0.3)
        let p = CatchTelemetry.localGateProperties(
            verdict: .notSky, features: f, wouldBlock: true, enforcing: false)
        #expect(p["verdict"]?.jsonValue as? String == "notSky")
        #expect((p["patch_texture"]?.jsonValue as? Double) == 0.05)
        #expect((p["patch_warmth"]?.jsonValue as? Double) == 0.12)
        #expect((p["sky_fraction"]?.jsonValue as? Double) == 0.3)
        #expect(p["would_block"]?.jsonValue as? Bool == true)
        #expect(p["enforcing"]?.jsonValue as? Bool == false)
    }

    @Test func localGateEventNamesAreStable() {
        #expect(CatchTelemetry.localGateEvent == "catch_local_gate")
    }

    // MARK: - Authenticity shadow telemetry

    @Test func suspectEventNamesAreStable() {
        #expect(CatchTelemetry.suspectedEvent == "catch_suspected")
        #expect(CatchTelemetry.suspectKeptEvent == "catch_suspect_kept")
        #expect(CatchTelemetry.suspectDiscardedEvent == "catch_suspect_discarded")
    }

    @Test func suspectPropertiesCarryReasonAndContext() {
        let p = CatchTelemetry.suspectProperties(
            icao24: "84b0a5", reason: .tooFar, arcmin: 2.0, slantKm: 62.6)
        #expect(p["icao24"]?.jsonValue as? String == "84b0a5")
        #expect(p["reason"]?.jsonValue as? String == "too_far")
        #expect((p["angular_size_arcmin"]?.jsonValue as? Double) == 2.0)
        #expect((p["slant_km"]?.jsonValue as? Double) == 62.6)
    }

    @Test func suspectPropertiesOmitAbsentContext() {
        let p = CatchTelemetry.suspectProperties(icao24: "84b0a5", reason: .occluded)
        #expect(p["reason"]?.jsonValue as? String == "occluded")
        #expect(p["angular_size_arcmin"] == nil)
        #expect(p["slant_km"] == nil)
    }

    @Test func suspicionRawValuesArePersistedStrings() {
        // Raw values remain compatible with legacy Catch.suspectReason rows
        // and the PostHog reason property.
        #expect(CatchSuspicion.occluded.rawValue == "occluded")
        #expect(CatchSuspicion.noDetection.rawValue == "no_detection")
        #expect(CatchSuspicion.tooFar.rawValue == "too_far")
        #expect(CatchSuspicion.indoor.rawValue == "indoor")
    }

    @Test func suspicionPrecedencePrefersTheMostActionableReason() {
        // occluded > noDetection > tooFar > indoor; nil yields the new reason.
        #expect(CatchSuspicion.preferred(nil, .indoor) == .indoor)
        #expect(CatchSuspicion.preferred(.indoor, .tooFar) == .tooFar)
        #expect(CatchSuspicion.preferred(.tooFar, .occluded) == .occluded)
        #expect(CatchSuspicion.preferred(.occluded, .indoor) == .occluded)
        #expect(CatchSuspicion.preferred(.tooFar, .indoor) == .tooFar)
        #expect(CatchSuspicion.preferred(.tooFar, .noDetection) == .noDetection)
        #expect(CatchSuspicion.preferred(.noDetection, .occluded) == .occluded)
        #expect(CatchSuspicion.preferred(.noDetection, .indoor) == .noDetection)
    }

    // MARK: - Bonus round (game-layer PR3)

    @Test func guessRoundShownCarriesKind() {
        let p = CatchTelemetry.guessRoundShownProperties(kind: .route)
        #expect(p["kind"]?.jsonValue as? String == "route")
    }

    @Test func guessRoundAnsweredCarriesKindCorrectAndElapsed() {
        let p = CatchTelemetry.guessRoundAnsweredProperties(
            kind: .route, correct: true, elapsedMs: 1234)
        #expect(p["kind"]?.jsonValue as? String == "route")
        #expect(p["correct"]?.jsonValue as? Bool == true)
        #expect(p["elapsed_ms"]?.jsonValue as? Int == 1234)
    }

    @Test func guessRoundAnsweredOmitsElapsedWhenAbsent() {
        // A miss with no timing → correct=false, elapsed_ms absent (not 0/null).
        let p = CatchTelemetry.guessRoundAnsweredProperties(kind: .route, correct: false)
        #expect(p["kind"]?.jsonValue as? String == "route")
        #expect(p["correct"]?.jsonValue as? Bool == false)
        #expect(p["elapsed_ms"] == nil)
    }

    @Test func guessRoundSkippedCarriesKindAndOptionalElapsed() {
        let p = CatchTelemetry.guessRoundSkippedProperties(kind: .route, elapsedMs: 800)
        #expect(p["kind"]?.jsonValue as? String == "route")
        #expect(p["elapsed_ms"]?.jsonValue as? Int == 800)
        // Absent elapsed → key omitted.
        let q = CatchTelemetry.guessRoundSkippedProperties(kind: .route)
        #expect(q["elapsed_ms"] == nil)
    }

    // MARK: - Route context on the guess events (2026-12-12)

    private var routeContext: CatchTelemetry.GuessRouteContext {
        .init(
            check: RouteCheck(source: .catchTimeResolve, confidence: "high", filing: "leg",
                              check: "arrival", trackErrDeg: 12, corridorKm: 4, endKm: 31),
            askedEndpoint: "origin", askedIcao: "KONT",
            callsign: "UAL1375", originIcao: "KONT", destIcao: "KSFO"
        )
    }

    @Test func guessRoundShownCarriesTheRouteContext() {
        let p = CatchTelemetry.guessRoundShownProperties(kind: .route, route: routeContext)
        #expect(p["kind"]?.jsonValue as? String == "route")
        #expect(p["route_source"]?.jsonValue as? String == "catch_time_resolve")
        #expect(p["route_confidence"]?.jsonValue as? String == "high")
        #expect(p["route_filing"]?.jsonValue as? String == "leg")
        #expect(p["route_check"]?.jsonValue as? String == "arrival")
        #expect(p["route_track_err_deg"]?.jsonValue as? Double == 12)
        #expect(p["route_corridor_km"]?.jsonValue as? Double == 4)
        #expect(p["route_end_km"]?.jsonValue as? Double == 31)
        #expect(p["asked_endpoint"]?.jsonValue as? String == "origin")
        #expect(p["asked_icao"]?.jsonValue as? String == "KONT")
        #expect(p["callsign"]?.jsonValue as? String == "UAL1375")
        #expect(p["origin_icao"]?.jsonValue as? String == "KONT")
        #expect(p["dest_icao"]?.jsonValue as? String == "KSFO")
    }

    @Test func guessRoundAnsweredCarriesTheRouteContextNextToTheVerdict() {
        let p = CatchTelemetry.guessRoundAnsweredProperties(
            kind: .route, correct: false, elapsedMs: 900, route: routeContext)
        #expect(p["correct"]?.jsonValue as? Bool == false)
        #expect(p["elapsed_ms"]?.jsonValue as? Int == 900)
        #expect(p["route_source"]?.jsonValue as? String == "catch_time_resolve")
        #expect(p["asked_endpoint"]?.jsonValue as? String == "origin")
    }

    @Test func aRoundOnAnOlderServerOmitsWhatItDoesNotKnow() {
        // Feed route, no verdict: the source is known, the check fields are
        // absent (not "unknown", not 0).
        let p = CatchTelemetry.guessRoundShownProperties(kind: .route, route: .init(
            check: RouteCheck(source: .feed), askedEndpoint: "destination", askedIcao: "VHHH"))
        #expect(p["route_source"]?.jsonValue as? String == "feed")
        #expect(p["route_confidence"] == nil)
        #expect(p["route_check"] == nil)
        #expect(p["route_track_err_deg"] == nil)
        #expect(p["callsign"] == nil)
    }

    @Test func guessRoundSuppressedCarriesTheCheckThatDeclinedIt() {
        let p = CatchTelemetry.guessRoundSuppressedProperties(route: .init(
            check: RouteCheck(source: .feed, confidence: "low", filing: "fixed", check: "track",
                              trackErrDeg: 171),
            callsign: "SWA1234", originIcao: "KSFO", destIcao: "KLAX"))
        #expect(p["kind"]?.jsonValue as? String == "route")
        #expect(p["route_confidence"]?.jsonValue as? String == "low")
        #expect(p["route_check"]?.jsonValue as? String == "track")
        #expect(p["route_track_err_deg"]?.jsonValue as? Double == 171)
        #expect(p["asked_endpoint"] == nil)
    }

    @Test func theQuestionSuppliesTheAskedEndpoint() throws {
        var rng = SeededRNG(seed: 1)
        let route = try #require(GuessOptions.routeQuestion(
            originIcao: "KSFO", destIcao: "VHHH",
            observerLat: 37.87, observerLon: -122.27, using: &rng))
        let question = GuessRoundQuestion(route: route, routeCheck: RouteCheck(source: .feed))
        let context = CatchTelemetry.GuessRouteContext(
            question: question, callsign: "CPA873", originIcao: "KSFO", destIcao: "VHHH")
        #expect(context.askedEndpoint == "destination")
        #expect(context.askedIcao == "VHHH")
        #expect(context.check?.source == .feed)
    }

    @Test func uploadedCarriesTheLocalVerdictAndWhetherTheServerDisagreed() {
        func uploaded(local: Bool?, server: Bool?) -> [String: AnalyticsValue] {
            CatchTelemetry.uploadedProperties(
                icao24: "ac5c1f", rarity: "rare", points: 10, duplicate: false,
                registration: nil, typecode: nil, manufacturer: nil, model: nil,
                operatorName: nil, aircraftType: nil, category: nil, callsign: nil,
                placeName: nil, guessKind: "route", guessCorrect: server,
                guessLocalCorrect: local
            )
        }
        // The reveal showed a bonus the server did not pay.
        let drift = uploaded(local: true, server: false)
        #expect(drift["guess_local_correct"]?.jsonValue as? Bool == true)
        #expect(drift["guess_correct"]?.jsonValue as? Bool == false)
        #expect(drift["guess_verdict_mismatch"]?.jsonValue as? Bool == true)
        // Agreement is recorded too, so the rate has a denominator.
        #expect(uploaded(local: true, server: true)["guess_verdict_mismatch"]?.jsonValue as? Bool == false)
        // No guess on the catch: none of it.
        let none = uploaded(local: nil, server: nil)
        #expect(none["guess_local_correct"] == nil)
        #expect(none["guess_verdict_mismatch"] == nil)
    }
}
