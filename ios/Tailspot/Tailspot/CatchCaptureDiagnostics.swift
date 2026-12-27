//
//  CatchCaptureDiagnostics.swift
//  Tailspot
//
//  What the app knew about HOW a plane got selected at the moment of capture —
//  the camera pose, the compass quality, and the OTHER candidates the selector
//  passed over. Stored as a single JSON blob on the Catch row
//  (`captureDiagnosticsJSON`) so a mis-catch (wrong plane) is diagnosable from
//  the row itself instead of needing a live replay that recording wasn't
//  running for (the A319 field case, 2026-07-13).
//
//  Never drives on-device scoring, display, or gates; `CatchUploader` reads
//  the pose and aircraft position back out of it for the upload. One JSON
//  field keeps the SwiftData schema flat and lets fields be added later
//  without a new migration.
//

import CoreGraphics
import Foundation

/// The capture-time targeting context for one catch, encoded into
/// `Catch.captureDiagnosticsJSON`.
nonisolated struct CatchCaptureDiagnostics: Codable, Equatable, Sendable {
    /// Camera look direction at capture: heading (° true north), elevation
    /// (° above horizon, = 90 − pitch), roll (°), and zoom factor.
    var headingDeg: Double?
    var cameraElevationDeg: Double?
    var rollDeg: Double?
    var zoom: Double?
    /// `CLLocation.headingAccuracy` (°) at capture — the σ that scales the
    /// selector; large = the reticle was untrustworthy. -1 = OS says invalid.
    var headingAccuracyDeg: Double?
    /// The caught plane's angular offset (°) from the crosshair.
    var targetOffsetDeg: Double?
    /// The caught plane's apparent angular size (arcmin).
    var targetArcmin: Double?
    /// True = an explicit tap pinned this plane; false = center capture.
    var wasTapped: Bool?
    /// How many labelable planes were in the catch zone (1 = no ambiguity).
    var candidateCount: Int?
    /// The other in-zone candidates the selector passed over, nearest-offset
    /// first — the field that answers "was there a closer plane you meant?".
    var alternatives: [Alternative]?
    /// The selector that chose this plane.
    var selector: String?

    // ── Caught aircraft's position at shutter press (added 2026-09-07) ──
    // The ADS-B fix the app was looking at when the shutter fired. Recorded so
    // the upload can hand the backend's catch validator something to correlate
    // the observer pose against — without it every stored verdict is
    // "unverifiable" and anti-cheat can't work (see
    // backend/src/catches/validateCatch.ts).
    //
    // These are ADDITIVE optionals: blobs written before this change simply
    // lack the keys, and Swift's synthesized Decodable turns an absent key for
    // an Optional into nil. Old rows keep decoding exactly as before.
    var aircraftLat: Double? = nil
    var aircraftLon: Double? = nil
    var aircraftAltitudeMeters: Double? = nil
    /// The timestamp of that ADS-B fix. Encoded as UNIX SECONDS (see the
    /// coder configuration below) rather than Foundation's default
    /// "seconds since 2001" so the value is readable next to every other
    /// timestamp in the system (and matches what the wire wants).
    var aircraftPositionTimestamp: Date? = nil
    /// The plane's ground track (degrees true) and vertical rate (m/s, climb
    /// positive) at that fix (added 2026-12-12). Uploaded with the position
    /// so the server's route-guess check sees which way the plane was going;
    /// additive optionals like the block above.
    var aircraftTrackDeg: Double? = nil
    var aircraftVerticalRateMps: Double? = nil

    // ── Photo bracket snap (added 2026-12-10) ──
    // What the still search did for this catch, so a field photo can be
    // read without guessing: which stage placed the bracket, where the
    // search started, and why the speck stage declined. Additive optionals
    // like the block above; debugging only, never uploaded.
    /// "snapped" / "fallback" / "offframe", as in `catch_photo_snap`.
    var snapOutcome: String? = nil
    /// "detector" / "speck" / "contrail" / "speck_zoom": the stage that
    /// found a point. The bracket is
    /// on it unless `snapLostConflict` is true.
    var snapStage: String? = nil
    /// The prediction the search started from, normalized 0…1 in the
    /// photo (the space `Catch.photoFocusX/Y` uses).
    var snapPredictedX: Double? = nil
    var snapPredictedY: Double? = nil
    /// True when a stage found a point but a nearer target claimed it.
    var snapLostConflict: Bool? = nil
    /// `SkySpeckFinder.Abstain` raw value when the speck stage ran and
    /// gave no answer.
    var speckReason: String? = nil
    /// Blobs dropped per gate when the speck stage ran (non-zero only).
    var speckRejects: [String: Int]? = nil
    /// `ContrailFinder.Abstain` raw value when the contrail stage ran
    /// and gave no answer (added 2026-12-12).
    var contrailReason: String? = nil
    /// `SkySpeckFinder.Abstain` raw value when the speck stage's zoom
    /// reach ran and gave no answer (added 2026-12-12). `speckReason`
    /// is always the standard search's.
    var speckZoomReason: String? = nil

    /// The snap fields, gathered on the catch path and merged in when the
    /// blob is built.
    nonisolated struct SnapRecord: Equatable, Sendable {
        var outcome: String
        var stage: String?
        var predicted: CGPoint?
        var lostConflict: Bool
        var speckReason: String?
        var speckRejects: [String: Int]?
        var contrailReason: String? = nil
        var speckZoomReason: String? = nil
    }

    mutating func apply(_ snap: SnapRecord) {
        func r4(_ v: CGFloat) -> Double { (Double(v) * 10_000).rounded() / 10_000 }
        snapOutcome = snap.outcome
        snapStage = snap.stage
        // JSONEncoder throws on NaN / infinity, which would lose the whole
        // blob (pose and aircraft fix included), so a non-finite prediction
        // is simply not recorded.
        let predicted = snap.predicted.flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil }
        snapPredictedX = predicted.map { r4($0.x) }
        snapPredictedY = predicted.map { r4($0.y) }
        snapLostConflict = snap.lostConflict ? true : nil
        speckReason = snap.speckReason
        speckRejects = (snap.speckRejects?.isEmpty ?? true) ? nil : snap.speckRejects
        contrailReason = snap.contrailReason
        speckZoomReason = snap.speckZoomReason
    }

    nonisolated struct Alternative: Codable, Equatable, Sendable {
        var icao24: String
        var offsetDeg: Double
        var slantKm: Double
        var arcmin: Double
    }

    // Dates go over as unix seconds in BOTH directions. The struct had no
    // Date field before `aircraftPositionTimestamp`, so switching the strategy
    // can't change how any previously-written blob decodes.
    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }

    /// Encode to the compact JSON stored on the row. Returns nil only if
    /// encoding fails (it won't for this value type) so the catch never fails
    /// on a diagnostics problem.
    func jsonString() -> String? {
        guard let data = try? Self.encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Decode a stored blob for offline debugging.
    static func from(json: String?) -> CatchCaptureDiagnostics? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? decoder.decode(CatchCaptureDiagnostics.self, from: data)
    }
}

