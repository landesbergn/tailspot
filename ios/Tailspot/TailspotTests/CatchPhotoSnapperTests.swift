//
//  CatchPhotoSnapperTests.swift
//  TailspotTests
//
//  Pins the pure snap-decision logic: the gates and the nearest-wins
//  choice rule, whose constants were calibrated against the 2026-07-05
//  offline eval of the real catch-photo corpus. The CoreML search itself
//  is exercised on-device; these tests guarantee the DECISION layer
//  can't regress silently (e.g. someone "fixing" nearest-wins back to
//  highest-confidence, which re-opens the airport wrong-plane snap).
//

import CoreGraphics
import Testing
import UIKit
@testable import Tailspot

@Suite("CatchPhotoSnapper gates")
struct CatchPhotoSnapperGateTests {

    private func det(_ x: CGFloat, _ y: CGFloat, w: CGFloat = 40, h: CGFloat = 20,
                     conf: Float = 0.8) -> Detection {
        Detection(rect: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h),
                  confidence: conf)
    }

    @Test func confidenceFloorRejects() {
        #expect(!CatchPhotoSnapper.passesGates(det(0, 0, conf: 0.24)))
        #expect(CatchPhotoSnapper.passesGates(det(0, 0, conf: 0.25)))
    }

    @Test func giantBoxRejected() {
        // The eval's false-positive class: boxes spanning most of the crop
        // (736x668 and 1072x926 at ~0.4 conf on real photos).
        #expect(!CatchPhotoSnapper.passesGates(det(0, 0, w: 736, h: 668, conf: 0.9)))
        // A real distant plane (80x80 was the largest verified true hit).
        #expect(CatchPhotoSnapper.passesGates(det(0, 0, w: 80, h: 80)))
    }

    @Test func sizeGateUsesLongerSide() {
        // Wide-but-flat boxes (a 300x40 fuselage smear) still exceed the cap.
        let cap = CatchPhotoSnapper.maxDetectionSide
        #expect(!CatchPhotoSnapper.passesGates(det(0, 0, w: cap + 1, h: 10)))
        #expect(CatchPhotoSnapper.passesGates(det(0, 0, w: cap, h: 10)))
    }
}

@Suite("CatchPhotoSnapper choice")
struct CatchPhotoSnapperChoiceTests {

    private func det(_ x: CGFloat, _ y: CGFloat, conf: Float = 0.8) -> Detection {
        Detection(rect: CGRect(x: x - 20, y: y - 10, width: 40, height: 20),
                  confidence: conf)
    }

    @Test func nearestWinsOverMostConfident() {
        // Airport scenario: a high-confidence parked plane further away
        // must lose to the nearer (dimmer) airborne target.
        let near = det(100, 100, conf: 0.5)
        let far = det(600, 100, conf: 0.95)
        let picked = CatchPhotoSnapper.choose(from: [far, near], predicted: CGPoint(x: 80, y: 100),
                                              snapRadius: CatchPhotoSnapper.maxSnapRadiusPixels)
        #expect(picked == near)
    }

    @Test func outsideSnapRadiusIgnored() {
        let d = det(0, CatchPhotoSnapper.maxSnapRadiusPixels + 50)
        #expect(CatchPhotoSnapper.choose(from: [d], predicted: .zero,
                                         snapRadius: CatchPhotoSnapper.maxSnapRadiusPixels) == nil)
    }

    @Test func emptyIsNil() {
        #expect(CatchPhotoSnapper.choose(from: [], predicted: .zero,
                                         snapRadius: CatchPhotoSnapper.maxSnapRadiusPixels) == nil)
    }

    @Test func searchCentersCoverRingWithOverlap() {
        let p = CGPoint(x: 500, y: 900)
        let centers = CatchPhotoSnapper.searchCenters(around: p)
        #expect(centers.count == 9)
        #expect(centers.first == p)  // center tile first → early-exit favors least correction
        // 640 px tiles at ±480 px offsets: adjacent tiles overlap 160 px,
        // so no seam gap inside the ±800 px search area.
        let side = CGFloat(AirplaneDetector.inputSide)
        #expect(CatchPhotoSnapper.ringOffset < side)
        // Every ring center is exactly one stride away on each axis.
        for c in centers.dropFirst() {
            let dx = abs(c.x - p.x), dy = abs(c.y - p.y)
            #expect(dx == 0 || dx == CatchPhotoSnapper.ringOffset)
            #expect(dy == 0 || dy == CatchPhotoSnapper.ringOffset)
        }
    }

    @Test func explicitRadiusOverridesReferenceRadius() {
        // A detection past the 300 px reference radius must be reachable
        // when the caller passes a scaled radius (the fine pass at 12 MP).
        let d = det(0, 1500)
        #expect(CatchPhotoSnapper.choose(from: [d], predicted: .zero,
                                         snapRadius: CatchPhotoSnapper.maxSnapRadiusPixels) == nil)
        #expect(CatchPhotoSnapper.choose(from: [d], predicted: .zero,
                                         snapRadius: 1960) == d)
    }
}

