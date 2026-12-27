//
//  AimSample.swift
//  Tailspot
//
//  The aim eval's data and scoring. DEBUG ONLY: the whole file compiles out
//  of Release, so no TestFlight or App Store build can record or score aim
//  (Noah, 2026-12-06: raw recording is for his own device only).
//
//  An `AimSample` is one moment where the app's idea of where a plane sits
//  on screen can be checked against where it really was:
//    - a catch: the detector found the plane in the photo (`truth` = the
//      snapped point), or didn't (no truth, still counted);
//    - an empty-sky tap: the user tapped the plane they could see and no
//      label was there (`truth` = the tap point).
//  A sample holds angles and screen points only, never the observer's
//  location, and is self-contained: it can be re-scored under a different
//  field of view, zoom model or heading correction without any other file.
//
//  `AimEval` is pure maths over samples. It builds with the app (tests) and
//  on its own as a macOS command-line tool (`bin/aim-eval`, which compiles
//  this file, AimTripod.swift and Geo.swift), so the scorer always runs the
//  app's projection.
//

#if DEBUG

import Foundation
import CoreGraphics

// MARK: - Sample

nonisolated struct AimSample: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case catchTarget = "catch"
        case emptyTap = "empty-tap"
    }

    /// The camera's pose when the event happened (the shutter-press
    /// snapshot for a catch, the tap instant for a tap).
    struct Pose: Codable, Equatable, Sendable {
        var headingDeg: Double
        var headingAccuracyDeg: Double?
        var cameraElevationDeg: Double
        var rollDeg: Double
        var zoom: Double
    }

    /// The screen and the field of view the app projected with. The FOV is
    /// the 1× base; the scorer applies the zoom model.
    struct View: Codable, Equatable, Sendable {
        var screenWidth: Double
        var screenHeight: Double
        var baseHfovDeg: Double
        var baseVfovDeg: Double
    }

    /// One aircraft as the app saw it at the event: its direction from the
    /// observer and how the visibility filter classed it.
    struct Plane: Codable, Equatable, Sendable {
        var icao24: String
        var callsign: String?
        var bearingDeg: Double
        var elevationDeg: Double
        var slantMeters: Double
        /// "full", "faint" or "hidden".
        var tier: String
        var grounded: Bool
        /// Age of the ADS-B fix the direction was extrapolated from.
        var fixAgeSeconds: Double?
    }

    struct Point: Codable, Equatable, Sendable {
        var x: Double
        var y: Double
    }

    var kind: Kind
    var timestamp: Date
    var pose: Pose
    var view: View
    /// The plane this event is about: the caught plane, or the plane the
    /// tap diagnosis picked. Nil when a tap found nothing in data.
    var subject: Plane?
    /// Where the plane really was on screen. Nil for a catch the detector
    /// could not find.
    var truth: Point?
    /// Where the app drew it. Nil when it projected off the frame.
    var predicted: Point?
    /// Catch: "snapped" / "fallback" / "offframe". Tap: the diagnosis
    /// reason ("filtered", "filtered-far", "off-frame", "on-screen",
    /// "nothing-nearby", "grounded").
    var outcome: String
    /// Every other plane in data in front of the camera.
    var others: [Plane]
    var catchMode: String?
    var appVersion: String?
}

// MARK: - JSONL