extension CatchCaptureDiagnostics {
    /// Build the capture-time targeting diagnostics blob for one caught plane
    /// (pure debugging — see `CatchCaptureDiagnostics`). Rounds values for a
    /// compact JSON; the caught plane's offset is computed directly from its
    /// observation so it's present even if it drifted out of the catch zone by
    /// capture time. Pose values come in from the caller's SHUTTER-PRESS
    /// snapshot — never read the live sensors here (the pipeline runs seconds
    /// past the press; see the snapshot comment in `runCatch`).
    @MainActor static func atPress(
        for icao: String,
        observed: ObservedAircraft?,
        candidates: [CatchCandidate],
        basis: Geo.CameraBasis,
        headingDeg: Double?,
        headingAccuracyDeg: Double?,
        cameraElevationDeg: Double,
        rollDeg: Double,
        zoom: CGFloat,
        wasTapped: Bool,
        catchMode: CatchMode,
        snap: CatchCaptureDiagnostics.SnapRecord? = nil
    ) -> CatchCaptureDiagnostics {
        func r1(_ x: Double) -> Double { (x * 10).rounded() / 10 }
        // Coordinates need more precision than the 0.1° the angles get:
        // 5 decimal places is ~1 m, far tighter than the validator's
        // tolerances, and still keeps the blob compact.
        func r5(_ x: Double) -> Double { (x * 100_000).rounded() / 100_000 }
        let targetOffset: Double? = observed.map { obs in
            let v = Geo.cameraFrameVector(
                targetBearingDeg: obs.bearingDeg, targetElevationDeg: obs.elevationDeg, basis: basis
            )
            return v.z <= 0 ? 180.0 : atan2((v.x*v.x + v.y*v.y).squareRoot(), v.z) * 180 / .pi
        }
        let alts = candidates.filter { $0.icao24 != icao }.prefix(4).map {
            CatchCaptureDiagnostics.Alternative(
                icao24: $0.icao24, offsetDeg: r1($0.offsetDeg),
                slantKm: r1($0.slantMeters / 1000), arcmin: r1($0.arcmin)
            )
        }
        var diag = CatchCaptureDiagnostics(
            headingDeg: headingDeg.map(r1),
            cameraElevationDeg: r1(cameraElevationDeg),
            rollDeg: r1(rollDeg),
            zoom: (Double(zoom) * 100).rounded() / 100,
            headingAccuracyDeg: headingAccuracyDeg.map(r1),
            targetOffsetDeg: targetOffset.map(r1),
            targetArcmin: observed.map { r1($0.apparentSizeArcminutes) },
            wasTapped: wasTapped,
            candidateCount: candidates.count,
            alternatives: alts.isEmpty ? nil : Array(alts),
            selector: catchMode == .legacy ? "prominence-v1" : "membership-v1",
            // The caught plane's own ADS-B fix at press time. `observed` is
            // the SHUTTER-PRESS snapshot (`visibleByIcao`), not a live read,
            // so this is the position the reticle was actually drawn from.
            // Recorded here (and only here) so `CatchUploader` can send it to
            // the backend validator; nil when the plane had already fallen out
            // of the observed set, which uploads as `aircraft: null` exactly
            // like every pre-2026-09-07 catch.
            aircraftLat: observed.map { r5($0.aircraft.latitude) },
            aircraftLon: observed.map { r5($0.aircraft.longitude) },
            aircraftAltitudeMeters: observed.map { $0.aircraft.altitudeMeters.rounded() },
            aircraftPositionTimestamp: observed?.aircraft.positionTimestamp,
            aircraftTrackDeg: observed?.aircraft.trackDeg.map(r1),
            aircraftVerticalRateMps: observed?.aircraft.verticalRateMps.map(r1)
        )
        if let snap { diag.apply(snap) }
        return diag
    }
}
