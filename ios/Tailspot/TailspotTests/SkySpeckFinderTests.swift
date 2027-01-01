//
//  SkySpeckFinderTests.swift
//  TailspotTests
//
//  Pins the sky-speck stage of the bracket snap on synthetic scenes: it
//  must find one small isolated speck on smooth sky, and it must ABSTAIN
//  on every scene class the 2026-11 eval showed producing wrong snaps
//  (texture, pole tips, two rivals, big blobs, far objects). The
//  thresholds themselves were tuned on real catch photos; these tests
//  guard the decision rules, not the tuning.
//

import CoreGraphics
import Testing
import UIKit
@testable import Tailspot

@Suite("SkySpeckFinder")
struct SkySpeckFinderTests {

    static let side = 700
    static let center = CGPoint(x: 350, y: 350)

    /// Smooth sky: a vertical gradient plus small deterministic noise.
    private func sky(noise: Float = 1.5) -> [Float] {
        let s = Self.side
        var state: UInt32 = 12345
        var buf = [Float](repeating: 0, count: s * s)
        for y in 0..<s {
            for x in 0..<s {
                state = state &* 1_664_525 &+ 1_013_904_223
                let r = Float(state >> 8) / Float(1 << 24) - 0.5
                buf[y * s + x] = 120 + Float(y) * 0.05 + r * 2 * noise
            }
        }
        return buf
    }

    private func stamp(_ buf: inout [Float], x: Int, y: Int, w: Int = 4, h: Int = 3,
                       value: Float = 230) {
        for yy in y..<(y + h) {
            for xx in x..<(x + w) { buf[yy * Self.side + xx] = value }
        }
    }

    private func pick(_ buf: [Float]) -> SkySpeckFinder.Speck? {
        var ignored = SkySpeckFinder.Rejections()
        let found = SkySpeckFinder.candidates(
            luma: buf, width: Self.side, height: Self.side,
            predicted: Self.center, scale: 1, params: .default, rejections: &ignored
        )
        return SkySpeckFinder.decide(from: found, scale: 1).speck
    }

    @Test func findsOneBrightSpeckOnSmoothSky() throws {
        var buf = sky()
        stamp(&buf, x: 430, y: 300)
        let speck = try #require(pick(buf))
        #expect(abs(speck.center.x - 431.5) < 1.5)
        #expect(abs(speck.center.y - 301) < 1.5)
    }

    @Test func findsADarkSpeckToo() throws {
        // Planes read dark against overcast.
        var buf = sky()
        stamp(&buf, x: 300, y: 420, value: 60)
        let speck = try #require(pick(buf))
        #expect(abs(speck.center.x - 301.5) < 1.5)
    }

    @Test func emptySkyAbstains() {
        #expect(pick(sky()) == nil)
    }

    @Test func twoEqualSpecksAbstain() {
        // No way to tell which is the caught plane: keep the prediction.
        var buf = sky()
        stamp(&buf, x: 430, y: 300)
        stamp(&buf, x: 260, y: 400)
        #expect(pick(buf) == nil)
    }

    @Test func aClearlyStrongerSpeckBeatsAFaintOne() throws {
        var buf = sky()
        stamp(&buf, x: 430, y: 300, w: 6, h: 4, value: 250)
        stamp(&buf, x: 260, y: 400, w: 2, h: 1, value: 160)
        let speck = try #require(pick(buf))
        #expect(abs(speck.center.x - 432.5) < 2)
    }

    @Test func texturedBackgroundAbstains() {
        // Foliage / buildings: strong texture everywhere around the blob.
        var buf = sky(noise: 30)
        stamp(&buf, x: 430, y: 300)
        #expect(pick(buf) == nil)
    }

    @Test func tipOfAPoleAbstains() {
        // A flagpole or streetlight: the blob is attached to a long thin
        // structure, so it isn't isolated.
        var buf = sky()
        stamp(&buf, x: 430, y: 300)
        stamp(&buf, x: 431, y: 304, w: 2, h: 200, value: 40)
        #expect(pick(buf) == nil)
    }