@Suite("CatchPhotoSnapper resolution adaptation")
struct CatchPhotoSnapperResolutionTests {

    @Test func referenceAndLegacyPhotosKeepScaleOne() {
        // The eval corpus width and anything narrower stay at 1×: shipped
        // 1080-px behavior is exactly preserved.
        #expect(CatchPhotoSnapper.resolutionScale(photoWidth: 1080) == 1)
        #expect(CatchPhotoSnapper.resolutionScale(photoWidth: 640) == 1)
    }

    @Test func fullResPhotosScaleByWidthRatio() {
        let s = CatchPhotoSnapper.resolutionScale(photoWidth: 3024)
        #expect(abs(s - 2.8) < 0.001)
        // The scaled snap radius stays proportionate to the frame: 300 px
        // of a 1080 frame = 840 px of a 3024 frame.
        #expect(abs(s * CatchPhotoSnapper.maxSnapRadiusPixels - 840) < 1)
    }

    @Test func legacyWidthsSkipTheCoarsePass() {
        // Coarse pass exists to restore angular coverage lost at native
        // resolution; at ≤1.3× there is nothing to restore.
        #expect(CatchPhotoSnapper.resolutionScale(photoWidth: 1080)
                < CatchPhotoSnapper.coarsePassMinScale)
        #expect(CatchPhotoSnapper.resolutionScale(photoWidth: 3024)
                >= CatchPhotoSnapper.coarsePassMinScale)
    }

    @Test func uprightNormalizesEXIFRotatedImages() {
        // Simulate a sensor-landscape capture (240×120) tagged .right —
        // the shape AVFoundation actually hands us. The upright image
        // must come out portrait (120×240): searching the raw cgImage
        // instead would rotate the whole coordinate space 90°.
        let landscape = solidCGImage(width: 240, height: 120)
        let tagged = UIImage(cgImage: landscape, scale: 1, orientation: .right)
        let upright = CatchPhotoSnapper.uprightCGImage(from: tagged)
        #expect(upright?.width == 120)
        #expect(upright?.height == 240)
    }

    @Test func uprightPassesThroughAlreadyUprightImages() {
        // Legacy composed photos are orientation .up — no re-render.
        let img = solidCGImage(width: 120, height: 240)
        let upright = CatchPhotoSnapper.uprightCGImage(from: UIImage(cgImage: img))
        #expect(upright?.width == 120)
        #expect(upright?.height == 240)
    }

    @Test func downscalePreservesAspectAndSkipsNarrowImages() {
        let big = solidCGImage(width: 3024, height: 4032)
        let small = CatchPhotoSnapper.downscaled(big, toWidth: 1080)
        #expect(small?.width == 1080)
        #expect(small?.height == 1440)
        // Already at/below the target width: returned untouched.
        let narrow = solidCGImage(width: 1080, height: 1920)
        #expect(CatchPhotoSnapper.downscaled(narrow, toWidth: 1080)?.width == 1080)
    }

    private func solidCGImage(width: Int, height: Int) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }.cgImage!
    }
}

/// The 2026-12 snap-speed change: the coarse pass runs one crop instead of
/// nine, and a multi-plane press decodes and downscales the photo once.
/// These pin the reasoning the trim rests on and the sharing itself; the
/// "no bracket moved" evidence is the offline replay in the CHANGELOG.
@Suite("CatchPhotoSnapper search cost")
struct CatchPhotoSnapperSearchCostTests {

    @Test func coarsePassSearchesOnlyThePredictionCrop() {
        let p = CGPoint(x: 400, y: 900)
        #expect(CatchPhotoSnapper.coarseSearchCenters(around: p) == [p])
    }

