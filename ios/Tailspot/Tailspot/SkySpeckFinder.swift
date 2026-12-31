//
//  SkySpeckFinder.swift
//  Tailspot
//
//  Second stage of the catch-photo bracket snap, for planes too small for
//  the YOLOX detector. Most catches are a distant plane: a speck a few
//  pixels wide on clean sky, well under the detector's ~15–20 px floor, so
//  the detector finds nothing and the bracket stays on the geometric
//  prediction (often visibly off the plane). A person finds those planes
//  instantly because nothing else is there. This does the same thing with
//  classic image processing: look near the prediction for ONE small,
//  isolated, high-contrast blob on a smooth background.
//
//  It is deliberately picky. It answers only when
//    - the blob stands far above the local noise (`minLocalSNR`),
//    - its surroundings are smooth, i.e. sky and not foliage, buildings
//      or textured cloud (`maxLocalNoise`, `maxClutter`),
//    - it is isolated, not the tip of a pole or wire (`maxNearRatio`),
//      and stays small when the threshold is halved (`maxGrowArea`),
//    - it is small (`maxSideRef`), and
//    - it clearly beats every other surviving blob (`dominance`).
//  Otherwise it returns nil and the bracket stays on the prediction, as
//  before. It never runs when the detector found a plane.
//
//  Tuned and validated offline on Noah's labeled catch photos (2026-11
//  eval; see tools/visual-confirmation/EVAL-2026-11.md). The eval ran on
//  SAVED photos (long side capped at 3072), so `find(in:)` works at that
//  same resolution: the constants transfer directly, and the full 12 MP
//  window never has to be scanned.
//
//  All lengths are in 1080-px reference space, like CatchPhotoSnapper,
//  and scale by workingWidth / 1080.
//
//  Pure CPU work on immutable inputs: `nonisolated`, called from the
//  snapper's detached task.
//

import CoreGraphics
import Foundation

