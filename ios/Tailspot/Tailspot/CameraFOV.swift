//
//  CameraFOV.swift
//  Tailspot
//
//  The field of view the projection math uses, in one place.
//
//  Two models:
//
//  `.shipped` is what the app has always drawn with: 56° x 72° at 1x.
//  72° matches the camera vertically. 56° does not match it horizontally:
//  the preview is the 16:9 video format drawn aspect-fill, so the screen
//  really shows about 37° across, and the shipped width draws every plane
//  at about 63% of its true distance from the centre line.
//
//  `.lens` is the physically right one (`aspectFill`): one focal length
//  for both axes, derived from the view's shape.
//
//  Why `.shipped` is still the default. Measured 2026-11-29 on 153
//  hand-labeled catch photos whose bracket was the geometric prediction:
//  predicted = 1.00 x true vertically, 0.61 x true horizontally (0.63
//  expected), so the width is wrong. But the compass is the larger error
//  (about 7° to 9° sideways), people aim near the centre, and a model
//  that pulls predictions toward the centre hides part of that error. On
//  the same photos the lens model put the bracket FARTHER from the plane
//  (median 32 pt -> 43 pt; plane inside the bracket 66% -> 55%), and it
//  would call a centred plane off frame whenever the compass is more than
//  18.5° out instead of 28°. So `.lens` waits behind the Debug wrench row
//  until the heading error is smaller; see PLAN section 9.
//
//  Zoom is digital (`videoZoomFactor`): it crops the frame, which divides
//  the TANGENT of the half-angle, not the angle. Both models use the
//  tangent. (Dividing the angle, as shipped before, drew labels 12% too
//  far from the centre at 2x and 16% at 5x.)
//

import CoreGraphics
import Foundation

nonisolated struct CameraFOV: Equatable, Sendable {
    /// Full horizontal / vertical angle of the displayed view, degrees.
    let hfovDeg: Double
    let vfovDeg: Double

    /// Which model the overlay draws with. See the file header.
    enum Model: String, Sendable {
        case shipped
        case lens
    }

    /// The shipped model's angles at 1x.
    static let shippedHfovDeg: Double = 56
    static let shippedVfovDeg: Double = 72

    /// Long-side field of view of the capture format at 1x (the main wide
    /// camera's 16:9 video format). Field-fitted on the iPhone 16; the
    /// device's own number rides `catch_pipeline_timing` as
    /// `camera_fov_deg` so other lenses can be checked before this is made
    /// per-device.
    static let longSideFovDeg: Double = 72
    /// Portrait width / height of the capture format (16:9 video, and the
    /// stills it produces: 1728 x 3072).
    static let captureAspect: Double = 9.0 / 16.0
    /// View shape used before layout has produced a size (iPhone 16).
    static let fallbackViewAspect: Double = 393.0 / 852.0

    /// The field of view for a model, view and digital zoom factor.
    static func effective(
        model: Model = .shipped, viewSize: CGSize, zoom: CGFloat = 1
    ) -> CameraFOV {
        switch model {
        case .shipped: return shipped(zoom: zoom)
        case .lens: return aspectFill(viewSize: viewSize, zoom: zoom)
        }
    }

    /// The shipped 56° x 72° view at a digital zoom factor.
    static func shipped(zoom: CGFloat = 1) -> CameraFOV {
        let z = max(Double(zoom), 0.01)
        func zoomed(_ deg: Double) -> Double {
            2 * atan(tan(deg / 2 * .pi / 180) / z) * 180 / .pi
        }
        return CameraFOV(hfovDeg: zoomed(shippedHfovDeg), vfovDeg: zoomed(shippedVfovDeg))
    }

    /// The view's field of view when the capture format fills it
    /// (`.resizeAspectFill`) at a digital zoom factor.
    static func aspectFill(
        viewSize: CGSize,
        zoom: CGFloat = 1,
        longSideFovDeg: Double = CameraFOV.longSideFovDeg,
        captureAspect: Double = CameraFOV.captureAspect
    ) -> CameraFOV {
        let viewAspect: Double = viewSize.width > 0 && viewSize.height > 0
            ? Double(viewSize.width / viewSize.height)
            : fallbackViewAspect
        let z = max(Double(zoom), 0.01)
        // Half-angle tangents of the whole capture frame at this zoom.
        let captureTanV = tan(longSideFovDeg / 2 * .pi / 180) / z
        let captureTanH = captureTanV * captureAspect
        let tanH: Double
        let tanV: Double
        if viewAspect <= captureAspect {
            // View is taller than the frame: height fills, sides crop.
            tanV = captureTanV
            tanH = captureTanV * viewAspect
        } else {
            // View is wider than the frame: width fills, top/bottom crop.
            tanH = captureTanH
            tanV = captureTanH / viewAspect
        }
        return CameraFOV(
            hfovDeg: 2 * atan(tanH) * 180 / .pi,
            vfovDeg: 2 * atan(tanV) * 180 / .pi
        )
    }

    /// Horizontal field of view of the whole captured still at a zoom
    /// factor. The still is wider than the screen shows, so sizes measured
    /// in photo pixels use this, not the view's `hfovDeg`.
    static func captureHfovDeg(zoom: CGFloat = 1) -> Double {
        let z = max(Double(zoom), 0.01)
        return 2 * atan(tan(longSideFovDeg / 2 * .pi / 180) * captureAspect / z) * 180 / .pi
    }

    /// Angular offset (degrees right, degrees up) of a point in the view
    /// from the view axis. The inverse of the pinhole projection for a
    /// point, so a tap maps to the same direction a label there was drawn
    /// from.
    func angularOffsetDeg(of point: CGPoint, in viewSize: CGSize) -> (az: Double, el: Double) {
        guard viewSize.width > 0, viewSize.height > 0 else { return (0, 0) }
        let xRel = Double(point.x / viewSize.width) * 2 - 1
        let yRel = 1 - Double(point.y / viewSize.height) * 2
        let az = atan(xRel * tan(hfovDeg / 2 * .pi / 180)) * 180 / .pi
        let el = atan(yRel * tan(vfovDeg / 2 * .pi / 180)) * 180 / .pi
        return (az, el)
    }
}