    /// Why one crop is enough: in the 1080-wide coarse image, every point
    /// a snap may land on (inside the photo, within the snap radius of the
    /// prediction) is inside the crop centered on the prediction, also
    /// when a photo edge pushes that crop inward. Raise the radius past
    /// half a crop and this fails, which is the moment the outer tiles
    /// are needed again.
    @Test func predictionCropCoversTheWholeSnapRadius() {
        let side = CGFloat(AirplaneDetector.inputSide)
        let radius = CatchPhotoSnapper.maxSnapRadiusPixels
        #expect(radius <= side / 2)
        for coarseSize in [CGSize(width: 1080, height: 1920), CGSize(width: 1080, height: 1440)] {
            for px in stride(from: CGFloat(0), through: coarseSize.width, by: 90) {
                for py in stride(from: CGFloat(0), through: coarseSize.height, by: 96) {
                    let predicted = CGPoint(x: px, y: py)
                    let crop = AirplaneDetector.cropRect(center: predicted, side: side, in: coarseSize)
                    for angle in stride(from: 0.0, to: 2 * Double.pi, by: Double.pi / 8) {
                        let point = CGPoint(x: px + radius * CGFloat(cos(angle)),
                                            y: py + radius * CGFloat(sin(angle)))
                        guard point.x >= 0, point.x <= coarseSize.width,
                              point.y >= 0, point.y <= coarseSize.height else { continue }
                        #expect(crop.insetBy(dx: -0.001, dy: -0.001).contains(point),
                                "\(point) is within the radius of \(predicted) but outside its crop")
                    }
                }
            }
        }
    }

    @Test func coarseImageIsBuiltOnceAndReused() throws {
        let photo = solidCGImage(width: 2268, height: 4032)
        var coarse = CatchPhotoSnapper.CoarseImage()
        #expect(coarse.builds == 0)
        let firstBuilt = coarse.image(from: photo)
        let secondBuilt = coarse.image(from: photo)
        let first = try #require(firstBuilt)
        let second = try #require(secondBuilt)
        #expect(first.width == 1080)
        #expect(first === second)
        #expect(coarse.builds == 1)
    }

    /// A detector miss on a photo wide enough for the coarse pass costs
    /// the 9-crop fine ring plus ONE coarse crop (it was 9 + 9).
    @Test func aMissCostsTenPassesNotEighteen() {
        let jpeg = plainSkyJPEG(width: 1440, height: 2560)
        let snap = CatchPhotoSnapper.snapOutcomes(
            jpegData: jpeg, targets: [.init(predictedScreen: CGPoint(x: 180, y: 320))],
            screenSize: CGSize(width: 360, height: 640))[0]
        #expect(snap.searched)
        #expect(snap.screenPoint == nil)
        // The model ships in the app bundle; without it nothing would run.
        #expect(Bundle.main.url(forResource: "YoloxAirplane_int8", withExtension: "mlmodelc") != nil)
        #expect(snap.detectorPasses == 10)
    }

    /// One decode for the whole press must not change any target's answer:
    /// each snap equals what a separate single-target call returns. The
    /// photo is tiny so every ring tile falls outside it and each search
    /// is a single model pass (the suite pays for passes on the CPU).
    @Test func sharedDecodeGivesEachTargetItsOwnSingleCallAnswer() throws {
        let jpeg = plainSkyJPEG(width: 200, height: 200, speckAt: CGPoint(x: 60, y: 70))
        let screen = CGSize(width: 100, height: 100)
        let targets = [CGPoint(x: 32, y: 36), CGPoint(x: 70, y: 60), CGPoint(x: 25, y: 75)]
        let together = CatchPhotoSnapper.snapOutcomes(
            jpegData: jpeg, targets: targets.map { .init(predictedScreen: $0) },
            screenSize: screen)
        #expect(together.count == targets.count)
        for (target, shared) in zip(targets, together) {
            let alone = CatchPhotoSnapper.snapOutcomes(
                jpegData: jpeg, targets: [.init(predictedScreen: target)], screenSize: screen)[0]
            #expect(shared.screenPoint == alone.screenPoint)
            #expect(shared.source == alone.source)
            #expect(shared.searched == alone.searched)
            #expect(shared.photoWidthPx == alone.photoWidthPx)
            #expect(shared.predictedNormalized == alone.predictedNormalized)
            #expect(shared.speckAbstain == alone.speckAbstain)
            #expect(shared.detectorPasses == alone.detectorPasses)
            #expect(shared.detectorPasses <= 1)
            // Each target started from its own point of the one photo.
            let start = try #require(shared.predictedNormalized)
            #expect(abs(start.x - target.x / screen.width) < 0.001)
            #expect(abs(start.y - target.y / screen.height) < 0.001)
        }
    }

    @Test func noTargetsAndUnreadablePhotosAreHandled() {
        let screen = CGSize(width: 360, height: 640)
        #expect(CatchPhotoSnapper.snapOutcomes(
            jpegData: plainSkyJPEG(width: 1080, height: 1920),
            targets: [], screenSize: screen).isEmpty)
        let garbage = CatchPhotoSnapper.snapOutcomes(
            jpegData: Data([1, 2, 3]),
            targets: [.init(predictedScreen: CGPoint(x: 10, y: 10)),
                      .init(predictedScreen: CGPoint(x: 50, y: 50))],
            screenSize: screen)
        #expect(garbage.count == 2)
        #expect(garbage.allSatisfy { !$0.searched && $0.screenPoint == nil && $0.detectorPasses == 0 })
    }

    private func plainSkyJPEG(width: Int, height: Int, speckAt: CGPoint? = nil) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(
            withCompressionQuality: 0.95
        ) { ctx in
            UIColor(red: 0.3, green: 0.5, blue: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            if let speckAt {
                UIColor(white: 0.97, alpha: 1).setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: speckAt.x - 3, y: speckAt.y - 2,
                                                     width: 6, height: 4))
            }
        }
    }

    private func solidCGImage(width: Int, height: Int) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }.cgImage!
    }
}
