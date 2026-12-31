//
//  AimTripod.swift
//  Tailspot
//
//  Tripod sessions for the aim eval. DEBUG ONLY, like AimSample.swift, and
//  compiled into `bin/aim-eval` the same way.
//
//  With the phone fixed on a tripod, the app logs a frame every few seconds:
//  the pose it believed, every plane in data, and every plane the detector
//  found anywhere in the camera frame (TripodCapture.swift). Because the
//  phone does not move, one true pose explains the whole session, and it
//  can be solved from the planes themselves: the heading and elevation
//  under which the most detections land on a plane's predicted position.
//  Everything else is measured against that solved pose:
//    - compass error: reported heading minus solved heading, per frame
//    - what is left after the solve: field of view and ADS-B timing error
//    - which planes the camera could see that the app would not label
//

#if DEBUG

import Foundation
import CoreGraphics

nonisolated struct TripodFrame: Codable, Equatable, Sendable {
    struct Detection: Codable, Equatable, Sendable {
        /// Centre and size in screen points, the space the app draws in.
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        var confidence: Double
        /// File name of the saved crop, next to the session's JSONL.
        var crop: String?
    }

    /// One id per press of the tripod switch.
    var session: String
    var timestamp: Date
    var pose: AimSample.Pose
    var view: AimSample.View
    /// Every plane in data in front of the camera, labelled or not.
    var planes: [AimSample.Plane]
    var detections: [Detection]
    var appVersion: String?
}

