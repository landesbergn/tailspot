//
//  SnapReachTests.swift
//  TailspotTests
//
//  Pins the two bracket-snap stages added after the 2026-12-12 field
//  misses, on synthetic scenes:
//    - the contrail stage (AIH2821: a 747 at FL353 behind a frame-wide
//      contrail, bracket left 450 px away), and
//    - the speck stage's zoom reach (UAL1970: a plane 273 px from the
//      prediction at 2.14x zoom, past the 180 px pick radius).
//  The thresholds were checked against real catch photos; these tests
//  guard the decision rules and the stage order.
//

import CoreGraphics
import Testing
import UIKit
@testable import Tailspot

@Suite("Snap reach: contrail stage and zoom reach")
struct SnapReachTests {

    static let size = CGSize(width: 1080, height: 1920)
    static let predicted = CGPoint(x: 540, y: 960)
    static let sky = UIColor(red: 0.3, green: 0.5, blue: 0.85, alpha: 1)
    /// A contrail's brightness over that sky (about 60 luma levels).
    static let trail = UIColor(red: 0.6, green: 0.75, blue: 0.95, alpha: 1)

    private func scene(_ draw: (CGContext) -> Void) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: Self.size, format: format).image { ctx in
            Self.sky.setFill()
            ctx.fill(CGRect(origin: .zero, size: Self.size))
            draw(ctx.cgContext)
        }.cgImage!
    }

    private func line(_ cg: CGContext, from a: CGPoint, to b: CGPoint,
                      color: UIColor = SnapReachTests.trail, width: CGFloat = 5) {
        cg.setStrokeColor(color.cgColor)
        cg.setLineWidth(width)
        cg.setLineCap(.butt)
        cg.move(to: a)
        cg.addLine(to: b)
        cg.strokePath()
    }

    /// A trail that fades from its head to its tail, like a real one.
    private func fadingTrail(_ cg: CGContext, head: CGPoint, tail: CGPoint) {
        let steps = 12
        for i in 0..<steps {
            let t0 = CGFloat(i) / CGFloat(steps), t1 = CGFloat(i + 1) / CGFloat(steps)
            let a = CGPoint(x: head.x + (tail.x - head.x) * t0, y: head.y + (tail.y - head.y) * t0)
            let b = CGPoint(x: head.x + (tail.x - head.x) * t1, y: head.y + (tail.y - head.y) * t1)
            // From the full trail colour down to a third of its contrast.
            let k = 1 - 0.67 * t0
            let color = UIColor(red: 0.3 + 0.3 * k, green: 0.5 + 0.25 * k,
                                blue: 0.85 + 0.1 * k, alpha: 1)
            line(cg, from: a, to: b, color: color)
        }
    }

    private func near(_ p: CGPoint?, _ q: CGPoint, within d: CGFloat = 12) -> Bool {
        guard let p else { return false }
        return hypot(p.x - q.x, p.y - q.y) <= d
    }

    // MARK: - Contrail stage

    @Test func trailLeavingTheFrameHasThePlaneAtItsOtherEnd() {
        let head = CGPoint(x: 620, y: 720)
        let image = scene { line($0, from: head, to: CGPoint(x: 1100, y: 100)) }
        let found = ContrailFinder.search(in: image, predictedPhotoPoint: Self.predicted)
        #expect(near(found.point, head))
        #expect(found.abstain == nil)
    }

    @Test func trailInViewHasThePlaneAtItsBrightEnd() {
        let head = CGPoint(x: 400, y: 800), tail = CGPoint(x: 800, y: 600)
        let image = scene { fadingTrail($0, head: head, tail: tail) }
        #expect(near(ContrailFinder.search(in: image, predictedPhotoPoint: Self.predicted).point,
                     head))
    }

    @Test func evenLineWithBothEndsInViewAbstains() {
        // Nothing says which end is the plane.
        let image = scene {
            line($0, from: CGPoint(x: 400, y: 800), to: CGPoint(x: 800, y: 600))
        }
        let found = ContrailFinder.search(in: image, predictedPhotoPoint: Self.predicted)
        #expect(found.point == nil)
        #expect(found.abstain == .noTrail)
    }

    @Test func darkLineIsAWireNotAContrail() {
        let image = scene {
            line($0, from: CGPoint(x: 620, y: 720), to: CGPoint(x: 1100, y: 100),
                 color: UIColor(white: 0.1, alpha: 1))
        }
        #expect(ContrailFinder.search(in: image, predictedPhotoPoint: Self.predicted).point == nil)
    }

    @Test func lineEndingAtStructureAbstains() {
        // A bright roof edge: its inner end runs into the building.
        let image = scene { cg in
            UIColor(white: 0.15, alpha: 1).setFill()
            cg.fill(CGRect(x: 380, y: 640, width: 260, height: 260))
            line(cg, from: CGPoint(x: 630, y: 715), to: CGPoint(x: 1100, y: 100))
        }
        #expect(ContrailFinder.search(in: image, predictedPhotoPoint: Self.predicted).point == nil)
    }

    @Test func twoTrailsAbstain() {
        let image = scene { cg in
            line(cg, from: CGPoint(x: 620, y: 720), to: CGPoint(x: 1100, y: 100))
            line(cg, from: CGPoint(x: 460, y: 1200), to: CGPoint(x: -20, y: 1800))
        }
        let found = ContrailFinder.search(in: image, predictedPhotoPoint: Self.predicted)
        #expect(found.point == nil)
        #expect(found.abstain == .rival)
    }

    @Test func fadedEndOfATrailWhosePlaneLeftTheFrameIsNotThePlane() {
        // The plane flew out of the top right; the end still in view is
        // the old, dim one.
        let image = scene {
            fadingTrail($0, head: CGPoint(x: 1100, y: 100), tail: CGPoint(x: 620, y: 720))
        }
        #expect(ContrailFinder.search(in: image, predictedPhotoPoint: Self.predicted).point == nil)
    }

    @Test func secondTrailOutOfReachIsNoRival() {
        let head = CGPoint(x: 620, y: 720)   // 253 px out
        let image = scene { cg in
            line(cg, from: head, to: CGPoint(x: 1100, y: 100))
            // 480 px out: past the 450 px reach, inside twice the distance.
            line(cg, from: CGPoint(x: 300, y: 1376), to: CGPoint(x: -20, y: 1800))
        }
        #expect(near(ContrailFinder.search(in: image, predictedPhotoPoint: Self.predicted).point,
                     head))
    }

    @Test func farTrailNeedsZoomToBeInReach() {
        // 560 px from the prediction: past 450 at 1x, inside 900 at 2x.
        let head = CGPoint(x: 700, y: 423)
        let image = scene { line($0, from: head, to: CGPoint(x: 1100, y: 150)) }
        let wide = ContrailFinder.search(in: image, predictedPhotoPoint: Self.predicted, zoom: 1)
        #expect(wide.point == nil)
        #expect(wide.abstain == .tooFar)
        let zoomed = ContrailFinder.search(in: image, predictedPhotoPoint: Self.predicted, zoom: 2)
        #expect(near(zoomed.point, head))
    }

    @Test func answersInNativePixelsOnAFullResolutionStill() {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 3024, height: 4032)
        let head = CGPoint(x: 1700, y: 1900)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            Self.sky.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            line(ctx.cgContext, from: head, to: CGPoint(x: 3100, y: 500), width: 14)
        }.cgImage!
        let found = ContrailFinder.search(in: image,
                                          predictedPhotoPoint: CGPoint(x: 1500, y: 2300))
        #expect(near(found.point, head, within: 30))
    }

    @Test func badPredictionIsUnreadableNotACrash() {
        let image = scene { _ in }
        #expect(ContrailFinder.search(
            in: image, predictedPhotoPoint: CGPoint(x: CGFloat.nan, y: 10)) == .unreadable)
        #expect(ContrailFinder.search(
            in: image, predictedPhotoPoint: CGPoint(x: 1e30, y: -1e30)) == .unreadable)
        #expect(ContrailFinder.search(in: image, predictedPhotoPoint: Self.predicted,
                                      zoom: .nan).abstain == .noTrail)
    }

    @Test func onlyCruiseAltitudesDrawContrails() {
        #expect(!ContrailFinder.isPlausible(altitudeMeters: nil))
        #expect(!ContrailFinder.isPlausible(altitudeMeters: 4321))    // UAL1970
        #expect(ContrailFinder.isPlausible(altitudeMeters: 10_767))   // AIH2821
    }

    // MARK: - Zoom reach

    @Test func zoomReachScalesThePickRadiusAndStopsGrowing() throws {
        let base = SkySpeckFinder.Params.default
        #expect(base.zoomReach(zoom: 1) == nil)
        #expect(base.zoomReach(zoom: 1.1) == nil)
        #expect(base.zoomReach(zoom: .nan) == nil)
        let two = try #require(base.zoomReach(zoom: 2))
        #expect(two.pickRadiusRef == 360)
        #expect(two.windowRadiusRef == 600)
        #expect(two.minSkyRatio > 0)
        let ten = try #require(base.zoomReach(zoom: 10))
        #expect(ten.pickRadiusRef == 540)
        #expect(ten.windowRadiusRef == 900)
    }

    /// One plane-sized dot 250 px right of the prediction.
    private func farDotScene() -> (image: CGImage, dot: CGPoint) {
        let image = scene { cg in
            UIColor.white.setFill()
            cg.fill(CGRect(x: 788, y: 958, width: 5, height: 4))
        }
        return (image, CGPoint(x: 790.5, y: 960))
    }

    @Test func farSpeckIsOutOfReachAtOneXAndFoundWhenZoomedIn() {
        let (image, dot) = farDotScene()
        let wide = CatchPhotoSnapper.fallbackStages(
            in: image, predictedPhotoPoint: Self.predicted, zoom: 1, contrailPlausible: false)
        #expect(wide.point == nil)
        #expect(wide.speck?.abstain == .tooFar)
        #expect(wide.speckZoom == nil)
        let zoomed = CatchPhotoSnapper.fallbackStages(
            in: image, predictedPhotoPoint: Self.predicted, zoom: 2.14, contrailPlausible: false)
        #expect(near(zoomed.point, dot, within: 4))
        #expect(zoomed.source == .speckZoom)
    }

    @Test func nearSpeckIsTheStandardStageWhateverTheZoom() {
        let image = scene { cg in
            UIColor.white.setFill()
            cg.fill(CGRect(x: 638, y: 958, width: 5, height: 4))
        }
        for zoom in [1.0, 3.0] {
            let found = CatchPhotoSnapper.fallbackStages(
                in: image, predictedPhotoPoint: Self.predicted, zoom: zoom,
                contrailPlausible: true)
            #expect(found.source == .speck)
            #expect(found.contrail == nil)
        }
    }

    @Test func zoomReachRefusesADotOnADarkSurface() {
        // A highlight on a car body or wall: smooth like sky, but far
        // darker than the sky in the same window.
        let image = scene { cg in
            UIColor(white: 0.12, alpha: 1).setFill()
            cg.fill(CGRect(x: 640, y: 810, width: 300, height: 300))
            UIColor(white: 0.6, alpha: 1).setFill()
            cg.fill(CGRect(x: 788, y: 958, width: 5, height: 4))
        }
        // Without the brightness gate the wide search does take it…
        var ungated = SkySpeckFinder.Params.default.zoomReach(zoom: 2.14)!
        ungated.minSkyRatio = 0
        #expect(SkySpeckFinder.search(in: image, predictedPhotoPoint: Self.predicted,
                                      params: ungated).point != nil)
        // …and with it, the catch keeps its prediction, and says why.
        let found = CatchPhotoSnapper.fallbackStages(
            in: image, predictedPhotoPoint: Self.predicted, zoom: 2.14,
            contrailPlausible: false)
        #expect(found.point == nil)
        #expect(found.speckZoom?.abstain == .notSky)
    }

    // MARK: - Stage order

    @Test func contrailStageRunsOnlyForAHighTarget() {
        let head = CGPoint(x: 620, y: 720)
        let image = scene { line($0, from: head, to: CGPoint(x: 1100, y: 100)) }
        let low = CatchPhotoSnapper.fallbackStages(
            in: image, predictedPhotoPoint: Self.predicted, zoom: 1, contrailPlausible: false)
        #expect(low.point == nil)
        #expect(low.contrail == nil)
        let high = CatchPhotoSnapper.fallbackStages(
            in: image, predictedPhotoPoint: Self.predicted, zoom: 1, contrailPlausible: true)
        #expect(near(high.point, head))
        #expect(high.source == .contrail)
    }

    @Test func onlyTheDetectorCountsAsModelEvidence() {
        for source in [CatchPhotoSnapper.Source.speck, .contrail, .speckZoom] {
            let snap = CatchPhotoSnapper.Snap(screenPoint: CGPoint(x: 1, y: 1), searched: true,
                                              photoWidthPx: 3024, source: source)
            #expect(!snap.detectorSawPlane)
        }
    }

    @Test func diagnosticsCarryTheContrailReason() throws {
        var diagnostics = CatchCaptureDiagnostics()
        diagnostics.apply(.init(outcome: "fallback", stage: nil, predicted: nil,
                                lostConflict: false, speckReason: "no_candidate",
                                speckRejects: nil, contrailReason: "too_far"))
        let decoded = try #require(CatchCaptureDiagnostics.from(json: diagnostics.jsonString()))
        #expect(decoded.contrailReason == "too_far")
    }
}