nonisolated enum SkySpeckFinder {

    struct Params: Sendable, Equatable {
        /// Window radius around the prediction (reference px). Also the
        /// area the noise estimate is taken over.
        var windowRadiusRef: CGFloat = 300
        /// A speck farther than this from the prediction is never picked.
        /// Smaller than the detector's 300: with no shape evidence, a far
        /// blob is more likely a different object.
        var pickRadiusRef: CGFloat = 180
        /// Half-size of the box the local background is averaged over.
        var backgroundHalfRef: CGFloat = 24
        /// Threshold = max(kSigma · window noise, minContrast) luma levels.
        var kSigma: Float = 6
        var minContrast: Float = 10
        /// Blob bounding-box side cap and area floor.
        var maxSideRef: CGFloat = 40
        var minAreaRef: CGFloat = 2
        /// Half-size of the surroundings box (smoothness + clutter).
        var clutterHalfRef: CGFloat = 40
        /// Max share of OTHER above-threshold pixels in that box.
        var maxClutter: Float = 0.02
        /// Half-size of the isolation box.
        var nearHalfRef: CGFloat = 20
        /// Other above-threshold pixels in the isolation box, as a share
        /// of the blob's own area.
        var maxNearRatio: Float = 0.5
        /// Long-side / short-side cap: a thin streak is a wire or a
        /// contrail fragment, not a plane (planes measured ≤ 4.5).
        var maxAspect: Float = 5
        /// Growth test: re-grow the blob at `growFraction` of the
        /// threshold. A plane on sky barely grows (≤ 4.3× in the eval);
        /// a fragment of a wire, twig or pole joins the structure it
        /// belongs to and blows past these caps.
        var growFraction: Float = 0.5
        var maxGrowSideRef: CGFloat = 60
        var maxGrowArea: Float = 6
        /// Peak contrast over local noise.
        var minLocalSNR: Float = 14
        /// Local noise ceiling (luma levels): above this it isn't sky.
        var maxLocalNoise: Float = 8
        /// The best blob must beat the runner-up's score by this factor.
        var dominance: Float = 2
        /// More surviving blobs than this means a busy scene: abstain.
        var maxCandidates: Int = 6
        /// Sky-brightness gate, used by the zoom reach only (0 = off).
        /// The blob's local background must be at least this share of
        /// the window's bright level (`Speck.skyRatio`). A wide window
        /// takes in car bodies and walls, which are smooth like sky but
        /// much darker than it.
        var minSkyRatio: Float = 0

        static let `default` = Params()

        /// Zoom below this searches only the standard radius.
        static let zoomReachMinZoom: CGFloat = 1.15
        /// The radii stop growing past this zoom.
        static let zoomReachMaxFactor: CGFloat = 3

        /// The wider second look for a zoomed-in catch. The snapper runs
        /// it only after the standard search and the contrail stage found
        /// nothing, so a catch never loses a snap it had. A compass error
        /// is an angle, so the same error puts the plane `zoom` times as
        /// many pixels from the prediction: UAL1970 on 2026-12-12 sat 273
        /// ref px out at 2.14x, which is 128 at 1x. Both radii scale with
        /// the zoom (up to `zoomReachMaxFactor`), and the sky-brightness
        /// gate pays for the extra area.
        /// Nil when the zoom is too low to change anything.
        func zoomReach(zoom: CGFloat) -> Params? {
            guard zoom.isFinite, zoom >= Self.zoomReachMinZoom else { return nil }
            let k = min(zoom, Self.zoomReachMaxFactor)
            var p = self
            // The window keeps its 300:180 proportion to the pick radius.
            // A tighter one (pick radius + 60) was tried to save memory
            // and picked worse: with less sky around it the search lost
            // the rivals and noise level that made it abstain on a row of
            // reflections and a windshield mark (2026-12 replay).
            p.windowRadiusRef *= k
            p.pickRadiusRef *= k
            p.minSkyRatio = 0.6
            return p
        }
    }

    struct Speck: Sendable, Equatable {
        /// Centroid in window pixels (top-left origin).
        var center: CGPoint
        var width: Int
        var height: Int
        var area: Int
        var peak: Float
        var localNoise: Float
        var localSNR: Float
        var clutter: Float
        var nearRatio: Float
        var distance: CGFloat
        var score: Float
        /// Local background luma over the window's 90th-percentile
        /// background luma: near 1 on open sky, low on a dark surface.
        var skyRatio: Float = 1
    }

    /// Why the stage gave no answer. Raw values go into the catch's
    /// diagnostics blob and the `catch_photo_snap.speck_reason` property.
    enum Abstain: String, Sendable, Equatable {
        /// The window could not be read (degenerate size, bad prediction).
        case unreadable
        /// No blob passed the per-blob gates; `Rejections` says which.
        case noCandidate = "no_candidate"
        /// The strongest blob is past the pick radius.
        case tooFar = "too_far"
        /// The strongest blob sits on a textured background.
        case notSky = "not_sky"
        /// The strongest blob has neighbours (pole tip, wire, cluster).
        case notIsolated = "not_isolated"
        /// The strongest blob does not stand far enough above the noise.
        case weak
        /// Too many blobs survive: a busy scene.
        case busy
        /// A runner-up scores too close to the best blob.
        case rival
    }

    /// How many blobs each per-blob gate dropped, in the order the gates
    /// run. Counting only: the gates decide exactly as they did before.
    struct Rejections: Sendable, Equatable {
        var small = 0
        var big = 0
        var streak = 0
        var outside = 0
        var clutter = 0
        var grew = 0

        /// The non-zero counts, keyed for the diagnostics blob.
        var nonZero: [String: Int] {
            [("small", small), ("big", big), ("streak", streak),
             ("outside", outside), ("clutter", clutter), ("grew", grew)]
                .reduce(into: [:]) { if $1.1 > 0 { $0[$1.0] = $1.1 } }
        }
    }

    /// One run of the stage: the answer, or why there is none.
    struct Search: Sendable, Equatable {
        /// The speck's center in native photo pixels.
        var point: CGPoint?
        var abstain: Abstain?
        var rejections = Rejections()

        static let unreadable = Search(point: nil, abstain: .unreadable)
    }

    /// Photos are searched at the resolution they are saved at (see header).
    static func workingRatio(photoSize: CGSize) -> CGFloat {
        let saved = CatchPhotoComposer.savedPhotoSize(for: photoSize)
        return photoSize.width > 0 ? saved.width / photoSize.width : 1
    }

    /// Full pipeline on an upright photo: returns the speck's center in
    /// native photo pixels, or nil when nothing qualifies.
    static func find(
        in cgImage: CGImage,
        predictedPhotoPoint predicted: CGPoint,
        params: Params = .default
    ) -> CGPoint? {
        search(in: cgImage, predictedPhotoPoint: predicted, params: params).point
    }

    /// `find`, plus the reason when it abstains.
    static func search(
        in cgImage: CGImage,
        predictedPhotoPoint predicted: CGPoint,
        params: Params = .default
    ) -> Search {
        let photoSize = CGSize(width: cgImage.width, height: cgImage.height)
        guard photoSize.width > 0, photoSize.height > 0,
              predicted.x.isFinite, predicted.y.isFinite else { return .unreadable }
        let ratio = workingRatio(photoSize: photoSize)
        let workW = (photoSize.width * ratio).rounded()
        let workH = (photoSize.height * ratio).rounded()
        let scale = max(1, workW / CatchPhotoSnapper.referenceWidthPixels)

        // Window in working pixels: search radius plus a margin so the
        // surroundings box of a speck at the radius is fully inside.
        let reach = (params.windowRadiusRef * scale).rounded()
            + (params.clutterHalfRef * scale).rounded()
        let px = (predicted.x * ratio).rounded(.towardZero)
        let py = (predicted.y * ratio).rounded(.towardZero)
        let x0 = max(0, px - reach), x1 = min(workW, px + reach)
        let y0 = max(0, py - reach), y1 = min(workH, py + reach)
        // Compared as floating point first: a prediction far outside the
        // photo makes these differences huge and negative, and converting
        // that to Int would trap.
        guard x1 - x0 >= 16, y1 - y0 >= 16 else { return .unreadable }
        let w = Int(x1 - x0), h = Int(y1 - y0)

        guard let luma = lumaWindow(
            of: cgImage,
            nativeRect: CGRect(x: x0 / ratio, y: y0 / ratio,
                               width: CGFloat(w) / ratio, height: CGFloat(h) / ratio),
            width: w, height: h
        ) else { return .unreadable }

        let inWindow = CGPoint(x: predicted.x * ratio - x0, y: predicted.y * ratio - y0)
        var rejections = Rejections()
        let found = candidates(luma: luma, width: w, height: h, predicted: inWindow,
                               scale: scale, params: params, rejections: &rejections)
        let decision = decide(from: found, scale: scale, params: params)
        return Search(
            point: decision.speck.map {
                CGPoint(x: ($0.center.x + x0) / ratio, y: ($0.center.y + y0) / ratio)
            },
            abstain: decision.abstain,
            rejections: rejections
        )
    }

    /// Rec. 601 luma (0…255) of `nativeRect`, resampled to width × height.
    static func lumaWindow(of cgImage: CGImage, nativeRect: CGRect,
                           width: Int, height: Int) -> [Float]? {
        guard let cropped = cgImage.cropping(to: nativeRect.integral),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = ctx.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var luma = [Float](repeating: 0, count: width * height)
        luma.withUnsafeMutableBufferPointer { out in
            for i in 0..<(width * height) {
                let p = i * 4
                out[i] = 0.299 * Float(bytes[p]) + 0.587 * Float(bytes[p + 1])
                    + 0.114 * Float(bytes[p + 2])
            }
        }
        return luma
    }

    // MARK: - Core (pure, buffer in → specks out)

    /// Every small blob that passes the per-blob gates, best score first.
    /// `predicted` is in window pixels and may lie outside the window.
    static func candidates(
        luma: [Float], width w: Int, height h: Int,
        predicted: CGPoint, scale: CGFloat, params p: Params = .default
    ) -> [Speck] {
        var ignored = Rejections()
        return candidates(luma: luma, width: w, height: h, predicted: predicted,
                          scale: scale, params: p, rejections: &ignored)
    }

    /// `candidates`, also counting what each per-blob gate dropped.
    static func candidates(
        luma: [Float], width w: Int, height h: Int,
        predicted: CGPoint, scale: CGFloat, params p: Params,
        rejections: inout Rejections
    ) -> [Speck] {
        guard w >= 16, h >= 16, luma.count == w * h else { return [] }
        let n = w * h
        let half = max(2, roundInt(p.backgroundHalfRef * scale))
        let clutterHalf = max(4, roundInt(p.clutterHalfRef * scale))
        let nearHalf = max(3, roundInt(p.nearHalfRef * scale))

        // The per-pixel passes below run on raw pointers: this is ~1–2 M
        // pixels on the catch path, and checked array access makes an
        // unoptimized Debug build (`bin/deploy --no-optimize`) take seconds.

        // 1. Contrast against the local background (box mean, box
        //    clamped to the window), and its histogram.
        var diff = [Float](repeating: 0, count: n)
        var histogram = [Int](repeating: 0, count: 1024)
        // Background (box-mean) luma, whole levels: its 90th percentile
        // is the window's "bright sky" level for `skyRatio`.
        var backgroundHistogram = [Int](repeating: 0, count: 256)
        let stride = w + 1
        // Scoped: this table is ~8 bytes a pixel and only this pass reads it.
        do {
            let lumaSums = Integral(luma, width: w, height: h)
            // Column bounds are the same for every row: compute them once
            // so the inner loop has no generic min/max calls.
            let left = (0..<w).map { max(0, $0 - half) }
            let right = (0..<w).map { min(w, $0 + half + 1) }
            luma.withUnsafeBufferPointer { src in
                lumaSums.table.withUnsafeBufferPointer { t in
                    diff.withUnsafeMutableBufferPointer { out in
                        histogram.withUnsafeMutableBufferPointer { hist in
                          backgroundHistogram.withUnsafeMutableBufferPointer { bgHist in
                            left.withUnsafeBufferPointer { lo in
                                right.withUnsafeBufferPointer { hi in
                                    for y in 0..<h {
                                        let y0 = max(0, y - half), y1 = min(h, y + half + 1)
                                        let top = y0 * stride, bottom = y1 * stride
                                        let rows = Float(y1 - y0)
                                        let rowStart = y * w
                                        for x in 0..<w {
                                            let x0 = lo[x], x1 = hi[x]
                                            let sum = t[bottom + x1] - t[top + x1]
                                                - t[bottom + x0] + t[top + x0]
                                            let background = Float(sum) / (Float(x1 - x0) * rows)
                                            let level = Int(background)
                                            bgHist[level < 0 ? 0 : (level > 255 ? 255 : level)] += 1
                                            let d = src[rowStart + x] - background
                                            out[rowStart + x] = d
                                            let bin = Int((d < 0 ? -d : d) * 4)
                                            hist[bin > 1023 ? 1023 : bin] += 1
                                        }
                                    }
                                }
                            }
                          }
                        }
                    }
                }
            }
        }
        var brightLevel: Float = 1
        var seenBackground = 0
        for level in 0..<256 {
            seenBackground += backgroundHistogram[level]
            if seenBackground * 10 >= n * 9 { brightLevel = Float(max(1, level)); break }
        }

        // 2. Robust noise level of the window (median |contrast|, in
        //    quarter-level bins) → threshold.
        var seen = 0
        var medianBin = 0
        for bin in 0..<1024 {
            seen += histogram[bin]
            if seen * 2 >= n { medianBin = bin; break }
        }
        let sigma = 1.4826 * (Float(medianBin) + 0.5) / 4 + 0.5
        let threshold = max(p.kSigma * sigma, p.minContrast)

        // 3. Mask + the two box statistics the gates read.
        var mask = [Float](repeating: 0, count: n)
        var clipped = [Float](repeating: 0, count: n)
        diff.withUnsafeBufferPointer { d in
            mask.withUnsafeMutableBufferPointer { m in
                clipped.withUnsafeMutableBufferPointer { c in
                    for i in 0..<n {
                        let v = d[i]
                        let a = v < 0 ? -v : v
                        if a >= threshold { m[i] = 1 }
                        c[i] = a < threshold ? a : threshold
                    }
                }
            }
        }
        let maskSums = Integral(mask, width: w, height: h)
        let noiseSums = Integral(clipped, width: w, height: h)

        // 4. Connected components (8-neighbour), gated one by one.
        let pickRadius = p.windowRadiusRef * scale
        let maxSide = p.maxSideRef * scale
        let minArea = p.minAreaRef * scale * scale
        // `mask` doubles as the visited map: a pixel is set to 2 once
        // claimed. (Its box sums were taken above, before this pass.)
        var stack: [Int] = []
        var out: [Speck] = []
        let lowThreshold = p.growFraction * threshold
        let maxGrowSide = Int((p.maxGrowSideRef * scale).rounded(.down))
        var grownStamp = [Int32](repeating: 0, count: n)
        var stamp: Int32 = 0
        for start in 0..<n where mask[start] == 1 {
            mask[start] = 2
            stack.append(start)
            var area = 0
            var minX = w, maxX = 0, minY = h, maxY = 0
            var sumX = 0.0, sumY = 0.0
            var peak: Float = 0
            mask.withUnsafeMutableBufferPointer { m in
                diff.withUnsafeBufferPointer { d in
                    while let i = stack.popLast() {
                        let x = i % w, y = i / w
                        area += 1
                        sumX += Double(x); sumY += Double(y)
                        minX = min(minX, x); maxX = max(maxX, x)
                        minY = min(minY, y); maxY = max(maxY, y)
                        peak = max(peak, abs(d[i]))
                        for ny in max(0, y - 1)...min(h - 1, y + 1) {
                            for nx in max(0, x - 1)...min(w - 1, x + 1) {
                                let j = ny * w + nx
                                if m[j] == 1 {
                                    m[j] = 2
                                    stack.append(j)
                                }
                            }
                        }
                    }
                }
            }
            let bw = maxX - minX + 1, bh = maxY - minY + 1
            guard CGFloat(area) >= minArea else { rejections.small += 1; continue }
            guard CGFloat(max(bw, bh)) <= maxSide else { rejections.big += 1; continue }
            guard Float(max(bw, bh)) <= p.maxAspect * Float(min(bw, bh)) else {
                rejections.streak += 1
                continue
            }
            let cx = sumX / Double(area), cy = sumY / Double(area)
            let distance = hypot(CGFloat(cx) - predicted.x, CGFloat(cy) - predicted.y)
            guard distance <= pickRadius else { rejections.outside += 1; continue }
            let ix = min(w - 1, max(0, roundInt(CGFloat(cx))))
            let iy = min(h - 1, max(0, roundInt(CGFloat(cy))))

            let box = maskSums.sum(x: ix, y: iy, half: clutterHalf)
            let clutter = max(0, box.sum - Float(area)) / Float(box.count)
            guard clutter <= p.maxClutter else { rejections.clutter += 1; continue }
            let nearBox = maskSums.sum(x: ix, y: iy, half: nearHalf)
            let nearRatio = max(0, nearBox.sum - Float(area)) / Float(area)
            let localNoise = 1.2533 * noiseSums.mean(x: ix, y: iy, half: clutterHalf) + 0.5
            let localSNR = peak / localNoise
            // Growth test (see Params): flood from this blob over the
            // low-threshold mask, bailing out the moment it is too big.
            stamp += 1
            let areaCap = Int(p.maxGrowArea * Float(area))
            var grown = 0
            var gMinX = w, gMaxX = 0, gMinY = h, gMaxY = 0
            var staysSmall = true
            stack.removeAll(keepingCapacity: true)
            stack.append(start)
            grownStamp[start] = stamp
            grownStamp.withUnsafeMutableBufferPointer { g in
                diff.withUnsafeBufferPointer { d in
                    while let i = stack.popLast() {
                        let x = i % w, y = i / w
                        grown += 1
                        gMinX = min(gMinX, x); gMaxX = max(gMaxX, x)
                        gMinY = min(gMinY, y); gMaxY = max(gMaxY, y)
                        if grown > areaCap
                            || max(gMaxX - gMinX, gMaxY - gMinY) + 1 > maxGrowSide {
                            staysSmall = false
                            break
                        }
                        for ny in max(0, y - 1)...min(h - 1, y + 1) {
                            for nx in max(0, x - 1)...min(w - 1, x + 1) {
                                let j = ny * w + nx
                                if g[j] != stamp && abs(d[j]) >= lowThreshold {
                                    g[j] = stamp
                                    stack.append(j)
                                }
                            }
                        }
                    }
                }
            }
            stack.removeAll(keepingCapacity: true)
            guard staysSmall else { rejections.grew += 1; continue }
            let score = peak / sigma * Float(area).squareRoot() / Float(scale)
            // The blob's own background: its centre luma minus its contrast.
            let centre = iy * w + ix
            let skyRatio = (luma[centre] - diff[centre]) / brightLevel
            out.append(Speck(
                center: CGPoint(x: cx, y: cy), width: bw, height: bh, area: area,
                peak: peak, localNoise: localNoise, localSNR: localSNR,
                clutter: clutter, nearRatio: nearRatio, distance: distance, score: score,
                skyRatio: skyRatio
            ))
        }
        return out.sorted { $0.score > $1.score }
    }

    /// The scene-level decision: gate, then demand one clear winner.
    static func pick(from candidates: [Speck], scale: CGFloat,
                     params p: Params = .default) -> Speck? {
        decide(from: candidates, scale: scale, params: p).speck
    }

    /// `pick`, plus the reason when there is no winner. When no blob
    /// passes the scene gates, the reason is the first gate the
    /// strongest blob fails.
    static func decide(from candidates: [Speck], scale: CGFloat,
                       params p: Params = .default) -> (speck: Speck?, abstain: Abstain?) {
        guard let strongest = candidates.first else { return (nil, .noCandidate) }
        let radius = p.pickRadiusRef * scale
        let gated = candidates.filter {
            $0.localSNR >= p.minLocalSNR && $0.localNoise <= p.maxLocalNoise
                && $0.nearRatio <= p.maxNearRatio
                && $0.distance <= radius
                && $0.skyRatio >= p.minSkyRatio
        }
        guard let best = gated.first else {
            if strongest.distance > radius { return (nil, .tooFar) }
            if strongest.localNoise > p.maxLocalNoise { return (nil, .notSky) }
            if strongest.nearRatio > p.maxNearRatio { return (nil, .notIsolated) }
            if strongest.skyRatio < p.minSkyRatio { return (nil, .notSky) }
            return (nil, .weak)
        }
        guard gated.count <= p.maxCandidates else { return (nil, .busy) }
        if gated.count >= 2, best.score < p.dominance * gated[1].score { return (nil, .rival) }
        return (best, nil)
    }

    static func roundInt(_ v: CGFloat) -> Int { Int((v + 0.5).rounded(.down)) }

    /// Summed-area table: box sums in O(1), boxes clamped to the buffer.
    struct Integral {
        let w: Int
        let h: Int
        var table: [Double]

        init(_ values: [Float], width: Int, height: Int) {
            w = width; h = height
            table = [Double](repeating: 0, count: (width + 1) * (height + 1))
            let stride = width + 1
            values.withUnsafeBufferPointer { src in
                table.withUnsafeMutableBufferPointer { t in
                    for y in 0..<height {
                        var row = 0.0
                        let above = y * stride + 1, here = (y + 1) * stride + 1
                        for x in 0..<width {
                            row += Double(src[y * width + x])
                            t[here + x] = t[above + x] + row
                        }
                    }
                }
            }
        }

        func sum(x: Int, y: Int, half: Int) -> (sum: Float, count: Int) {
            let x0 = max(0, x - half), x1 = min(w, x + half + 1)
            let y0 = max(0, y - half), y1 = min(h, y + half + 1)
            let stride = w + 1
            let s = table[y1 * stride + x1] - table[y0 * stride + x1]
                - table[y1 * stride + x0] + table[y0 * stride + x0]
            return (Float(s), (x1 - x0) * (y1 - y0))
        }

        func mean(x: Int, y: Int, half: Int) -> Float {
            let box = sum(x: x, y: y, half: half)
            return box.sum / Float(max(1, box.count))
        }
    }
}