nonisolated enum AimTripod {

    /// The fixed camera pose that best explains a session.
    struct Solution: Equatable, Sendable {
        var headingDeg: Double
        var elevationDeg: Double
        var rollDeg: Double
        /// Detections that land on a plane under this pose.
        var inliers: Int
        /// The same count at a typical wrong pose. A solution is only
        /// believable when `inliers` is far above this.
        var backgroundInliers: Int
    }

    /// A plane the camera saw that the app would not have labelled.
    struct Unlabelled: Equatable, Sendable {
        var icao24: String
        var callsign: String?
        var tier: String
        var frames: Int
        var slantKm: Double
        var elevationDeg: Double
    }

    struct Report: Equatable, Sendable {
        var session: String
        var variant: String
        var frames: Int
        var minutes: Double
        var detections: Int
        var solution: Solution?
        var matched: Int
        var planesMatched: Int
        /// Detections on no plane: birds, cloud edges, or aircraft the
        /// feed does not carry.
        var unmatched: Int
        /// Reported heading minus solved heading: median, spread (median
        /// absolute deviation) and last third minus first third.
        var compassBiasDeg: Double?
        var compassSpreadDeg: Double?
        var compassDriftDeg: Double?
        var reportedAccuracyDeg: Double?
        /// Solved minus reported camera elevation.
        var elevationOffsetDeg: Double?
        /// How far the reported elevation wandered. Over about a degree
        /// means the phone moved and the session should not be trusted.
        var elevationRangeDeg: Double
        /// What is left once the pose is solved.
        var residualMedianDeg: Double?
        var residualP90Deg: Double?
        /// Seconds the real plane runs ahead of its predicted position
        /// along its track (positive: the prediction lags).
        var lagSeconds: Double?
        /// Per tier: frames a plane was predicted inside the view, and
        /// how many of those the detector found it in.
        var inView: [String: Int]
        var found: [String: Int]
        var unlabelled: [Unlabelled]
        /// Field of view that fits the matches best, when the planes
        /// covered enough of the frame at 1x to tell.
        var fittedHfovDeg: Double?
        var fittedVfovDeg: Double?
    }

    /// A solution needs this many detections on planes...
    static let minInliers = 20
    /// ...and that many times more than a wrong pose gets by chance.
    static let minSignalRatio = 3.0

    // MARK: Geometry

    private struct Prepared {
        var planes: [AimSample.Plane]
        var dets: [(x: Double, y: Double)]
    }

    private static func prepare(_ frames: [TripodFrame], variant: AimEval.Variant) -> [Prepared] {
        frames.map { f in
            let fov = AimEval.effectiveFov(view: f.view, zoom: f.pose.zoom, variant: variant)
            return Prepared(
                planes: f.planes.filter { !$0.grounded && $0.elevationDeg > 0 },
                dets: f.detections.map {
                    AimEval.tangents(of: .init(x: $0.x, y: $0.y), view: f.view,
                                     hfov: fov.hfov, vfov: fov.vfov)
                }
            )
        }
    }

    private static func project(
        _ planes: [AimSample.Plane], heading: Double, elevation: Double, roll: Double
    ) -> [(x: Double, y: Double)?] {
        let basis = Geo.cameraBasis(headingDeg: heading, cameraElevationDeg: elevation, rollDeg: roll)
        return planes.map { p in
            let v = Geo.cameraFrameVector(
                targetBearingDeg: p.bearingDeg, targetElevationDeg: p.elevationDeg, basis: basis
            )
            return v.z > 0.05 ? (v.x / v.z, v.y / v.z) : nil
        }
    }

    /// Angle in degrees between two camera rays given as tangents.
    static func angleDeg(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
        let dot = a.x * b.x + a.y * b.y + 1
        let mags = ((a.x * a.x + a.y * a.y + 1) * (b.x * b.x + b.y * b.y + 1)).squareRoot()
        return acos(max(-1, min(1, dot / mags))) * 180 / .pi
    }

    /// Signed difference a − b in degrees, in (−180, 180].
    static func headingDiff(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return d
    }

    /// Detections within `tolerance` of some plane under a pose, and a
    /// weight that counts each by how close it is (1 on the plane, 0 at
    /// the tolerance). The solver climbs the weight: a bare count is flat
    /// across the tolerance, and one stray detection can then pull the
    /// answer off the real planes.
    private static func score(
        _ prepared: [Prepared], heading: Double, elevation: Double, roll: Double, tolerance: Double
    ) -> (count: Int, weight: Double) {
        var count = 0
        var sum = 0.0
        for f in prepared where !f.dets.isEmpty && !f.planes.isEmpty {
            let projected = project(f.planes, heading: heading, elevation: elevation, roll: roll)
            for d in f.dets {
                var best = Double.infinity
                for case let p? in projected { best = min(best, angleDeg(d, p)) }
                if best <= tolerance {
                    count += 1
                    let r = best / tolerance
                    sum += 1 - r * r
                }
            }
        }
        return (count, sum)
    }

    // MARK: Solve

    /// The fixed heading and elevation under which the most detections
    /// land on a plane. Searches ±`searchDeg` around the reported heading
    /// and ±4° around the reported elevation, then refines to 0.05°. Nil
    /// when too few detections agree to trust the answer.
    static func solve(
        _ frames: [TripodFrame], variant: AimEval.Variant = .shipped,
        toleranceDeg: Double = 1.5, searchDeg: Double = 45
    ) -> Solution? {
        guard let first = frames.first else { return nil }
        let prepared = prepare(frames, variant: variant)
        // Reported heading can wrap through north; take the median of the
        // differences from the first frame.
        let baseHeading = first.pose.headingDeg + (AimEval.median(
            frames.map { headingDiff($0.pose.headingDeg, first.pose.headingDeg) }
        ) ?? 0)
        let baseElevation = AimEval.median(frames.map(\.pose.cameraElevationDeg)) ?? 0
        let roll = AimEval.median(frames.map(\.pose.rollDeg)) ?? 0

        var best = (count: 0, weight: -1.0, h: baseHeading, e: baseElevation)
        var counts: [Double] = []
        func consider(_ h: Double, _ e: Double, tolerance: Double, record: Bool) {
            let s = score(prepared, heading: h, elevation: e, roll: roll, tolerance: tolerance)
            if record { counts.append(Double(s.count)) }
            if s.weight > best.weight { best = (s.count, s.weight, h, e) }
        }
        var dh = -searchDeg
        while dh <= searchDeg {
            for de in stride(from: -4.0, through: 4.0, by: 1.0) {
                consider(baseHeading + dh, baseElevation + de, tolerance: toleranceDeg, record: true)
            }
            dh += 1
        }
        let background = Int((AimEval.median(counts) ?? 0).rounded())
        // Two refinements: 0.25° steps, then 0.05°.
        for (span, step) in [(1.0, 0.25), (0.25, 0.05)] {
            let (h0, e0) = (best.h, best.e)
            best.weight = -1
            for h in stride(from: h0 - span, through: h0 + span, by: step) {
                for e in stride(from: e0 - span, through: e0 + span, by: step) {
                    consider(h, e, tolerance: toleranceDeg, record: false)
                }
            }
        }
        guard best.count >= minInliers,
              Double(best.count) >= minSignalRatio * Double(max(background, 1))
        else { return nil }
        var heading = best.h.truncatingRemainder(dividingBy: 360)
        if heading < 0 { heading += 360 }
        return Solution(headingDeg: heading, elevationDeg: best.e, rollDeg: roll,
                        inliers: best.count, backgroundInliers: background)
    }

    // MARK: Match

    struct Match: Sendable {
        var frame: Int
        var plane: AimSample.Plane
        var predicted: (x: Double, y: Double)
        var detected: (x: Double, y: Double)
        var residualDeg: Double
    }

    /// One-to-one detection-to-plane pairs per frame under the solved
    /// pose, closest first.
    static func matches(
        _ frames: [TripodFrame], solution: Solution, variant: AimEval.Variant = .shipped,
        toleranceDeg: Double = 1.5
    ) -> [Match] {
        let prepared = prepare(frames, variant: variant)
        var out: [Match] = []
        for (i, f) in prepared.enumerated() where !f.dets.isEmpty {
            let projected = project(f.planes, heading: solution.headingDeg,
                                    elevation: solution.elevationDeg, roll: solution.rollDeg)
            var pairs: [(d: Int, p: Int, angle: Double)] = []
            for (di, d) in f.dets.enumerated() {
                for (pi, p) in projected.enumerated() {
                    guard let p else { continue }
                    let a = angleDeg(d, p)
                    if a <= toleranceDeg { pairs.append((di, pi, a)) }
                }
            }
            pairs.sort { $0.angle < $1.angle }
            var usedD = Set<Int>(), usedP = Set<Int>()
            for pair in pairs where !usedD.contains(pair.d) && !usedP.contains(pair.p) {
                usedD.insert(pair.d)
                usedP.insert(pair.p)
                if let p = projected[pair.p] {
                    out.append(Match(frame: i, plane: f.planes[pair.p], predicted: p,
                                     detected: f.dets[pair.d], residualDeg: pair.angle))
                }
            }
        }
        return out
    }

    // MARK: Report

    static func report(
        session: String, frames input: [TripodFrame], variant: AimEval.Variant = .shipped,
        toleranceDeg: Double = 1.5
    ) -> Report {
        let frames = input.sorted { $0.timestamp < $1.timestamp }
        let elevations = frames.map(\.pose.cameraElevationDeg)
        let detections = frames.reduce(0) { $0 + $1.detections.count }
        let minutes = (frames.last.map { $0.timestamp.timeIntervalSince(frames[0].timestamp) } ?? 0) / 60
        var report = Report(
            session: session, variant: variant.name, frames: frames.count, minutes: minutes,
            detections: detections, solution: nil, matched: 0, planesMatched: 0,
            unmatched: detections, compassBiasDeg: nil, compassSpreadDeg: nil,
            compassDriftDeg: nil,
            reportedAccuracyDeg: AimEval.median(frames.compactMap(\.pose.headingAccuracyDeg)),
            elevationOffsetDeg: nil,
            elevationRangeDeg: (elevations.max() ?? 0) - (elevations.min() ?? 0),
            residualMedianDeg: nil, residualP90Deg: nil, lagSeconds: nil,
            inView: [:], found: [:], unlabelled: [], fittedHfovDeg: nil, fittedVfovDeg: nil
        )
        guard var solution = solve(frames, variant: variant, toleranceDeg: toleranceDeg) else {
            return report
        }
        var all = matches(frames, solution: solution, variant: variant, toleranceDeg: toleranceDeg)
        // Timing and pose together. A plane that runs ahead of its
        // prediction looks, to the pose search alone, like a heading error
        // whenever most traffic flows one way. Each plane's own motion
        // between frames gives its track on screen, so fit the leftover
        // offsets as a heading change, a tilt change and a time, at once.
        if let fit = fitLag(frames, solution: solution, matches: all) {
            solution.headingDeg += fit.dHeading
            solution.elevationDeg += fit.dElevation
            report.lagSeconds = fit.lag
            all = matches(frames, solution: solution, variant: variant, toleranceDeg: toleranceDeg)
        }
        report.solution = solution
        report.matched = all.count
        report.unmatched = detections - all.count
        report.planesMatched = Set(all.map(\.plane.icao24)).count

        // Compass: every frame's reported heading against the one true one.
        let errors = frames.map { headingDiff($0.pose.headingDeg, solution.headingDeg) }
        let bias = AimEval.median(errors)
        report.compassBiasDeg = bias
        report.compassSpreadDeg = bias.flatMap { b in AimEval.median(errors.map { abs($0 - b) }) }
        if errors.count >= 6 {
            let third = errors.count / 3
            if let a = AimEval.median(Array(errors.prefix(third))),
               let b = AimEval.median(Array(errors.suffix(third))) {
                report.compassDriftDeg = b - a
            }
        }
        report.elevationOffsetDeg = AimEval.median(elevations).map { solution.elevationDeg - $0 }
        report.residualMedianDeg = AimEval.median(all.map(\.residualDeg))
        report.residualP90Deg = AimEval.quantile(all.map(\.residualDeg), 0.9)

        // What the camera saw against what the app would label.
        let prepared = prepare(frames, variant: variant)
        let matchedKeys = Set(all.map { "\($0.frame)|\($0.plane.icao24)" })
        var seen: [String: (plane: AimSample.Plane, frames: Int, slant: [Double], elev: [Double])] = [:]
        for (i, f) in prepared.enumerated() {
            let fov = AimEval.effectiveFov(view: frames[i].view, zoom: frames[i].pose.zoom, variant: variant)
            let limX = tan(fov.hfov * .pi / 360), limY = tan(fov.vfov * .pi / 360)
            let projected = project(f.planes, heading: solution.headingDeg,
                                    elevation: solution.elevationDeg, roll: solution.rollDeg)
            for (pi, p) in projected.enumerated() {
                guard let p, abs(p.x) <= limX, abs(p.y) <= limY else { continue }
                let plane = f.planes[pi]
                report.inView[plane.tier, default: 0] += 1
                guard matchedKeys.contains("\(i)|\(plane.icao24)") else { continue }
                report.found[plane.tier, default: 0] += 1
                if plane.tier != "full" {
                    var entry = seen[plane.icao24] ?? (plane, 0, [], [])
                    entry.frames += 1
                    entry.slant.append(plane.slantMeters / 1000)
                    entry.elev.append(plane.elevationDeg)
                    seen[plane.icao24] = entry
                }
            }
        }
        // Three frames, so one stray detection does not name a plane.
        report.unlabelled = seen.values.filter { $0.frames >= 3 }.map {
            Unlabelled(icao24: $0.plane.icao24, callsign: $0.plane.callsign, tier: $0.plane.tier,
                       frames: $0.frames, slantKm: AimEval.median($0.slant) ?? 0,
                       elevationDeg: AimEval.median($0.elev) ?? 0)
        }.sorted { $0.frames > $1.frames }

        if let fit = fitFov(frames, matches: all) {
            report.fittedHfovDeg = fit.hfov
            report.fittedVfovDeg = fit.vfov
        }
        return report
    }

    /// Least-squares fit of the matched offsets as a small heading change,
    /// a small tilt change and a time along each plane's track. Nil when
    /// too few matched planes are moving, or their tracks are too alike to
    /// tell a time from a heading.
    static func fitLag(
        _ frames: [TripodFrame], solution: Solution, matches: [Match]
    ) -> (dHeading: Double, dElevation: Double, lag: Double)? {
        func at(_ plane: AimSample.Plane, _ dh: Double, _ de: Double) -> (x: Double, y: Double)? {
            project([plane], heading: solution.headingDeg + dh,
                    elevation: solution.elevationDeg + de, roll: solution.rollDeg)[0]
        }
        // Normal equations for r = Jh*dh + Je*de + v*lag, over x and y.
        var m = [[Double]](repeating: [0, 0, 0], count: 3)
        var rhs = [0.0, 0.0, 0.0]
        var used = 0
        let eps = 0.05
        for match in matches {
            var velocity: (x: Double, y: Double)?
            for n in [match.frame - 1, match.frame + 1] where frames.indices.contains(n) {
                let dt = frames[n].timestamp.timeIntervalSince(frames[match.frame].timestamp)
                guard abs(dt) > 0.5, abs(dt) < 20,
                      let other = frames[n].planes.first(where: { $0.icao24 == match.plane.icao24 }),
                      let q = at(other, 0, 0)
                else { continue }
                velocity = ((q.x - match.predicted.x) / dt, (q.y - match.predicted.y) / dt)
                break
            }
            // Under 0.05 degrees a second the track direction is noise.
            guard let v = velocity, (v.x * v.x + v.y * v.y).squareRoot() > 0.00087,
                  let ph = at(match.plane, eps, 0), let pe = at(match.plane, 0, eps)
            else { continue }
            let p = match.predicted
            let cols: [(x: Double, y: Double)] = [
                ((ph.x - p.x) / eps, (ph.y - p.y) / eps),
                ((pe.x - p.x) / eps, (pe.y - p.y) / eps),
                v,
            ]
            let r = (x: match.detected.x - p.x, y: match.detected.y - p.y)
            for i in 0..<3 {
                rhs[i] += cols[i].x * r.x + cols[i].y * r.y
                for j in 0..<3 { m[i][j] += cols[i].x * cols[j].x + cols[i].y * cols[j].y }
            }
            used += 1
        }
        guard used >= 10 else { return nil }
        func det3(_ a: [[Double]]) -> Double {
            a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1])
                - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
        }
        let d = det3(m)
        // Scale-free conditioning check: tracks all alike make this tiny.
        let scale = m[0][0] * m[1][1] * m[2][2]
        guard scale > 0, abs(d) > 1e-4 * scale else { return nil }
        var out = [0.0, 0.0, 0.0]
        for k in 0..<3 {
            var mk = m
            for i in 0..<3 { mk[i][k] = rhs[i] }
            out[k] = det3(mk) / d
        }
        guard abs(out[0]) < 3, abs(out[1]) < 3, abs(out[2]) < 60 else { return nil }
        return (out[0], out[1], out[2])
    }

    /// The field of view that puts the matched detections on their
    /// planes, by least squares on each axis. Only frames at 1x count, and
    /// only when the matches spread over the frame: planes bunched at the
    /// centre say nothing about the field of view.
    static func fitFov(_ frames: [TripodFrame], matches: [Match]) -> (hfov: Double, vfov: Double)? {
        var sxx = 0.0, sxp = 0.0, syy = 0.0, syp = 0.0
        var n = 0
        for m in matches where abs(frames[m.frame].pose.zoom - 1) < 0.01 {
            let view = frames[m.frame].view
            let half = (h: tan(view.baseHfovDeg * .pi / 360), v: tan(view.baseVfovDeg * .pi / 360))
            // Back from tangents to the normalised screen offset.
            let xRel = m.detected.x / half.h, yRel = m.detected.y / half.v
            sxx += xRel * xRel
            sxp += xRel * m.predicted.x
            syy += yRel * yRel
            syp += yRel * m.predicted.y
            n += 1
        }
        guard n >= 30, sxx / Double(n) > 0.04, syy / Double(n) > 0.04, sxp > 0, syp > 0 else { return nil }
        return (2 * atan(sxp / sxx) * 180 / .pi, 2 * atan(syp / syy) * 180 / .pi)
    }

    // MARK: Text

    static func text(_ r: Report) -> String {
        func f(_ x: Double?, _ digits: Int = 1, _ unit: String = "°") -> String {
            x.map { String(format: "%.\(digits)f", $0) + unit } ?? "n/a"
        }
        var lines = ["tripod \(r.session) [\(r.variant)]: \(r.frames) frames over "
            + "\(String(format: "%.0f", r.minutes)) min, \(r.detections) detections"]
        if r.elevationRangeDeg > 1 {
            lines.append("  WARNING: the phone's tilt moved \(f(r.elevationRangeDeg)) during the session;"
                + " a tripod session needs a fixed phone")
        }
        guard let s = r.solution else {
            lines.append("  no pose solved: too few detections agree with any heading"
                + " (needs \(minInliers) on planes)")
            return lines.joined(separator: "\n")
        }
        lines.append("  solved heading \(f(s.headingDeg)), elevation \(f(s.elevationDeg))"
            + "  (\(s.inliers) detections on planes; a wrong pose gets \(s.backgroundInliers))")
        lines.append("  compass error  \(f(r.compassBiasDeg)) ± \(f(r.compassSpreadDeg))"
            + "  drift \(f(r.compassDriftDeg))  (iOS reported ±\(f(r.reportedAccuracyDeg)))")
        lines.append("  tilt offset    \(f(r.elevationOffsetDeg, 2))")
        lines.append("  after solving  median \(f(r.residualMedianDeg, 2))  p90 \(f(r.residualP90Deg, 2))"
            + "  timing \(f(r.lagSeconds, 1, " s")) (positive: labels trail the plane)")
        if let h = r.fittedHfovDeg, let v = r.fittedVfovDeg {
            lines.append("  best-fit field of view \(f(h)) x \(f(v))")
        }
        lines.append("  matched \(r.matched) detections to \(r.planesMatched) planes;"
            + " \(r.unmatched) detections on no plane")
        for tier in ["full", "faint", "hidden"] {
            let n = r.inView[tier, default: 0]
            guard n > 0 else { continue }
            let hit = r.found[tier, default: 0]
            lines.append("  \(tier.padding(toLength: 6, withPad: " ", startingAt: 0)) in view \(n) plane-frames,"
                + " camera found \(hit) (\(String(format: "%.0f", Double(hit) / Double(n) * 100))%)")
        }
        if !r.unlabelled.isEmpty {
            lines.append("  seen by the camera but not fully labelled:")
            for u in r.unlabelled.prefix(15) {
                lines.append("    \((u.callsign ?? u.icao24).padding(toLength: 9, withPad: " ", startingAt: 0))"
                    + " \(u.tier.padding(toLength: 6, withPad: " ", startingAt: 0))"
                    + " \(String(format: "%5.1f km  %4.1f° up  %d frames", u.slantKm, u.elevationDeg, u.frames))")
            }
        }
        return lines.joined(separator: "\n")
    }
}

#endif
