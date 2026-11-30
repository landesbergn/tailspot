//
//  CameraFOVTests.swift
//  TailspotTests
//
//  Two models: the shipped 56° x 72° (the default) and the lens-true
//  aspect-fill one (one focal length for both axes, behind the wrench).
//  These pin both, the zoom rule they share, and the tap inverse.
//

import CoreGraphics
import Foundation
import Testing

@testable import Tailspot

@Suite("CameraFOV")
struct CameraFOVTests {

    private static let iPhone16 = CGSize(width: 393, height: 852)

    private func tanHalf(_ deg: Double) -> Double { tan(deg / 2 * .pi / 180) }

    /// Points per unit tangent on each axis: equal means square pixels.
    private func focalLengths(_ fov: CameraFOV, _ size: CGSize) -> (fx: Double, fy: Double) {
        (Double(size.width) / 2 / tanHalf(fov.hfovDeg),
         Double(size.height) / 2 / tanHalf(fov.vfovDeg))
    }

    // MARK: - Shipped model (the default)

    @Test func shippedModelAtOneXIsWhatTheAppHasAlwaysUsed() {
        let fov = CameraFOV.effective(viewSize: Self.iPhone16)
        #expect(abs(fov.hfovDeg - 56) < 1e-9)
        #expect(abs(fov.vfovDeg - 72) < 1e-9)
        #expect(CameraFOV.effective(model: .shipped, viewSize: .zero, zoom: 1) == fov)
    }

    @Test func shippedModelZoomsByTheTangent() {
        let five = CameraFOV.shipped(zoom: 5)
        #expect(abs(tanHalf(five.vfovDeg) - tanHalf(72) / 5) < 1e-12)
        #expect(abs(tanHalf(five.hfovDeg) - tanHalf(56) / 5) < 1e-12)
        // A label's distance from the centre scales exactly with zoom.
        let size = Self.iPhone16
        func x(_ zoom: CGFloat) -> CGFloat? {
            let fov = CameraFOV.shipped(zoom: zoom)
            return Geo.screenPosition(
                targetBearingDeg: 2, targetElevationDeg: 0,
                phoneHeadingDeg: 0, cameraElevationDeg: 0,
                screenSize: size, hfovDeg: fov.hfovDeg, vfovDeg: fov.vfovDeg)
                .map { $0.x - size.width / 2 }
        }
        #expect(abs((x(4) ?? 0) - 4 * (x(1) ?? 0)) < 1e-6)
    }