    @Test func brightFragmentOfAFaintLineAbstains() {
        // A power line against the sky: mostly too faint to threshold,
        // with one glinting stretch. On its own the glint looks like a
        // speck; grown at the lower threshold it joins the whole wire.
        var buf = sky(noise: 0.5)
        stamp(&buf, x: 250, y: 300, w: 300, h: 1, value: 143)   // ~ +8 contrast
        stamp(&buf, x: 430, y: 300, w: 5, h: 1, value: 230)
        #expect(pick(buf) == nil)
    }

    @Test func theSameGlintWithoutTheLineIsFound() {
        var buf = sky(noise: 0.5)
        stamp(&buf, x: 430, y: 300, w: 5, h: 1, value: 230)
        #expect(pick(buf) != nil)
    }

    @Test func bigBlobAbstains() {
        // Bigger than any sub-detector plane: that's the detector's job.
        var buf = sky()
        stamp(&buf, x: 400, y: 300, w: 60, h: 50)
        #expect(pick(buf) == nil)
    }

    @Test func speckBeyondThePickRadiusAbstains() {
        var buf = sky()
        stamp(&buf, x: 350 + 200, y: 350)   // 200 px away, radius is 180
        #expect(pick(buf) == nil)
    }

    // MARK: - Abstain reasons (diagnostics only; the decisions are pinned above)

    private func decide(_ buf: [Float]) -> (abstain: SkySpeckFinder.Abstain?,
                                            rejections: SkySpeckFinder.Rejections) {
        var rejections = SkySpeckFinder.Rejections()
        let found = SkySpeckFinder.candidates(
            luma: buf, width: Self.side, height: Self.side,
            predicted: Self.center, scale: 1, params: .default, rejections: &rejections
        )
        return (SkySpeckFinder.decide(from: found, scale: 1).abstain, rejections)
    }

    @Test func aFoundSpeckHasNoAbstainReason() {
        var buf = sky()
        stamp(&buf, x: 430, y: 300)
        #expect(decide(buf).abstain == nil)
    }

    @Test func emptySkyReportsNoCandidate() {
        let result = decide(sky())
        #expect(result.abstain == .noCandidate)
        #expect(result.rejections.nonZero.isEmpty)
    }

    @Test func twoEqualSpecksReportARival() {
        var buf = sky()
        stamp(&buf, x: 430, y: 300)
        stamp(&buf, x: 260, y: 400)
        #expect(decide(buf).abstain == .rival)
    }

    @Test func bigBlobIsCountedAsBig() {
        var buf = sky()
        stamp(&buf, x: 400, y: 300, w: 60, h: 50)
        let result = decide(buf)
        #expect(result.abstain == .noCandidate)
        #expect(result.rejections.big == 1)
    }

    @Test func longStreakIsCountedAsAStreak() {
        // A contrail: compact enough to pass the size cap, far too long
        // for its width.
        var buf = sky()
        stamp(&buf, x: 420, y: 300, w: 30, h: 2)
        let result = decide(buf)
        #expect(result.abstain == .noCandidate)
        #expect(result.rejections.streak == 1)
    }

    @Test func speckBeyondThePickRadiusReportsTooFar() {
        var buf = sky()
        stamp(&buf, x: 350 + 200, y: 350)
        #expect(decide(buf).abstain == .tooFar)
    }

    @Test func everyAbstainingSceneCarriesAReason() {
        var textured = sky(noise: 30)
        stamp(&textured, x: 430, y: 300)
        var pole = sky()
        stamp(&pole, x: 430, y: 300)
        stamp(&pole, x: 431, y: 304, w: 2, h: 200, value: 40)
        #expect(decide(textured).abstain != nil)
        #expect(decide(pole).abstain != nil)
    }

    // MARK: - CGImage path (coordinate mapping)

