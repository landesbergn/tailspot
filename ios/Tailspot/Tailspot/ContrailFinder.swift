//
//  ContrailFinder.swift
//  Tailspot
//
//  Third stage of the catch-photo bracket snap, for a high-altitude plane
//  drawing a contrail. Neither earlier stage can see one: the plane is
//  under the detector's size floor, and the speck finder rejects it
//  because the bright blob is a long streak, not a dot (AIH2821 on
//  2026-12-12: a 747 at FL353 with a frame-wide contrail, bracket left
//  450 px away on the compass prediction).
//
//  A contrail is better evidence than a speck: a long, thin, straight,
//  bright line on open sky, ending at the plane. So this looks for one,
//  works out which end is the plane, and returns that end.
//    - Long, thin, straight: `minLength`, `maxWidth`, `maxBend`.
//    - Brighter than what is beside it (`maxDarkNeighbourShare`): a dark
//      wire leaves a faint bright fringe that is otherwise contrail-shaped.
//    - Which end: a trail that runs out of the search window has its
//      plane at the other end. With both ends in view, the plane's end is
//      the brighter and narrower one (a trail spreads and fades with age);
//      no clear difference means no answer.
//    - Open sky ahead of that end (`maxClutter`): a roof edge, a wire or
//      a road stripe ends at other structure.
//    - One answer: a second trail end that is not much farther from the
//      prediction means two candidates, so no answer.
//  The caller runs it only for a target at contrail altitude
//  (`minAltitudeMeters`). Without that gate it fires on road markings,
//  lens flare and building edges (32 false ends on 650 low-altitude
//  photos in the 2026-12 check; with it, 7 answers on 91 photos, all on
//  the plane).
//
//  Works on a 1080-px-wide copy of the photo, so every length below is in
//  that reference space. Pure CPU on immutable inputs: `nonisolated`,
//  called from the snapper's detached task.
//

import CoreGraphics
import Foundation