#if DEBUG
@Suite("DebugFocusHeal")
@MainActor
struct DebugFocusHealTests {
    @Test func movesOnlyTheNamedCatchAndSkipsBadPoints() throws {
        let data = Data("""
        [{"photoFilename": "a_1.jpg", "x": 0.25, "y": 0.75},
         {"photoFilename": "b_2.jpg", "x": 1.5, "y": 0.5},
         {"photoFilename": "missing.jpg", "x": 0.1, "y": 0.1}]
        """.utf8)
        let entries = try #require(DebugFocusHeal.entries(from: data))
        func fixture(_ name: String, x: Double, y: Double) -> Catch {
            Catch(icao24: "abc123", callsign: nil, model: nil, manufacturer: nil,
                  operatorName: nil, photoFilename: name, caughtAt: Date(),
                  observerLat: 0, observerLon: 0, slantDistanceMeters: 1000,
                  photoFocusX: x, photoFocusY: y)
        }
        let a = fixture("a_1.jpg", x: 0.9, y: 0.4)
        let b = fixture("b_2.jpg", x: 0.6, y: 0.6)
        // One of three entries found its catch, so the file would stay.
        #expect(DebugFocusHeal.apply(entries, to: [a, b]) == 1)
        #expect(a.photoFocusX == 0.25)
        #expect(a.photoFocusY == 0.75)
        #expect(b.photoFocusX == 0.6)
        #expect(DebugFocusHeal.entries(from: Data("not json".utf8)) == nil)
    }
}
#endif