nonisolated enum AimJSONL {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    static func line(for sample: AimSample) throws -> Data {
        var data = try encoder.encode(sample)
        data.append(0x0A)
        return data
    }

    /// Decode every complete line; a crash-truncated last line and any line
    /// that fails to decode are dropped, and counted in `skipped`.
    static func decode(_ data: Data) -> (samples: [AimSample], skipped: Int) {
        decode(data, as: AimSample.self)
    }

    static func line<T: Encodable>(encoding value: T) throws -> Data {
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    static func decode<T: Decodable>(_ data: Data, as type: T.Type) -> (samples: [T], skipped: Int) {
        guard let s = String(data: data, encoding: .utf8) else { return ([], 0) }
        var out: [T] = []
        var skipped = 0
        for line in s.split(separator: "\n", omittingEmptySubsequences: true) {
            if let sample = try? decoder.decode(T.self, from: Data(line.utf8)) {
                out.append(sample)
            } else {
                skipped += 1
            }
        }
        return (out, skipped)
    }
}

// MARK: - Scoring

nonisolated enum AimEval {

    /// How zoom narrows the field of view.
    enum ZoomModel: String, Sendable {
        /// What main ships: fov / zoom.
        case linear
        /// The lens-correct form: tan(fov/2) / zoom.
        case tangent
    }

    /// A heading correction applied before projecting.
    enum HeadingCorrection: Equatable, Sendable {
        case none
        /// The median heading error of the last `count` catches the
        /// detector confirmed, no older than `maxAgeSeconds`. Causal: a
        /// sample is corrected only from samples before it.
        case recentCatches(count: Int, maxAgeSeconds: Double)
    }

    /// One way of projecting, to be scored against the same samples.
    struct Variant: Equatable, Sendable {
        var name: String
        /// Nil keeps the FOV each sample was recorded with.
        var baseHfovDeg: Double?
        var baseVfovDeg: Double?
        var zoomModel: ZoomModel = .linear
        var heading: HeadingCorrection = .none

        static let shipped = Variant(name: "shipped")
    }

    /// The pose change that would have put the app's prediction on the
    /// truth. `headingDeg` > 0 means the compass read too low (the sky
    /// model must rotate clockwise).
    struct Correction: Equatable, Sendable {
        var headingDeg: Double
        var elevationDeg: Double
    }

    // MARK: Projection

    static func effectiveFov(
        _ sample: AimSample, variant: Variant
    ) -> (hfov: Double, vfov: Double) {
        effectiveFov(view: sample.view, zoom: sample.pose.zoom, variant: variant)
    }

    static func effectiveFov(
        view: AimSample.View, zoom rawZoom: Double, variant: Variant
    ) -> (hfov: Double, vfov: Double) {
        let h = variant.baseHfovDeg ?? view.baseHfovDeg
        let v = variant.baseVfovDeg ?? view.baseVfovDeg
        let zoom = max(rawZoom, 0.01)
        switch variant.zoomModel {
        case .linear:
            return (h / zoom, v / zoom)
        case .tangent:
            func narrowed(_ fov: Double) -> Double {
                2 * atan(tan(fov * .pi / 360) / zoom) * 180 / .pi
            }
            return (narrowed(h), narrowed(v))
        }
    }

    /// Camera-frame offsets (x right, y up, as tangents) of a plane under a
    /// pose. Nil when the plane is behind the camera.
    private static func tangents(
        of plane: AimSample.Plane, pose: AimSample.Pose,
        headingOffsetDeg: Double, elevationOffsetDeg: Double = 0
    ) -> (x: Double, y: Double)? {
        let basis = Geo.cameraBasis(
            headingDeg: pose.headingDeg + headingOffsetDeg,
            cameraElevationDeg: pose.cameraElevationDeg + elevationOffsetDeg,
            rollDeg: pose.rollDeg
        )
        let v = Geo.cameraFrameVector(
            targetBearingDeg: plane.bearingDeg,
            targetElevationDeg: plane.elevationDeg,
            basis: basis
        )
        guard v.z > 1e-6 else { return nil }
        return (v.x / v.z, v.y / v.z)
    }

    /// Camera-frame tangents of a screen point.
    static func tangents(
        of point: AimSample.Point, view: AimSample.View, hfov: Double, vfov: Double
    ) -> (x: Double, y: Double) {
        let xRel = (point.x - view.screenWidth / 2) / (view.screenWidth / 2)
        let yRel = (view.screenHeight / 2 - point.y) / (view.screenHeight / 2)
        return (xRel * tan(hfov * .pi / 360), yRel * tan(vfov * .pi / 360))
    }

    /// Angle in degrees between where the variant projects `plane` and the
    /// sample's truth point. Nil when the sample has no truth or the plane
    /// is behind the camera. This is the number to drive down.
    static func errorDeg(
        _ sample: AimSample, plane: AimSample.Plane? = nil,
        variant: Variant = .shipped, headingOffsetDeg: Double = 0
    ) -> Double? {
        guard let truth = sample.truth, let plane = plane ?? sample.subject,
              let p = tangents(of: plane, pose: sample.pose, headingOffsetDeg: headingOffsetDeg)
        else { return nil }
        let fov = effectiveFov(sample, variant: variant)
        let t = tangents(of: truth, view: sample.view, hfov: fov.hfov, vfov: fov.vfov)
        // Angle between the two rays (x, y, 1).
        let dot = p.x * t.x + p.y * t.y + 1
        let mags = ((p.x * p.x + p.y * p.y + 1) * (t.x * t.x + t.y * t.y + 1)).squareRoot()
        return acos(max(-1, min(1, dot / mags))) * 180 / .pi
    }

    /// The heading and elevation change that puts `plane` on the truth
    /// point. Newton's method on the projection; nil when it has no truth,
    /// the plane is behind the camera, or it fails to converge (a truth
    /// more than ~80° away).
    static func correction(
        _ sample: AimSample, plane: AimSample.Plane? = nil, variant: Variant = .shipped
    ) -> Correction? {
        guard let truth = sample.truth, let plane = plane ?? sample.subject else { return nil }
        let fov = effectiveFov(sample, variant: variant)
        let target = tangents(of: truth, view: sample.view, hfov: fov.hfov, vfov: fov.vfov)
        var dh = 0.0, de = 0.0
        let eps = 0.01
        for _ in 0..<40 {
            guard let p = tangents(of: plane, pose: sample.pose,
                                   headingOffsetDeg: dh, elevationOffsetDeg: de),
                  let ph = tangents(of: plane, pose: sample.pose,
                                    headingOffsetDeg: dh + eps, elevationOffsetDeg: de),
                  let pe = tangents(of: plane, pose: sample.pose,
                                    headingOffsetDeg: dh, elevationOffsetDeg: de + eps)
            else { return nil }
            let ex = target.x - p.x, ey = target.y - p.y
            if abs(ex) < 1e-7, abs(ey) < 1e-7 {
                return Correction(headingDeg: dh, elevationDeg: de)
            }
            let a = (ph.x - p.x) / eps, b = (pe.x - p.x) / eps
            let c = (ph.y - p.y) / eps, d = (pe.y - p.y) / eps
            let det = a * d - b * c
            guard abs(det) > 1e-12 else { return nil }
            // Damped: far-off truths otherwise overshoot past the horizon.
            let stepH = (d * ex - b * ey) / det, stepE = (-c * ex + a * ey) / det
            let scale = min(1, 20 / max(abs(stepH), abs(stepE), 1e-9))
            dh += stepH * scale
            de += stepE * scale
            guard abs(dh) < 180, abs(sample.pose.cameraElevationDeg + de) < 89.5 else { return nil }
        }
        return nil
    }

    // MARK: Heading correction replay

    /// The heading offset each sample would have been projected with under
    /// `correction`, in the samples' own order (sort by time first).
    static func headingOffsets(
        for samples: [AimSample], correction: HeadingCorrection
    ) -> [Double] {
        switch correction {
        case .none:
            return Array(repeating: 0, count: samples.count)
        case .recentCatches(let count, let maxAge):
            var history: [(time: Date, dh: Double)] = []
            var out: [Double] = []
            out.reserveCapacity(samples.count)
            for s in samples {
                // Strictly earlier: the planes of one multi-plane catch
                // share a timestamp and must not correct each other.
                let recent = history
                    .filter { $0.time < s.timestamp
                        && s.timestamp.timeIntervalSince($0.time) <= maxAge }
                    .suffix(count)
                    .map(\.dh)
                out.append(median(recent) ?? 0)
                if s.kind == .catchTarget, s.outcome == "snapped",
                   let c = AimEval.correction(s) {
                    history.append((s.timestamp, c.headingDeg))
                }
            }
            return out
        }
    }

    // MARK: Scorecard

    struct Scorecard: Equatable, Sendable {
        var variant: String
        var samples: Int
        var catches: Int
        var catchesWithTruth: Int
        var taps: Int
        var tapsByReason: [String: Int]
        /// Angular error over catches the detector confirmed.
        var catchMedianDeg: Double?
        var catchP90Deg: Double?
        /// Signed heading error over the same catches (median), and its
        /// spread (median absolute deviation). A large median with a small
        /// spread is a steady compass offset.
        var catchHeadingBiasDeg: Double?
        var catchHeadingSpreadDeg: Double?
        /// Angular error over taps, measured to the plane the tap diagnosis
        /// picked. Loose: the user may have meant another plane.
        var tapMedianDeg: Double?
        var tapP90Deg: Double?
        /// Share of all samples with truth whose plane lands within
        /// `hitDeg` of where it really was.
        var withinHit: Double?
        var hitDeg: Double
    }

    static func scorecard(
        _ input: [AimSample], variant: Variant = .shipped, hitDeg: Double = 3
    ) -> Scorecard {
        let samples = input.sorted { $0.timestamp < $1.timestamp }
        let offsets = headingOffsets(for: samples, correction: variant.heading)
        var catchErrors: [Double] = [], tapErrors: [Double] = [], headingErrors: [Double] = []
        var reasons: [String: Int] = [:]
        var catches = 0, taps = 0
        for (s, offset) in zip(samples, offsets) {
            let err = errorDeg(s, variant: variant, headingOffsetDeg: offset)
            switch s.kind {
            case .catchTarget:
                catches += 1
                guard s.outcome == "snapped", let err else { continue }
                catchErrors.append(err)
                if let c = correction(s, variant: variant) {
                    headingErrors.append(c.headingDeg - offset)
                }
            case .emptyTap:
                taps += 1
                reasons[s.outcome, default: 0] += 1
                if let err { tapErrors.append(err) }
            }
        }
        let all = catchErrors + tapErrors
        let bias = median(headingErrors)
        return Scorecard(
            variant: variant.name,
            samples: samples.count,
            catches: catches,
            catchesWithTruth: catchErrors.count,
            taps: taps,
            tapsByReason: reasons,
            catchMedianDeg: median(catchErrors),
            catchP90Deg: quantile(catchErrors, 0.9),
            catchHeadingBiasDeg: bias,
            catchHeadingSpreadDeg: bias.flatMap { b in median(headingErrors.map { abs($0 - b) }) },
            tapMedianDeg: median(tapErrors),
            tapP90Deg: quantile(tapErrors, 0.9),
            withinHit: all.isEmpty ? nil
                : Double(all.filter { $0 <= hitDeg }.count) / Double(all.count),
            hitDeg: hitDeg
        )
    }

    /// Plain-text table of several variants over the same samples.
    static func report(_ cards: [Scorecard]) -> String {
        func f(_ x: Double?, _ unit: String = "°") -> String {
            x.map { String(format: "%.1f", $0) + unit } ?? "n/a"
        }
        var lines: [String] = []
        if let first = cards.first {
            lines.append("\(first.samples) samples: \(first.catches) catches "
                + "(\(first.catchesWithTruth) with the plane found in the photo), "
                + "\(first.taps) empty-sky taps")
            let reasons = first.tapsByReason.sorted { $0.value > $1.value }
                .map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            if !reasons.isEmpty { lines.append("taps by reason: \(reasons)") }
            lines.append("")
        }
        for c in cards {
            lines.append("[\(c.variant)]")
            lines.append("  catches   median \(f(c.catchMedianDeg))  p90 \(f(c.catchP90Deg))"
                + "  heading bias \(f(c.catchHeadingBiasDeg)) ± \(f(c.catchHeadingSpreadDeg))")
            lines.append("  taps      median \(f(c.tapMedianDeg))  p90 \(f(c.tapP90Deg))")
            lines.append("  within \(f(c.hitDeg)): "
                + (c.withinHit.map { String(format: "%.0f%%", $0 * 100) } ?? "n/a"))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Stats

    static func median(_ xs: [Double]) -> Double? { quantile(xs, 0.5) }

    static func quantile(_ xs: [Double], _ q: Double) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        let pos = q * Double(s.count - 1)
        let lo = Int(pos.rounded(.down)), hi = Int(pos.rounded(.up))
        return s[lo] + (s[hi] - s[lo]) * (pos - Double(lo))
    }
}

#endif