    @Test func lensModelIsSelectable() {
        #expect(CameraFOV.effective(model: .lens, viewSize: Self.iPhone16, zoom: 2)
            == CameraFOV.aspectFill(viewSize: Self.iPhone16, zoom: 2))
    }

    // MARK: - Lens model

    @Test func tallViewFillsHeightAndCropsTheSides() {
        let fov = CameraFOV.aspectFill(viewSize: Self.iPhone16)
        #expect(abs(fov.vfovDeg - 72) < 1e-9)
        // 2·atan(tan 36° × 393/852) = 37.06°, not the old 56°.
        #expect(abs(fov.hfovDeg - 37.06) < 0.01)
    }

    @Test(arguments: [
        CGSize(width: 393, height: 852),   // iPhone 16
        CGSize(width: 440, height: 956),   // Pro Max
        CGSize(width: 375, height: 667),   // 9:16 exactly
        CGSize(width: 600, height: 800),   // wider than the capture frame
    ])
    func bothAxesShareOneFocalLength(size: CGSize) {
        for zoom in [1.0, 2.0, 5.0] as [CGFloat] {
            let f = focalLengths(CameraFOV.aspectFill(viewSize: size, zoom: zoom), size)
            #expect(abs(f.fx - f.fy) / f.fy < 1e-9)
        }
    }

    @Test func wideViewFillsWidthAndCropsTopAndBottom() {
        let size = CGSize(width: 600, height: 800)
        let fov = CameraFOV.aspectFill(viewSize: size)
        // The whole capture width shows: 2·atan(tan 36° × 9/16) = 44.46°.
        #expect(abs(fov.hfovDeg - CameraFOV.captureHfovDeg()) < 1e-9)
        #expect(abs(fov.hfovDeg - 44.46) < 0.01)
        #expect(fov.vfovDeg < 72)
    }

    @Test func zoomDividesTheTangentNotTheAngle() {
        let one = CameraFOV.aspectFill(viewSize: Self.iPhone16, zoom: 1)
        let five = CameraFOV.aspectFill(viewSize: Self.iPhone16, zoom: 5)
        #expect(abs(tanHalf(five.vfovDeg) - tanHalf(one.vfovDeg) / 5) < 1e-12)
        #expect(abs(tanHalf(five.hfovDeg) - tanHalf(one.hfovDeg) / 5) < 1e-12)
        // 72° / 5 = 14.4° would be about 13% too narrow.
        #expect(abs(five.vfovDeg - 16.54) < 0.01)
    }

    @Test func unsizedViewFallsBackToAPhoneShape() {
        #expect(CameraFOV.aspectFill(viewSize: .zero)
            == CameraFOV.aspectFill(viewSize: Self.iPhone16))
    }

    /// A plane 10° right of a level, north-facing camera sits where a real
    /// lens puts it: f·tan(10°) from the centre line, with f from the
    /// vertical axis. The old 56° constant drew it at 63% of that.
    @Test func offAxisPlaneLandsWhereTheLensPutsIt() throws {
        let size = Self.iPhone16
        let fov = CameraFOV.aspectFill(viewSize: size)
        let pos = try #require(Geo.screenPosition(
            targetBearingDeg: 10, targetElevationDeg: 0,
            phoneHeadingDeg: 0, cameraElevationDeg: 0,
            screenSize: size, hfovDeg: fov.hfovDeg, vfovDeg: fov.vfovDeg))
        let focal = Double(size.height) / 2 / tanHalf(72)
        #expect(abs(Double(pos.x - size.width / 2) - focal * tan(10 * .pi / 180)) < 1e-6)
        #expect(abs(pos.y - size.height / 2) < 1e-6)
    }

    /// What the screen cannot show is not on frame: 20° to the side is
    /// outside the 18.5° half-width (the old constant called it on frame).
    @Test func planeBeyondTheScreenEdgeIsOffFrame() {
        let size = Self.iPhone16
        let fov = CameraFOV.aspectFill(viewSize: size)
        #expect(Geo.screenPosition(
            targetBearingDeg: 20, targetElevationDeg: 0,
            phoneHeadingDeg: 0, cameraElevationDeg: 0,
            screenSize: size, hfovDeg: fov.hfovDeg, vfovDeg: fov.vfovDeg) == nil)
        #expect(Geo.screenPosition(
            targetBearingDeg: 18, targetElevationDeg: 0,
            phoneHeadingDeg: 0, cameraElevationDeg: 0,
            screenSize: size, hfovDeg: fov.hfovDeg, vfovDeg: fov.vfovDeg) != nil)
    }

    /// A tap on a drawn label maps back to that label's direction.
    @Test(arguments: [(8.0, 0.0), (-12.0, 0.0), (0.0, 20.0), (0.0, -15.0)])
    func tapInvertsTheProjection(azDeg: Double, elDeg: Double) throws {
        let size = Self.iPhone16
        for zoom in [1.0, 3.0] as [CGFloat] {
            let fov = CameraFOV.aspectFill(viewSize: size, zoom: zoom)
            let az = azDeg / Double(zoom), el = elDeg / Double(zoom)
            let pos = try #require(Geo.screenPosition(
                targetBearingDeg: az, targetElevationDeg: el,
                phoneHeadingDeg: 0, cameraElevationDeg: 0,
                screenSize: size, hfovDeg: fov.hfovDeg, vfovDeg: fov.vfovDeg))
            let back = fov.angularOffsetDeg(of: pos, in: size)
            #expect(abs(back.az - az) < 1e-6)
            #expect(abs(back.el - el) < 1e-6)
        }
    }

    @Test func centreTapIsTheViewAxis() {
        let fov = CameraFOV.aspectFill(viewSize: Self.iPhone16)
        let c = fov.angularOffsetDeg(of: CGPoint(x: 196.5, y: 426), in: Self.iPhone16)
        #expect(abs(c.az) < 1e-9 && abs(c.el) < 1e-9)
    }

    /// The still is wider than the screen shows, so a plane's size in photo
    /// pixels is measured against the still's own width.
    @Test func captureWidthIsWiderThanTheScreenShows() {
        let view = CameraFOV.aspectFill(viewSize: Self.iPhone16, zoom: 2)
        #expect(CameraFOV.captureHfovDeg(zoom: 2) > view.hfovDeg)
    }
}