    private func skyImage(width: Int, height: Int, dot: CGRect) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(red: 0.3, green: 0.5, blue: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            ctx.fill(dot)
        }.cgImage!
    }

    @Test func findMapsBackToPhotoPixels() throws {
        let image = skyImage(width: 1080, height: 1920,
                             dot: CGRect(x: 600, y: 800, width: 5, height: 3))
        let point = try #require(SkySpeckFinder.search(
            in: image, predictedPhotoPoint: CGPoint(x: 540, y: 900)).point)
        #expect(abs(point.x - 602.5) < 2)
        #expect(abs(point.y - 801.5) < 2)
    }

    @Test func findWorksAtFullSensorResolution() throws {
        // A 12 MP still is searched at saved-photo resolution; the answer
        // must still come back in native pixels.
        let image = skyImage(width: 3024, height: 4032,
                             dot: CGRect(x: 1700, y: 2100, width: 12, height: 8))
        let point = try #require(SkySpeckFinder.search(
            in: image, predictedPhotoPoint: CGPoint(x: 1500, y: 2000)).point)
        #expect(abs(point.x - 1706) < 5)
        #expect(abs(point.y - 2104) < 5)
    }

    @Test func findNearTheFrameEdgeDoesNotCrash() {
        let image = skyImage(width: 1080, height: 1920,
                             dot: CGRect(x: 20, y: 30, width: 5, height: 3))
        _ = SkySpeckFinder.search(in: image, predictedPhotoPoint: CGPoint(x: -50, y: -80)).point
        _ = SkySpeckFinder.search(in: image, predictedPhotoPoint: CGPoint(x: 1079, y: 1919)).point
        _ = SkySpeckFinder.search(in: image, predictedPhotoPoint: CGPoint(x: 5000, y: 5000)).point
        #expect(SkySpeckFinder.search(
            in: image, predictedPhotoPoint: CGPoint(x: CGFloat.nan, y: 100)).point == nil)
        #expect(SkySpeckFinder.search(
            in: image, predictedPhotoPoint: CGPoint(x: 100, y: CGFloat.infinity)).point == nil)
    }

    @Test func searchReportsThePointOrTheReason() {
        let image = skyImage(width: 1080, height: 1920,
                             dot: CGRect(x: 600, y: 800, width: 5, height: 3))
        let hit = SkySpeckFinder.search(in: image, predictedPhotoPoint: CGPoint(x: 540, y: 900))
        #expect(hit.point != nil)
        #expect(hit.abstain == nil)
        let miss = SkySpeckFinder.search(in: image, predictedPhotoPoint: CGPoint(x: 540, y: 1500))
        #expect(miss.point == nil)
        #expect(miss.abstain == .noCandidate)
        let bad = SkySpeckFinder.search(
            in: image, predictedPhotoPoint: CGPoint(x: CGFloat.nan, y: 100))
        #expect(bad == .unreadable)
        // Finite but absurdly far away: must not trap converting to Int.
        let far = SkySpeckFinder.search(
            in: image, predictedPhotoPoint: CGPoint(x: 1e30, y: -1e30))
        #expect(far == .unreadable)
    }
}

@Suite("Speck snaps in the catch path")
struct SpeckSnapIntegrationTests {