nonisolated enum ContrailFinder {

    struct Params: Sendable, Equatable {
        /// Half-size of the search window around the prediction, at 1x
        /// zoom. It grows with the zoom like `pickRadius`, so the window
        /// always covers the whole reach and a trail is only "out of
        /// view" where it really leaves the search area.
        var windowHalf: CGFloat = 700
        /// Half-size of the box the local background is averaged over.
        var backgroundHalf: Int = 24
        /// Threshold = max(kSigma · window noise, minContrast) luma levels.
        var kSigma: Float = 5
        var minContrast: Float = 6
        /// Extent along the trail's own axis.
        var minLength: Float = 110
        /// Spread across the axis (standard deviation).
        var maxWidth: Float = 9
        /// Spread across the axis as a share of the length: a bent or
        /// branching shape is not a contrail.
        var maxBend: Float = 0.035
        /// A dark line (a wire, a roof's shadow line) pulls its local
        /// background down, which leaves a faint bright band along each
        /// side of it: long, thin and straight, like a contrail. Those
        /// bands sit right beside something much darker than they are
        /// bright. Look this far to each side of the trail (the band is as
        /// wide as the background box), and reject it when more than this
        /// share of it has such a neighbour.
        var neighbourReach: Int = 26
        var maxDarkNeighbourShare: Float = 0.5
        /// Share of the length, at each end, that the two ends are
        /// compared over.
        var endFraction: Float = 0.2
        /// An end this close to the window edge ran out of view.
        var border: CGFloat = 6
        /// Half-size of the open-sky box at an end, and the largest share
        /// of above-threshold pixels allowed in the part of it that lies
        /// beyond the end. That part starts one background box past the
        /// tip, so neither the plane itself nor the dip the bright trail
        /// puts in its own local background counts against it.
        var clutterHalf: Int = 60
        var maxClutter: Float = 0.03
        /// The plane's end must be this much brighter than the other.
        var headRatio: Float = 1.25
        /// The plane's end may be at most this much wider than the other.
        var headWidthSlack: Float = 1.1
        /// The plane's end must be at least this share of the whole
        /// trail's brightness. A trail whose plane has left the frame
        /// still has an end in view, but it is the old, faded one.
        var minHeadBrightnessShare: Float = 0.7
        /// Farthest an answer may be from the prediction, at 1x zoom. It
        /// grows with the zoom up to `maxZoomFactor`, because a compass
        /// error is an angle. Wide on purpose: AIH2821's compass was off
        /// by about 20°, which is 390 px at 1x.
        var pickRadius: CGFloat = 450
        var maxZoomFactor: CGFloat = 3
        /// A second end closer than this multiple of the nearest end's
        /// distance is a rival, unless the two are the same spot.
        var rivalDistanceRatio: CGFloat = 2
        var sameSpot: CGFloat = 30

        static let `default` = Params()
    }

    /// Below this a plane does not leave a contrail. They form in air
    /// colder than about −40 °C, which in practice is above 8 km; the
    /// margin allows for a cold day.
    static let minAltitudeMeters: Double = 7000

    /// Whether a target at this altitude can be drawing a contrail.
    static func isPlausible(altitudeMeters: Double?) -> Bool {
        guard let altitudeMeters else { return false }
        return altitudeMeters >= minAltitudeMeters
    }

    /// Why the stage gave no answer. Raw values go into the catch's
    /// diagnostics blob.
    enum Abstain: String, Sendable, Equatable {
        case unreadable
        /// No trail with a usable end.
        case noTrail = "no_trail"
        case tooFar = "too_far"
        case rival
    }

    /// One end of a trail, in window pixels.
    struct End: Sendable, Equatable {
        var point: CGPoint
        /// 90th-percentile contrast over the end's share of the trail.
        var brightness: Float
        /// Spread across the axis over the same share.
        var width: Float
        var atBorder: Bool
        /// Above-threshold share of the half-box beyond the end.
        var clutter: Float
    }

    struct Trail: Sendable, Equatable {
        var length: Float
        var width: Float
        /// 90th-percentile contrast over the whole trail.
        var brightness: Float = 0
        var ends: [End]
    }

    struct Search: Sendable, Equatable {
        /// The plane's end of the trail, in native photo pixels.
        var point: CGPoint?
        var abstain: Abstain?

        static let unreadable = Search(point: nil, abstain: .unreadable)
    }

    /// Full pipeline on an upright photo.
    static func search(
        in cgImage: CGImage,
        predictedPhotoPoint predicted: CGPoint,
        zoom: CGFloat = 1,
        params p: Params = .default
    ) -> Search {
        let photoW = CGFloat(cgImage.width), photoH = CGFloat(cgImage.height)
        guard photoW > 0, photoH > 0, predicted.x.isFinite, predicted.y.isFinite
        else { return .unreadable }
        let ratio = min(1, CatchPhotoSnapper.referenceWidthPixels / photoW)
        let workW = (photoW * ratio).rounded(), workH = (photoH * ratio).rounded()
        let px = (predicted.x * ratio).rounded(.towardZero)
        let py = (predicted.y * ratio).rounded(.towardZero)
        let zoomFactor = zoom.isFinite ? min(max(1, zoom), p.maxZoomFactor) : 1
        let reach = (p.windowHalf * zoomFactor).rounded()
        let x0 = max(0, px - reach), x1 = min(workW, px + reach)
        let y0 = max(0, py - reach), y1 = min(workH, py + reach)
        // Floating point first: a prediction far outside the photo makes
        // these negative, and converting that to Int would trap.
        guard x1 - x0 >= 32, y1 - y0 >= 32 else { return .unreadable }
        let w = Int(x1 - x0), h = Int(y1 - y0)
        guard let luma = SkySpeckFinder.lumaWindow(
            of: cgImage,
            nativeRect: CGRect(x: x0 / ratio, y: y0 / ratio,
                               width: CGFloat(w) / ratio, height: CGFloat(h) / ratio),
            width: w, height: h
        ) else { return .unreadable }

        let inWindow = CGPoint(x: predicted.x * ratio - x0, y: predicted.y * ratio - y0)
        let found = trails(luma: luma, width: w, height: h, params: p)
        let decision = choose(from: found, predicted: inWindow,
                              radius: p.pickRadius * zoomFactor, params: p)
        var native: CGPoint?
        if let point = decision.point {
            native = CGPoint(x: (point.x + x0) / ratio, y: (point.y + y0) / ratio)
        }
        return Search(point: native, abstain: decision.abstain)
    }

    // MARK: - Core (pure, buffer in → trails out)

    /// Every long, thin, straight bright streak in the window.
    static func trails(luma: [Float], width w: Int, height h: Int,
                       params p: Params = .default) -> [Trail] {
        guard w >= 32, h >= 32, luma.count == w * h else { return [] }
        let n = w * h
        let half = p.backgroundHalf

        // 1. Contrast against the local background, and its histogram.
        var diff = [Float](repeating: 0, count: n)
        var histogram = [Int](repeating: 0, count: 1024)
        do {
            let sums = SkySpeckFinder.Integral(luma, width: w, height: h)
            luma.withUnsafeBufferPointer { src in
                diff.withUnsafeMutableBufferPointer { out in
                    histogram.withUnsafeMutableBufferPointer { hist in
                        for y in 0..<h {
                            for x in 0..<w {
                                let d = src[y * w + x] - sums.mean(x: x, y: y, half: half)
                                out[y * w + x] = d
                                let bin = Int((d < 0 ? -d : d) * 4)
                                hist[bin > 1023 ? 1023 : bin] += 1
                            }
                        }
                    }
                }
            }
        }

        // 2. Robust noise level → threshold.
        var seen = 0
        var medianBin = 0
        for bin in 0..<1024 {
            seen += histogram[bin]
            if seen * 2 >= n { medianBin = bin; break }
        }
        let sigma = 1.4826 * (Float(medianBin) + 0.5) / 4 + 0.5
        let threshold = max(p.kSigma * sigma, p.minContrast)

        // 3. Bright connected components (8-neighbour). `state`: 1 =
        //    bright and unclaimed, 2 = claimed. A contrail is brighter
        //    than the sky behind it; dark lines are wires.
        var state = [UInt8](repeating: 0, count: n)
        for i in 0..<n where diff[i] >= threshold { state[i] = 1 }
        var out: [Trail] = []
        var stack: [Int] = []
        var pixels: [Int] = []
        for start in 0..<n where state[start] == 1 {
            state[start] = 2
            stack.append(start)
            pixels.removeAll(keepingCapacity: true)
            var minX = w, maxX = 0, minY = h, maxY = 0
            state.withUnsafeMutableBufferPointer { s in
                while let i = stack.popLast() {
                    pixels.append(i)
                    let x = i % w, y = i / w
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                    for ny in max(0, y - 1)...min(h - 1, y + 1) {
                        for nx in max(0, x - 1)...min(w - 1, x + 1) {
                            let j = ny * w + nx
                            if s[j] == 1 {
                                s[j] = 2
                                stack.append(j)
                            }
                        }
                    }
                }
            }
            let diagonal = hypot(Float(maxX - minX + 1), Float(maxY - minY + 1))
            guard diagonal >= p.minLength else { continue }
            if let trail = measure(pixels: pixels, diff: diff, threshold: threshold,
                                   width: w, height: h, params: p) {
                out.append(trail)
            }
        }
        return out
    }

    /// Fits the component's long axis and measures it and its two ends.
    /// Nil when it is too short, too wide or not straight.
    private static func measure(
        pixels: [Int], diff: [Float], threshold: Float,
        width w: Int, height h: Int, params p: Params
    ) -> Trail? {
        let count = Double(pixels.count)
        var meanX = 0.0, meanY = 0.0
        for i in pixels { meanX += Double(i % w); meanY += Double(i / w) }
        meanX /= count; meanY /= count
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for i in pixels {
            let dx = Double(i % w) - meanX, dy = Double(i / w) - meanY
            sxx += dx * dx; syy += dy * dy; sxy += dx * dy
        }
        sxx /= count; syy /= count; sxy /= count
        let angle = 0.5 * atan2(2 * sxy, sxx - syy)
        let ux = cos(angle), uy = sin(angle)

        // Position along (`along`) and across (`across`) the axis.
        var along = [Double](repeating: 0, count: pixels.count)
        var across = [Double](repeating: 0, count: pixels.count)
        var minAlong = Double.infinity, maxAlong = -Double.infinity
        var acrossSquares = 0.0
        for (k, i) in pixels.enumerated() {
            let dx = Double(i % w) - meanX, dy = Double(i / w) - meanY
            let t = dx * ux + dy * uy, s = -dx * uy + dy * ux
            along[k] = t; across[k] = s
            minAlong = min(minAlong, t); maxAlong = max(maxAlong, t)
            acrossSquares += s * s
        }
        let length = Float(maxAlong - minAlong)
        let spread = Float((acrossSquares / count).squareRoot())
        guard length >= p.minLength, spread <= p.maxWidth,
              spread / length <= p.maxBend else { return nil }

        // Not the bright fringe of a dark line (see `neighbourReach`).
        // Every fourth pixel is plenty for a share.
        var sampled = 0, darkBeside = 0
        for k in Swift.stride(from: 0, to: pixels.count, by: 4) {
            let i = pixels[k]
            let x = Double(i % w), y = Double(i / w)
            var darkest: Float = 0
            for step in Swift.stride(from: 2, through: max(2, p.neighbourReach), by: 2) {
                for side in [-1.0, 1.0] {
                    let nx = Int((x - uy * Double(step) * side).rounded())
                    let ny = Int((y + ux * Double(step) * side).rounded())
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    darkest = min(darkest, diff[ny * w + nx])
                }
            }
            sampled += 1
            if -darkest > diff[i] { darkBeside += 1 }
        }
        guard Float(darkBeside) <= p.maxDarkNeighbourShare * Float(sampled) else { return nil }

        var ends: [End] = []
        for sign in [-1.0, 1.0] {
            let tip = sign < 0 ? -minAlong : maxAlong
            let reach = Double(p.endFraction * length)
            var tipX = 0.0, tipY = 0.0, tipCount = 0.0
            var contrasts: [Float] = []
            var sum = 0.0, squares = 0.0
            for (k, i) in pixels.enumerated() {
                let t = along[k] * sign
                if t >= tip - 3 {
                    tipX += Double(i % w); tipY += Double(i / w); tipCount += 1
                }
                if t >= tip - reach {
                    contrasts.append(diff[i])
                    sum += across[k]; squares += across[k] * across[k]
                }
            }
            guard tipCount > 0, !contrasts.isEmpty else { return nil }
            let ex = tipX / tipCount, ey = tipY / tipCount
            contrasts.sort()
            let brightness = contrasts[min(contrasts.count - 1,
                                           Int(Double(contrasts.count - 1) * 0.9 + 0.5))]
            let m = Double(contrasts.count)
            let endWidth = Float(max(0, squares / m - (sum / m) * (sum / m)).squareRoot())
            let border = Double(p.border)
            let atBorder = ex < border || ey < border
                || ex > Double(w - 1) - border || ey > Double(h - 1) - border

            // Open sky beyond the end: other structure (either polarity)
            // in the part of the box that lies past the tip.
            let aheadStart = Double(p.backgroundHalf + 2)
            let cx0 = max(0, Int(ex) - p.clutterHalf), cx1 = min(w, Int(ex) + p.clutterHalf + 1)
            let cy0 = max(0, Int(ey) - p.clutterHalf), cy1 = min(h, Int(ey) + p.clutterHalf + 1)
            var ahead = 0, busy = 0
            for y in cy0..<cy1 {
                for x in cx0..<cx1
                where ((Double(x) - ex) * ux + (Double(y) - ey) * uy) * sign > aheadStart {
                    ahead += 1
                    if abs(diff[y * w + x]) >= threshold { busy += 1 }
                }
            }
            let side = 2 * p.clutterHalf + 1
            // Too little of the box is beyond the end (it sits on the
            // window edge): nothing to judge, so treat it as blocked.
            let clutter = ahead * 8 < side * side ? 1 : Float(busy) / Float(max(1, ahead))
            ends.append(End(point: CGPoint(x: ex, y: ey), brightness: brightness,
                            width: endWidth, atBorder: atBorder, clutter: clutter))
        }
        var all = pixels.map { diff[$0] }
        all.sort()
        let overall = all[min(all.count - 1, Int(Double(all.count - 1) * 0.9 + 0.5))]
        return Trail(length: length, width: spread, brightness: overall, ends: ends)
    }

    /// The plane's end of one trail, or nil when it can't be told.
    static func head(of trail: Trail, params p: Params = .default) -> End? {
        guard trail.ends.count == 2 else { return nil }
        let a = trail.ends[0], b = trail.ends[1]
        let candidate: End
        if a.atBorder && b.atBorder {
            return nil
        } else if a.atBorder != b.atBorder {
            candidate = a.atBorder ? b : a
        } else {
            let (bright, dim) = a.brightness >= b.brightness ? (a, b) : (b, a)
            guard bright.brightness >= p.headRatio * dim.brightness,
                  bright.width <= p.headWidthSlack * dim.width else { return nil }
            candidate = bright
        }
        guard candidate.brightness >= p.minHeadBrightnessShare * trail.brightness
        else { return nil }
        return candidate.clutter <= p.maxClutter ? candidate : nil
    }

    /// The scene-level decision: the nearest plane end, if it is close
    /// enough and has no rival. Points are window pixels.
    static func choose(
        from trails: [Trail], predicted: CGPoint, radius: CGFloat,
        params p: Params = .default
    ) -> (point: CGPoint?, abstain: Abstain?) {
        let heads = trails.compactMap { head(of: $0, params: p)?.point }
            .map { (point: $0, distance: hypot($0.x - predicted.x, $0.y - predicted.y)) }
            .sorted { $0.distance < $1.distance }
        guard let best = heads.first else { return (nil, .noTrail) }
        guard best.distance <= radius else { return (nil, .tooFar) }
        if heads.count >= 2 {
            let next = heads[1]
            let apart = hypot(next.point.x - best.point.x, next.point.y - best.point.y)
            // A second end that is itself out of reach is no rival.
            if next.distance <= radius,
               next.distance < p.rivalDistanceRatio * best.distance, apart > p.sameSpot {
                return (nil, .rival)
            }
        }
        return (best.point, nil)
    }
}
