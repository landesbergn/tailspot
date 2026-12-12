//
//  CatchPhotoSnapper.swift
//  Tailspot
//
//  Snaps the catch-photo bracket onto the plane the camera actually
//  captured. The geometric prediction (GPS + compass + pitch) that places
//  the bracket can be hundreds of pixels off — compass wobble, plus the
//  hand moving during the ~0.2–0.6 s between the catch tap and the
//  shutter. This runs the bundled YOLOX airplane detector over the
//  captured STILL, centered where geometry predicted, and returns the
//  corrected point; no detection → nil and the caller keeps the
//  geometric position (never worse than before).
//
//  Coordinate space: the captured JPEG is stored sensor-landscape with an
//  EXIF orientation tag (verified against real device captures — raw
//  stills are landscape + orientation 6, not upright). `UIImage.cgImage`
//  ignores that tag, so all search math runs on an orientation-normalized
//  UPRIGHT image (`uprightCGImage`), matching the composer's
//  UIImage-oriented space. Skipping this rotates the search space 90°
//  and every coordinate mapping is garbage.
//
//  Design pinned by the 2026-07-05 offline eval over Noah's 79 real catch
//  photos (see PR #106 / the snap-eval review doc), which are 1080 px
//  wide. Stills are now captured at the sensor's full photo resolution
//  (~3024 px wide — PR for this change), so the search is
//  resolution-adaptive around that 1080-px reference space:
//    - FINE pass: native-resolution 640 px crops (center + 8-tile ring at
//      ±480 px) around the prediction. Distant planes sit near the
//      detector's ~15–20 px floor at 1080 px; at native 12 MP the same
//      planes are ~3× larger, i.e. squarely detectable. Distance gates
//      scale by photoWidth / 1080.
//    - COARSE pass (only when the photo is meaningfully wider than the
//      1080 reference AND the fine pass found nothing): downscale the
//      whole photo to 1080 wide and run ONE 640 px crop centered on the
//      prediction. This is the pass that sees planes too big for the
//      fine pass's per-crop size gate. It used to run the full 9-tile
//      ring; since the snap radius came down to 300 px the center crop
//      (±320 px) already holds every center the radius accepts, and in
//      the 2026-12 replay the 8 outer tiles never found a plane the
//      center crop missed (see `coarseSearchCenters`). A coarse hit is
//      then REFINED with one native crop at the hit so the returned
//      center is native-precise; if the native crop can't confirm (e.g.
//      a big plane exceeding the per-crop size gate), the coarse center
//      itself is returned — it already passed the calibrated gates.
//    - Gates per crop: confidence ≥ 0.25 (tuned on the labeled corpus —
//      see `confidenceFloor`), box side ≤ ⅓ crop (kills the giant-FP
//      class), snap radius ≤ 300 reference px (tightened from 700 by the
//      2026-08-27 eval — see `maxSnapRadiusPixels`).
//    - Choose the detection NEAREST the prediction, not the most
//      confident — at airports several real planes can be in frame.
//    - SPECK pass (only when both detector passes found nothing): most
//      catches are a distant plane a few px wide, under the detector's
//      floor. `SkySpeckFinder` looks near the prediction for one small,
//      isolated, high-contrast blob on smooth sky and abstains otherwise
//      (2026-11 eval). A speck snap moves the bracket but is NOT detector
//      evidence: `Snap.source` keeps the two apart so the L4 gate still
//      reads only what the model saw.
//
//  Known limitation (verified in the eval, accepted): at an airport with
//  background aircraft in view, the nearest detection can be a parked
//  plane rather than the caught one.
//
//  Cost: the model passes are nearly all of it (2026-12 profile: one pass
//  ≈ 28 ms on a Mac, decode + upright redraw ≈ 50 ms, the coarse
//  downscale ≈ 23 ms, the speck stage ≈ 17 ms). A miss costs 9 fine
//  passes + 1 coarse pass. A multi-plane press decodes the JPEG and
//  builds the coarse image once and shares them (`snapOutcomes`).
//
//  Threading: everything here is pure CPU/ANE work on immutable inputs —
//  `nonisolated`, called from a detached task off the MainActor catch
//  path. Inputs (Data / CGPoint / CGSize) are Sendable so the detached
//  closure captures cleanly under Swift 6 isolation checking.
//