    @Test func snapOutcomeRecordsWhereItStartedAndWhyTheSpeckStageDeclined() throws {
        // Plain sky, nothing to find: both stages come back empty, and the
        // snap still says where the search started and why it gave up.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 1080, height: 1920)
        let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(
            withCompressionQuality: 0.9
        ) { ctx in
            UIColor(red: 0.3, green: 0.5, blue: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        let snap = CatchPhotoSnapper.snapOutcomes(
            jpegData: jpeg, targets: [.init(predictedScreen: CGPoint(x: 90, y: 480))],
            screenSize: CGSize(width: 360, height: 640))[0]
        #expect(snap.searched)
        #expect(snap.screenPoint == nil)
        #expect(snap.source == nil)
        #expect(snap.speckAbstain == .noCandidate)
        // A photo at the reference width has no coarse pass: the 9-crop
        // fine ring is the whole detector search.
        #expect(snap.detectorPasses == 9)
        let predicted = try #require(snap.predictedNormalized)
        #expect(abs(predicted.x - 0.25) < 0.001)
        #expect(abs(predicted.y - 0.75) < 0.001)
    }

    @Test func snapRecordRoundTripsThroughTheDiagnosticsBlob() throws {
        var diag = CatchCaptureDiagnostics(wasTapped: true, selector: "membership-v1")
        diag.apply(.init(
            outcome: "fallback", stage: nil,
            predicted: CGPoint(x: 0.41234567, y: 0.5), lostConflict: false,
            speckReason: "no_candidate", speckRejects: ["streak": 2]))
        let decoded = try #require(CatchCaptureDiagnostics.from(json: diag.jsonString()))
        #expect(decoded.snapOutcome == "fallback")
        #expect(decoded.snapStage == nil)
        #expect(decoded.snapPredictedX == 0.4123)
        #expect(decoded.snapPredictedY == 0.5)
        #expect(decoded.snapLostConflict == nil)
        #expect(decoded.speckReason == "no_candidate")
        #expect(decoded.speckRejects == ["streak": 2])
    }

    @Test func aNonFinitePredictionDoesNotLoseTheBlob() throws {
        var diag = CatchCaptureDiagnostics(wasTapped: true, selector: "membership-v1")
        diag.apply(.init(
            outcome: "offframe", stage: nil,
            predicted: CGPoint(x: CGFloat.nan, y: CGFloat.infinity), lostConflict: false,
            speckReason: "unreadable", speckRejects: nil))
        let decoded = try #require(CatchCaptureDiagnostics.from(json: diag.jsonString()))
        #expect(decoded.snapOutcome == "offframe")
        #expect(decoded.snapPredictedX == nil)
        #expect(decoded.wasTapped == true)
    }

    @Test func blobsWrittenBeforeTheSnapRecordStillDecode() throws {
        let legacy = #"{"wasTapped":true,"selector":"membership-v1","zoom":1}"#
        let decoded = try #require(CatchCaptureDiagnostics.from(json: legacy))
        #expect(decoded.snapOutcome == nil)
        #expect(decoded.speckReason == nil)
        #expect(decoded.speckRejects == nil)
    }

    @Test func speckSnapIsNotDetectorEvidence() {
        // The L4 gate reads only what the model saw.
        let speck = CatchPhotoSnapper.Snap(screenPoint: CGPoint(x: 1, y: 1), searched: true,
                                           photoWidthPx: 3024, source: .speck)
        let detector = CatchPhotoSnapper.Snap(screenPoint: CGPoint(x: 1, y: 1), searched: true,
                                              photoWidthPx: 3024, source: .detector)
        let nothing = CatchPhotoSnapper.Snap(screenPoint: nil, searched: true, photoWidthPx: 3024)
        #expect(!speck.detectorSawPlane)
        #expect(detector.detectorSawPlane)
        #expect(!nothing.detectorSawPlane)
    }

    @Test func detectorSnapKeepsItsDetectionOverACloserSpeckSnap() {
        // Two targets land on the same pixels. The speck snap has the
        // smaller correction, but the detector's claim wins.
        let shared = CGPoint(x: 200, y: 200)
        let resolved = resolveSnapConflicts([
            TargetSnap(icao24: "aaa", predicted: CGPoint(x: 205, y: 200),
                       snapped: shared, fromDetector: false),
            TargetSnap(icao24: "bbb", predicted: CGPoint(x: 260, y: 200),
                       snapped: shared, fromDetector: true),
        ])
        #expect(resolved[0].snapped == nil)
        #expect(resolved[1].snapped == shared)
    }

    @Test func separateSpeckAndDetectorSnapsBothStand() {
        let resolved = resolveSnapConflicts([
            TargetSnap(icao24: "aaa", predicted: CGPoint(x: 100, y: 100),
                       snapped: CGPoint(x: 110, y: 100), fromDetector: false),
            TargetSnap(icao24: "bbb", predicted: CGPoint(x: 300, y: 300),
                       snapped: CGPoint(x: 310, y: 300), fromDetector: true),
        ])
        #expect(resolved[0].snapped != nil)
        #expect(resolved[1].snapped != nil)
    }
}