import CoreGraphics
import Foundation
import UIKit

nonisolated enum CatchPhotoSnapper {

    /// Gates — see the eval rationale in the header. The floor was tuned
    /// against Noah's hand-labeled corpus (2026-07-07, 65 photos): every
    /// reachable labeled plane down to 0.25 is real, the none/unsure
    /// photos produce zero candidates even at 0.20, and all 14 verified
    /// snaps choose the same detection at 0.25 as at 0.45. 0.25 gains 5
    /// correct snaps over 0.45 on that corpus at zero measured cost;
    /// margin above 0.20 kept because the negative set is small — revisit
    /// with catch_photo_snap field data.
    static let confidenceFloor: Float = 0.25
    static let maxDetectionSide: CGFloat = CGFloat(AirplaneDetector.inputSide) / 3
    /// Calibrated in 1080-px reference space; scale by
    /// `resolutionScale(photoWidth:)` before comparing native-px distances.
    /// Tightened 700 → 300 by the 2026-08-27 eval over Noah's 285-photo
    /// labeled corpus: every verified-correct snap corrected ≤ 147 screen
    /// pt ≈ 248 ref px (32/32, and those brackets land 1–6 px from the
    /// labeled plane), while every verifiable correction ≥ 207 pt ≈ 350
    /// ref px chose a wrong object (a streetlight head, a bare twig tip, a
    /// parked airport tail). 300 splits the two populations with margin on
    /// both sides. The July 609-px verified correction that justified 700
    /// predates exposure-time re-projection, which now absorbs pose drift
    /// before the detector runs — the trade is deliberate: a geometry
    /// error beyond 300 ref px stays uncorrected (those planes are almost
    /// never detectable anyway) in exchange for refusing the
    /// wrong-object snap class prod telemetry shows at 200+ pt.
    static let maxSnapRadiusPixels: CGFloat = 300
    /// Early-exit: a gated hit this close (reference px) from the center
    /// crop is taken without running the ring (the common case — one
    /// model pass). Halved alongside the 700 → 300 radius tightening to
    /// keep the same ~½ proportion (early exit only when the hit needs
    /// little correction; farther hits let the ring look for a nearer one).
    static let centerAcceptRadiusPixels: CGFloat = 150
    /// The photo width every distance/radius constant was calibrated
    /// against (the 2026-07-05/07 eval corpus).
    static let referenceWidthPixels: CGFloat = 1080
    /// Photos at most this factor above the reference width skip the
    /// coarse pass — the fine ring already covers what the 1080 policy
    /// covered, and a downscale that small adds no context.
    static let coarsePassMinScale: CGFloat = 1.3
    /// A coarse hit is refined by one native crop; a native detection
    /// within this many native px of the (upscaled) coarse center is
    /// trusted as the same object. Coarse localization error is a few
    /// coarse px (tens of native px), while a *different* plane is
    /// hundreds away.
    static let refineAcceptRadiusPixels: CGFloat = 150

    /// Ring stride: 640 px tiles at ±480 px offsets overlap 160 px so a
    /// plane on a tile seam is fully inside at least one tile.
    static let ringOffset: CGFloat = 480

    /// One detector for all catches. `static let` is lazily initialized
    /// exactly once, thread-safe by language guarantee; nil when the model
    /// is missing from the bundle (feature silently off).
    private static let detector = AirplaneDetector()

    /// How many times larger than the calibration reference this photo
    /// is. Never below 1 — narrow/legacy photos keep reference behavior.
    static func resolutionScale(photoWidth: CGFloat) -> CGFloat {
        max(1, photoWidth / referenceWidthPixels)
    }

    /// Result of a catch-photo snap attempt, with enough context for the L4
    /// detector gate to reason about it: `screenPoint` is nil both when the
    /// detector saw nothing AND when the search couldn't run at all
    /// (undecodable photo, degenerate sizes) — `searched` separates the two,
    /// and `photoWidthPx` (upright-oriented) feeds the expected-footprint
    /// envelope math.
    struct Snap: Sendable {
        let screenPoint: CGPoint?
        let searched: Bool
        let photoWidthPx: Double?
        /// Which stage produced `screenPoint`; nil when there is none.
        var source: Source? = nil
        /// The prediction the search started from, normalized 0…1 in the
        /// upright photo: the same space as `Catch.photoFocus`. Recorded
        /// so an offline replay can start where the phone did.
        var predictedNormalized: CGPoint? = nil
        /// Why the speck stage gave no answer; nil when it answered or
        /// never ran (the detector snapped, or nothing was searched).
        var speckAbstain: SkySpeckFinder.Abstain? = nil
        /// What the speck stage's per-blob gates dropped, when it ran.
        var speckRejections: SkySpeckFinder.Rejections? = nil
        /// Model passes this target's detector search ran (0 when nothing
        /// was searched). The passes are the cost of a snap, so this is
        /// the number to watch when the search changes.
        var detectorPasses: Int = 0

        /// True only when the YOLOX detector itself saw a plane. A speck
        /// snap corrects the bracket but doesn't count as model evidence.
        var detectorSawPlane: Bool { screenPoint != nil && source == .detector }

        static let notSearched = Snap(screenPoint: nil, searched: false, photoWidthPx: nil)
    }

    /// The stage that found the snap point. Raw values are the
    /// `catch_photo_snap.source` telemetry strings.
    enum Source: String, Sendable {
        case detector
        case speck
    }

    /// Full pipeline for the catch path, one target: see `snapOutcomes`.
    static func snapOutcome(
        jpegData: Data,
        predictedScreen: CGPoint,
        screenSize: CGSize
    ) -> Snap {
        snapOutcomes(jpegData: jpegData, predictedScreens: [predictedScreen],
                     screenSize: screenSize)[0]
    }

    /// Full pipeline for the catch path: decode the captured JPEG,
    /// normalize orientation, then for each target map its predicted
    /// SCREEN position into photo pixels, search, and map the snapped
    /// point back to screen space so the existing
    /// `CatchPhotoComposer.BracketOverlay` API is unchanged. One `Snap`
    /// per prediction, in order.
    ///
    /// The decode, the upright redraw and the coarse downscale depend only
    /// on the photo, so a multi-plane press pays for them once here
    /// instead of once per target. Each target's search is otherwise
    /// independent: the answers equal one `snapOutcome` call per target.
    static func snapOutcomes(
        jpegData: Data,
        predictedScreens: [CGPoint],
        screenSize: CGSize
    ) -> [Snap] {
        guard !predictedScreens.isEmpty else { return [] }
        let notSearched = [Snap](repeating: .notSearched, count: predictedScreens.count)
        guard let image = UIImage(data: jpegData),
              let cgImage = uprightCGImage(from: image) else { return notSearched }
        let photoSize = CGSize(width: cgImage.width, height: cgImage.height)
        guard photoSize.width > 0, photoSize.height > 0,
              screenSize.width > 0, screenSize.height > 0 else { return notSearched }
        let transform = AspectFillTransform(screenSize: screenSize, photoSize: photoSize)
        var coarse = CoarseImage()
        return predictedScreens.map { predictedScreen in
            let predictedPhoto = transform.photoPoint(fromScreenPoint: predictedScreen)
            let found = snapPoint(in: cgImage, predictedPhotoPoint: predictedPhoto,
                                  coarse: &coarse)
            return Snap(
                screenPoint: found.point.map(transform.screenPoint(fromPhotoPoint:)),
                searched: true,
                photoWidthPx: Double(photoSize.width),
                source: found.source,
                predictedNormalized: CGPoint(x: predictedPhoto.x / photoSize.width,
                                             y: predictedPhoto.y / photoSize.height),
                speckAbstain: found.speck?.abstain,
                speckRejections: found.speck?.rejections,
                detectorPasses: found.detectorPasses
            )
        }
    }

    /// The photo downscaled to the 1080 reference width for the coarse
    /// pass: built the first time a target's fine pass misses, then
    /// reused by every later target of the same photo.
    struct CoarseImage {
        private var built = false
        private var image: CGImage?
        /// How many times the downscale actually ran (0 or 1).
        private(set) var builds = 0

        mutating func image(from cgImage: CGImage) -> CGImage? {
            if !built {
                image = CatchPhotoSnapper.downscaled(cgImage, toWidth: referenceWidthPixels)
                built = true
                builds += 1
            }
            return image
        }
    }

    /// One target's search result in photo pixels.
    struct PhotoSearch {
        var point: CGPoint?
        var source: Source?
        /// The speck stage's full result, nil when it never ran.
        var speck: SkySpeckFinder.Search?
        var detectorPasses = 0
    }

    /// Both stages in order: the detector search, then — only when it
    /// found nothing — the sky-speck finder. Photo-pixel space, upright.
    /// `speck` is that stage's full result, nil when it never ran.
    static func snapPoint(
        in cgImage: CGImage,
        predictedPhotoPoint predicted: CGPoint
    ) -> (point: CGPoint?, source: Source?, speck: SkySpeckFinder.Search?) {
        var coarse = CoarseImage()
        let found = snapPoint(in: cgImage, predictedPhotoPoint: predicted, coarse: &coarse)
        return (found.point, found.source, found.speck)
    }

    /// `snapPoint` for one target of a photo whose coarse image is shared
    /// across targets.
    static func snapPoint(
        in cgImage: CGImage,
        predictedPhotoPoint predicted: CGPoint,
        coarse: inout CoarseImage
    ) -> PhotoSearch {
        var passes = 0
        if let hit = snappedPhotoPoint(in: cgImage, predictedPhotoPoint: predicted,
                                       coarse: &coarse, passes: &passes) {
            return PhotoSearch(point: hit, source: .detector, detectorPasses: passes)
        }
        let speck = SkySpeckFinder.search(in: cgImage, predictedPhotoPoint: predicted)
        return PhotoSearch(point: speck.point, source: speck.point == nil ? nil : .speck,
                           speck: speck, detectorPasses: passes)
    }

    /// Snap-only convenience (the pre-L4 shape; kept for tests and callers
    /// that don't need the search context). Returns nil when there is
    /// nothing to snap to.
    static func snapScreenPosition(
        jpegData: Data,
        predictedScreen: CGPoint,
        screenSize: CGSize
    ) -> CGPoint? {
        snapOutcome(jpegData: jpegData, predictedScreen: predictedScreen,
                    screenSize: screenSize).screenPoint
    }

    /// The captured JPEG in upright pixel order. AVFoundation stores
    /// stills sensor-landscape with an EXIF orientation tag that
    /// `UIImage.cgImage` ignores; the composer draws through
    /// orientation-aware `UIImage.draw`, so the snapper must search the
    /// same upright space or every coordinate mapping is rotated 90°.
    static func uprightCGImage(from image: UIImage) -> CGImage? {
        if image.imageOrientation == .up { return image.cgImage }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let upright = UIGraphicsImageRenderer(size: image.size, format: format)
            .image { _ in image.draw(in: CGRect(origin: .zero, size: image.size)) }
        return upright.cgImage
    }

    /// Detector search in (upright) photo-pixel space: fine native pass
    /// first, then — for photos meaningfully wider than the 1080
    /// reference — the coarse 1080-equivalent pass with native refine.
    static func snappedPhotoPoint(
        in cgImage: CGImage,
        predictedPhotoPoint predicted: CGPoint
    ) -> CGPoint? {
        var coarse = CoarseImage()
        var passes = 0
        return snappedPhotoPoint(in: cgImage, predictedPhotoPoint: predicted,
                                 coarse: &coarse, passes: &passes)
    }

    /// The detector search with the photo's shared coarse image; `passes`
    /// counts the model passes it ran.
    static func snappedPhotoPoint(
        in cgImage: CGImage,
        predictedPhotoPoint predicted: CGPoint,
        coarse coarseImage: inout CoarseImage,
        passes: inout Int
    ) -> CGPoint? {
        guard let detector = Self.detector else { return nil }
        let photoSize = CGSize(width: cgImage.width, height: cgImage.height)
        let scale = resolutionScale(photoWidth: photoSize.width)

        if let fine = ringSearch(
            detector: detector, cgImage: cgImage, photoSize: photoSize,
            centers: searchCenters(around: predicted),
            predicted: predicted,
            centerAcceptRadius: centerAcceptRadiusPixels * scale,
            snapRadius: maxSnapRadiusPixels * scale,
            passes: &passes
        ) {
            return fine
        }

        guard scale >= coarsePassMinScale,
              let coarse = coarseImage.image(from: cgImage)
        else { return nil }
        let coarseScale = CGFloat(coarse.width) / photoSize.width
        let coarseSize = CGSize(width: coarse.width, height: coarse.height)
        let predictedCoarse = CGPoint(x: predicted.x * coarseScale,
                                      y: predicted.y * coarseScale)
        guard let coarseHit = ringSearch(
            detector: detector, cgImage: coarse, photoSize: coarseSize,
            centers: coarseSearchCenters(around: predictedCoarse),
            predicted: predictedCoarse,
            centerAcceptRadius: centerAcceptRadiusPixels,
            snapRadius: maxSnapRadiusPixels,
            passes: &passes
        ) else { return nil }

        // Native refine: one crop at the coarse hit for a native-precise
        // center. An unconfirmable refine keeps the coarse center — that
        // detection already passed the calibrated gates.
        let coarseNative = CGPoint(x: coarseHit.x / coarseScale,
                                   y: coarseHit.y / coarseScale)
        let side = CGFloat(AirplaneDetector.inputSide)
        let rect = AirplaneDetector.cropRect(center: coarseNative, side: side, in: photoSize)
        passes += 1
        let refined = choose(
            from: detector.detect(in: cgImage, cropRect: rect).filter(passesGates),
            predicted: coarseNative,
            snapRadius: refineAcceptRadiusPixels
        )
        return refined.map { midpoint(of: $0.rect) } ?? coarseNative
    }

    /// Crop search over `centers` (the prediction first); nearest gated
    /// detection within `snapRadius` wins, with an early exit when the
    /// first crop already holds a hit within `centerAcceptRadius`.
    private static func ringSearch(
        detector: AirplaneDetector,
        cgImage: CGImage,
        photoSize: CGSize,
        centers: [CGPoint],
        predicted: CGPoint,
        centerAcceptRadius: CGFloat,
        snapRadius: CGFloat,
        passes: inout Int
    ) -> CGPoint? {
        let side = CGFloat(AirplaneDetector.inputSide)
        var hits: [Detection] = []
        for (index, center) in centers.enumerated() {
            // Skip ring tiles that fall entirely outside the photo.
            guard center.x > -side / 2, center.x < photoSize.width + side / 2,
                  center.y > -side / 2, center.y < photoSize.height + side / 2 else { continue }
            let rect = AirplaneDetector.cropRect(center: center, side: side, in: photoSize)
            passes += 1
            hits += detector.detect(in: cgImage, cropRect: rect).filter(passesGates)

            if index == 0,
               let best = choose(from: hits, predicted: predicted, snapRadius: snapRadius),
               distance(best, to: predicted) <= centerAcceptRadius {
                return midpoint(of: best.rect)
            }
        }
        return choose(from: hits, predicted: predicted, snapRadius: snapRadius)
            .map { midpoint(of: $0.rect) }
    }

    /// Downscale to `width` preserving aspect (no-op for narrower images).
    /// Used for the coarse pass; `.high` interpolation so near-floor
    /// planes survive the resample.
    static func downscaled(_ cgImage: CGImage, toWidth width: CGFloat) -> CGImage? {
        let ratio = width / CGFloat(cgImage.width)
        guard ratio < 1 else { return cgImage }
        let size = CGSize(width: width.rounded(),
                          height: (CGFloat(cgImage.height) * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            ctx.cgContext.interpolationQuality = .high
            UIImage(cgImage: cgImage).draw(in: CGRect(origin: .zero, size: size))
        }
        return small.cgImage
    }

    /// Center + 8 surrounding tile centers, nearest-first so an early
    /// return favors the least-correction candidates.
    static func searchCenters(around p: CGPoint) -> [CGPoint] {
        let o = ringOffset
        return [
            p,
            CGPoint(x: p.x - o, y: p.y), CGPoint(x: p.x + o, y: p.y),
            CGPoint(x: p.x, y: p.y - o), CGPoint(x: p.x, y: p.y + o),
            CGPoint(x: p.x - o, y: p.y - o), CGPoint(x: p.x + o, y: p.y - o),
            CGPoint(x: p.x - o, y: p.y + o), CGPoint(x: p.x + o, y: p.y + o),
        ]
    }

    /// Crop centers for the coarse pass: the prediction only.
    ///
    /// In the 1080-wide coarse image the snap radius (300 px) fits inside
    /// one 640 px crop centered on the prediction (±320 px), and a crop
    /// pushed inward by a photo edge still covers all of the radius that
    /// is inside the photo. So the 8 outer tiles the coarse pass used to
    /// run could only matter by re-detecting, with different framing, an
    /// object the center crop also holds. The 2026-12 replay (August
    /// labeled set + November holdout, 703 photos, old code against new;
    /// numbers in the CHANGELOG) found one photo where they did: an outer
    /// tile snapped the bracket onto a streetlight head the center crop
    /// had rejected. Every other answer was the same point, and dropping
    /// the tiles takes a detector miss from 18 passes to 10.
    static func coarseSearchCenters(around p: CGPoint) -> [CGPoint] {
        [p]
    }

    /// Confidence + size gates. The size cap rejects the "giant blurry
    /// box over half the crop" false-positive class the eval surfaced.
    /// Both are PER-CROP quantities, so they apply unscaled in whichever
    /// space (native or coarse) the crop was made.
    static func passesGates(_ d: Detection) -> Bool {
        d.confidence >= confidenceFloor
            && max(d.rect.width, d.rect.height) <= maxDetectionSide
    }

    /// Nearest-to-prediction detection within the reference snap radius
    /// (kept for tests and reference-space callers).
    static func choose(from detections: [Detection], predicted: CGPoint) -> Detection? {
        choose(from: detections, predicted: predicted, snapRadius: maxSnapRadiusPixels)
    }

    /// Nearest-to-prediction detection within an explicit radius.
    static func choose(
        from detections: [Detection],
        predicted: CGPoint,
        snapRadius: CGFloat
    ) -> Detection? {
        detections
            .filter { distance($0, to: predicted) <= snapRadius }
            .min { distance($0, to: predicted) < distance($1, to: predicted) }
    }

    private static func distance(_ d: Detection, to p: CGPoint) -> CGFloat {
        let c = midpoint(of: d.rect)
        return hypot(c.x - p.x, c.y - p.y)
    }

    private static func midpoint(of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }
}
