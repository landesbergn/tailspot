//
//  CatchSharePhotoTests.swift
//  TailspotTests
//
//  The photo share image: crop geometry (plane brought to the target spot
//  without exposing an edge), the tag's words, and the share sheet's page
//  list (Photo only with a local photo).
//

import Testing
import CoreGraphics
import Foundation
import SwiftUI
import UIKit
@testable import Tailspot

@Suite("Catch share photo")
struct CatchSharePhotoTests {
    private let canvas = CGSize(width: 360, height: 450)
    /// A saved portrait catch photo (9:16 at the 3072 px cap).
    private let photo = CGSize(width: 1728, height: 3072)

    private func landed(_ l: FocusFill.Layout, _ focus: CGPoint) -> CGPoint {
        CGPoint(x: l.origin.x + focus.x * l.size.width,
                y: l.origin.y + focus.y * l.size.height)
    }

    private func coversCanvas(_ l: FocusFill.Layout) -> Bool {
        l.origin.x <= 0.0001 && l.origin.y <= 0.0001
            && l.origin.x + l.size.width >= canvas.width - 0.0001
            && l.origin.y + l.size.height >= canvas.height - 0.0001
    }

    @Test func centredPlaneLandsOnTargetAtPlainFill() {
        let focus = CGPoint(x: 0.5, y: 0.5)
        let l = CatchSharePhotoLayout.layout(imageSize: photo, canvas: canvas, focus: focus)
        // Width-limited fill: 360 / 1728.
        #expect(abs(l.size.width - canvas.width) < 0.01)
        let p = landed(l, focus)
        #expect(abs(p.x - canvas.width * CatchSharePhotoLayout.target.x) < 0.01)
        #expect(abs(p.y - canvas.height * CatchSharePhotoLayout.target.y) < 0.01)
        #expect(coversCanvas(l))
    }

    @Test func offCentrePlaneZoomsInToReachTheMiddle() {
        let focus = CGPoint(x: 0.41, y: 0.5)
        let l = CatchSharePhotoLayout.layout(imageSize: photo, canvas: canvas, focus: focus)
        #expect(l.size.width > canvas.width)
        let p = landed(l, focus)
        #expect(abs(p.x - canvas.width / 2) < 0.01)
        #expect(coversCanvas(l))
    }

    @Test func edgePlaneIsCappedAndNeverExposesBackground() {
        let focus = CGPoint(x: 0.98, y: 0.02)
        let l = CatchSharePhotoLayout.layout(imageSize: photo, canvas: canvas, focus: focus)
        let fill = canvas.width / photo.width
        #expect(l.size.width <= photo.width * fill * CatchSharePhotoLayout.maxAutoZoom + 0.01)
        #expect(coversCanvas(l))
        // It still moves toward the plane: the right edge is flush.
        #expect(abs(l.origin.x + l.size.width - canvas.width) < 0.01)
        #expect(abs(l.origin.y) < 0.01)
    }

    @Test func noFocusCentreCrops() {
        let l = CatchSharePhotoLayout.layout(imageSize: photo, canvas: canvas, focus: nil)
        #expect(abs(l.size.width - canvas.width) < 0.01)
        let p = landed(l, CGPoint(x: 0.5, y: 0.5))
        #expect(abs(p.y - canvas.height / 2) < 0.01)
        #expect(coversCanvas(l))
    }

    @Test func landscapePhotoStillCovers() {
        let l = CatchSharePhotoLayout.layout(imageSize: CGSize(width: 3072, height: 1728),
                                             canvas: canvas, focus: CGPoint(x: 0.3, y: 0.6))
        #expect(coversCanvas(l))
    }

    @Test func degenerateSizesReturnTheCanvas() {
        let l = CatchSharePhotoLayout.layout(imageSize: .zero, canvas: canvas, focus: nil)
        #expect(l.size == canvas)
        #expect(l.origin == .zero)
    }

    // MARK: - Does the bracket land in the open sky?

    /// Where the baked bracket box lands on the canvas, for a photo
    /// composed on an iPhone-sized screen. `CatchPhotoComposer` draws a
    /// `bracketScreenBoxSize` square around the focus, scaled into photo
    /// pixels by the screen→photo aspect-fill transform.
    private func bracketBox(focus: CGPoint, photo: CGSize = CGSize(width: 1728, height: 3072),
                            screen: CGSize = CGSize(width: 393, height: 852)) -> CGRect {
        let l = CatchSharePhotoLayout.layout(imageSize: photo, canvas: canvas, focus: focus)
        let scale = l.size.width / photo.width
        let boxPx = CatchPhotoComposer.bracketScreenBoxSize
            / AspectFillTransform(screenSize: screen, photoSize: photo).scale
        let side = boxPx * scale
        let c = landed(l, focus)
        return CGRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side)
    }

    /// The open photo above the tag.
    private var sky: CGRect {
        CGRect(x: 0, y: 0, width: canvas.width,
               height: canvas.height * CatchSharePhotoLayout.tagClearance)
    }

    /// Focus points of 252 real catches (Noah's phone, Aug 2026 pull).
    private static let realFocus: [(Double, Double)] = [
        (0.133, 0.441), (0.155, 0.402), (0.224, 0.826), (0.227, 0.574), (0.254, 0.531), (0.267,
        0.403), (0.268, 0.398), (0.268, 0.515), (0.278, 0.243), (0.287, 0.436), (0.289, 0.546),
        (0.304, 0.478), (0.306, 0.594), (0.31, 0.366), (0.31, 0.553), (0.311, 0.526), (0.316,
        0.396), (0.317, 0.484), (0.317, 0.655), (0.321, 0.384), (0.322, 0.61), (0.329, 0.43),
        (0.33, 0.396), (0.331, 0.472), (0.332, 0.46), (0.334, 0.422), (0.334, 0.535), (0.337,
        0.482), (0.34, 0.529), (0.345, 0.423), (0.348, 0.558), (0.356, 0.46), (0.357, 0.559),
        (0.363, 0.44), (0.37, 0.563), (0.372, 0.518), (0.373, 0.405), (0.375, 0.631), (0.376,
        0.533), (0.384, 0.43), (0.384, 0.654), (0.385, 0.29), (0.385, 0.423), (0.387, 0.414),
        (0.39, 0.32), (0.394, 0.455), (0.396, 0.412), (0.398, 0.267), (0.398, 0.356), (0.4,
        0.471), (0.4, 0.529), (0.4, 0.529), (0.41, 0.464), (0.41, 0.551), (0.412, 0.475),
        (0.415, 0.495), (0.417, 0.516), (0.42, 0.404), (0.42, 0.464), (0.421, 0.611), (0.422,
        0.495), (0.427, 0.15), (0.428, 0.562), (0.429, 0.454), (0.429, 0.475), (0.429, 0.49),
        (0.43, 0.702), (0.431, 0.487), (0.432, 0.502), (0.436, 0.463), (0.437, 0.274), (0.437,
        0.524), (0.44, 0.42), (0.442, 0.77), (0.443, 0.381), (0.443, 0.499), (0.446, 0.447),
        (0.447, 0.476), (0.447, 0.678), (0.449, 0.262), (0.449, 0.295), (0.452, 0.384), (0.452,
        0.547), (0.453, 0.44), (0.455, 0.386), (0.456, 0.495), (0.458, 0.553), (0.458, 0.585),
        (0.46, 0.509), (0.461, 0.475), (0.461, 0.484), (0.462, 0.332), (0.463, 0.444), (0.463,
        0.509), (0.467, 0.374), (0.467, 0.477), (0.469, 0.52), (0.47, 0.401), (0.47, 0.48),
        (0.471, 0.398), (0.474, 0.408), (0.474, 0.512), (0.475, 0.449), (0.475, 0.493), (0.477,
        0.473), (0.479, 0.409), (0.481, 0.414), (0.484, 0.637), (0.487, 0.595), (0.492, 0.445),
        (0.492, 0.459), (0.492, 0.481), (0.493, 0.467), (0.494, 0.347), (0.495, 0.521), (0.496,
        0.468), (0.497, 0.354), (0.497, 0.547), (0.499, 0.505), (0.5, 0.64), (0.501, 0.474),
        (0.502, 0.446), (0.502, 0.473), (0.502, 0.479), (0.503, 0.5), (0.505, 0.42), (0.506,
        0.44), (0.508, 0.398), (0.509, 0.484), (0.51, 0.667), (0.512, 0.437), (0.515, 0.34),
        (0.515, 0.358), (0.515, 0.372), (0.515, 0.551), (0.517, 0.484), (0.519, 0.44), (0.522,
        0.461), (0.522, 0.474), (0.522, 0.476), (0.522, 0.627), (0.523, 0.358), (0.524, 0.361),
        (0.524, 0.412), (0.525, 0.251), (0.527, 0.317), (0.529, 0.46), (0.529, 0.627), (0.53,
        0.324), (0.53, 0.516), (0.532, 0.476), (0.532, 0.522), (0.536, 0.442), (0.537, 0.469),
        (0.541, 0.533), (0.542, 0.403), (0.544, 0.418), (0.545, 0.485), (0.548, 0.612), (0.549,
        0.379), (0.549, 0.464), (0.55, 0.656), (0.551, 0.441), (0.551, 0.53), (0.552, 0.476),
        (0.552, 0.537), (0.553, 0.332), (0.555, 0.453), (0.555, 0.491), (0.556, 0.527), (0.557,
        0.564), (0.558, 0.313), (0.56, 0.251), (0.561, 0.513), (0.561, 0.529), (0.562, 0.504),
        (0.563, 0.432), (0.564, 0.47), (0.566, 0.288), (0.567, 0.348), (0.571, 0.563), (0.573,
        0.364), (0.575, 0.534), (0.579, 0.35), (0.579, 0.54), (0.584, 0.532), (0.584, 0.576),
        (0.586, 0.422), (0.589, 0.234), (0.589, 0.604), (0.59, 0.326), (0.591, 0.401), (0.592,
        0.466), (0.598, 0.468), (0.598, 0.523), (0.599, 0.327), (0.602, 0.413), (0.603, 0.445),
        (0.606, 0.276), (0.606, 0.529), (0.611, 0.403), (0.611, 0.498), (0.612, 0.417), (0.612,
        0.515), (0.613, 0.565), (0.616, 0.432), (0.617, 0.55), (0.619, 0.629), (0.622, 0.511),
        (0.625, 0.451), (0.631, 0.73), (0.634, 0.485), (0.634, 0.589), (0.64, 0.341), (0.644,
        0.49), (0.645, 0.411), (0.645, 0.483), (0.649, 0.372), (0.65, 0.39), (0.655, 0.594),
        (0.657, 0.553), (0.659, 0.362), (0.666, 0.331), (0.677, 0.432), (0.68, 0.347), (0.682,
        0.582), (0.688, 0.587), (0.691, 0.498), (0.696, 0.408), (0.702, 0.43), (0.716, 0.393),
        (0.717, 0.422), (0.718, 0.559), (0.72, 0.575), (0.725, 0.387), (0.726, 0.319), (0.728,
        0.741), (0.731, 0.358), (0.735, 0.536), (0.737, 0.349), (0.744, 0.545), (0.747, 0.46),
        (0.777, 0.29), (0.78, 0.368), (0.782, 0.229), (0.801, 0.494), (0.807, 0.536), (0.818,
        0.503), (0.821, 0.262), (0.826, 0.521), (0.894, 0.528), (0.901, 0.766)
    ]

    @Test func realCatchesKeepTheirBracketInTheSky() {
        var whole = 0
        for (x, y) in Self.realFocus {
            let focus = CGPoint(x: x, y: y)
            let box = bracketBox(focus: focus)
            // The plane itself is always above the tag and on the canvas.
            #expect(sky.contains(CGPoint(x: box.midX, y: box.midY)), "plane hidden at \(x), \(y)")
            if sky.contains(box) { whole += 1 }
        }
        // The whole bracket shows on at least 97% (248 of 252 when tuned).
        // The rest are planes in the outer ~10% at a side or the bottom
        // quarter of the photo, where no crop can clear both edge and tag.
        #expect(Double(whole) / Double(Self.realFocus.count) >= 0.97, "whole bracket on \(whole)")
    }

    @Test(arguments: [
        CGPoint(x: 196, y: 426), CGPoint(x: 120, y: 300), CGPoint(x: 280, y: 520),
        CGPoint(x: 90, y: 600), CGPoint(x: 310, y: 220), CGPoint(x: 196, y: 120),
    ])
    func composedBracketLandsInTheSky(screenPoint: CGPoint) throws {
        // The same focus the composer stores for a bracket drawn at this
        // screen point (iPhone 16 screen, 9:16 capped still).
        let photo = CGSize(width: 1728, height: 3072)
        let focus = CatchPhotoComposer.normalizedFocus(
            overlay: .init(screenPosition: screenPoint, screenSize: CGSize(width: 393, height: 852)),
            photoSize: photo)
        let box = bracketBox(focus: focus, photo: photo)
        #expect(sky.contains(box), "bracket \(box) for screen point \(screenPoint)")
    }

    @Test func lowAimKeepsThePlaneAboveTheTag() {
        // Aimed in the bottom quarter of the screen, the crop can't lift
        // the whole bracket clear of the tag, but the plane stays in view.
        let focus = CatchPhotoComposer.normalizedFocus(
            overlay: .init(screenPosition: CGPoint(x: 196, y: 700),
                           screenSize: CGSize(width: 393, height: 852)),
            photoSize: CGSize(width: 1728, height: 3072))
        let box = bracketBox(focus: focus)
        #expect(sky.contains(CGPoint(x: box.midX, y: box.midY)))
    }

    @Test func legacyTenEightyPhotosCropTheSameWay() {
        // Older catches saved 1080×1920 stills; the crop is resolution-free.
        let a = CatchSharePhotoLayout.layout(imageSize: CGSize(width: 1080, height: 1920),
                                             canvas: canvas, focus: CGPoint(x: 0.4, y: 0.55))
        let b = CatchSharePhotoLayout.layout(imageSize: CGSize(width: 1728, height: 3072),
                                             canvas: canvas, focus: CGPoint(x: 0.4, y: 0.55))
        #expect(abs(a.size.width - b.size.width) < 0.01)
        #expect(abs(a.origin.x - b.origin.x) < 0.01)
        #expect(abs(a.origin.y - b.origin.y) < 0.01)
    }

    /// The tag really does start below `tagClearance`: render the card over
    /// a plain white photo and find the first dark row down a column inside
    /// the tag's left padding (border and fill only, no text).
    @Test @MainActor func tagStartsBelowTheClearanceLine() throws {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 1080, height: 1920)).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1080, height: 1920))
        }
        for model in ["E-6 Mercury", "Boeing 737 MAX 8"] {
            let plane = CardPlane(callsign: nil, model: model, carrier: "US Navy", rarity: .legendary,
                                  type: .mil, altText: "1,801 ft", speedText: "135 kt", distText: "1.3 km",
                                  photoFocus: CGPoint(x: 0.5, y: 0.5))
            let r = ImageRenderer(content: CatchSharePhotoCard(plane: plane, photo: photo)
                .environment(\.replayMaskingDisabled, true))
            r.scale = 1
            let cg = try #require(r.cgImage)
            #expect(cg.height == Int(canvas.height))
            let tagTop = try #require(firstDarkRow(cg, x: 40, from: 150))
            #expect(CGFloat(tagTop) >= canvas.height * CatchSharePhotoLayout.tagClearance,
                    "tag top \(tagTop) for \(model)")
        }
    }

    private func firstDarkRow(_ cg: CGImage, x: Int, from y0: Int) -> Int? {
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        for y in y0..<h {
            let i = (y * w + x) * 4
            let lum = (Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2])) / 3
            if lum < 120 { return y }
        }
        return nil
    }

    // MARK: - Story size (9:16)

    private let storyCanvas = ShareFormat.story.canvas

    /// `bracketBox` on the story canvas, with the story target.
    private func storyBracketBox(focus: CGPoint) -> CGRect {
        let screen = CGSize(width: 393, height: 852)
        let l = CatchSharePhotoLayout.layout(imageSize: photo, focus: focus, format: .story)
        let side = CatchPhotoComposer.bracketScreenBoxSize
            / AspectFillTransform(screenSize: screen, photoSize: photo).scale
            * (l.size.width / photo.width)
        let c = landed(l, focus)
        return CGRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side)
    }

    /// What Instagram leaves uncovered above the tag: below the account
    /// row (top 250 of 1920 px) and above `storyTagClearance`.
    private var storySky: CGRect {
        let top = storyCanvas.height * 250 / 1920
        return CGRect(x: 0, y: top, width: storyCanvas.width,
                      height: storyCanvas.height * CatchSharePhotoLayout.storyTagClearance - top)
    }

    @Test func storyCropCoversTheCanvasAndCentresThePlane() {
        let focus = CGPoint(x: 0.5, y: 0.5)
        let l = CatchSharePhotoLayout.layout(imageSize: photo, focus: focus, format: .story)
        #expect(l.origin.x <= 0.0001 && l.origin.y <= 0.0001)
        #expect(l.origin.x + l.size.width >= storyCanvas.width - 0.0001)
        #expect(l.origin.y + l.size.height >= storyCanvas.height - 0.0001)
        let p = landed(l, focus)
        #expect(abs(p.x - storyCanvas.width * 0.5) < 0.5)
        #expect(abs(p.y - storyCanvas.height * CatchSharePhotoLayout.storyTarget.y) < 0.5)
    }

    @Test func realCatchesKeepTheirBracketInTheStorySky() {
        var whole = 0, planeShown = 0
        for (x, y) in Self.realFocus {
            let box = storyBracketBox(focus: CGPoint(x: x, y: y))
            if storySky.contains(CGPoint(x: box.midX, y: box.midY)) { planeShown += 1 }
            if storySky.contains(box) { whole += 1 }
        }
        // 251 of 252 when tuned: the one miss is a plane in the bottom
        // fifth of the photo, which no crop lifts above the tag.
        #expect(planeShown >= Self.realFocus.count - 1, "plane shown on \(planeShown)")
        // The whole bracket, clear of Instagram's account row and the tag.
        #expect(Double(whole) / Double(Self.realFocus.count) >= 0.93, "whole bracket on \(whole)")
    }

    /// The story tag starts below `storyTagClearance` and the whole tag and
    /// footer end above the band Instagram's reply bar covers.
    @Test @MainActor func storyTagSitsBetweenTheClearanceLineAndTheReplyBar() throws {
        let white = UIGraphicsImageRenderer(size: CGSize(width: 1080, height: 1920)).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1080, height: 1920))
        }
        for model in ["E-6 Mercury", "Boeing 737 MAX 8"] {
            let plane = CardPlane(callsign: nil, model: model, carrier: "US Navy", rarity: .legendary,
                                  type: .mil, altText: "1,801 ft", speedText: "135 kt", distText: "1.3 km",
                                  photoFocus: CGPoint(x: 0.5, y: 0.5))
            let r = ImageRenderer(content: CatchSharePhotoCard(plane: plane, photo: white, format: .story)
                .environment(\.replayMaskingDisabled, true))
            r.scale = 1
            let cg = try #require(r.cgImage)
            #expect(cg.width == 360 && cg.height == 640)
            let tagTop = try #require(firstDarkRow(cg, x: 40, from: 200))
            #expect(CGFloat(tagTop) >= 640 * CatchSharePhotoLayout.storyTagClearance,
                    "tag top \(tagTop) for \(model)")
            #expect(CGFloat(tagTop) <= 640 * 0.66, "tag top \(tagTop) for \(model)")
        }
    }

    // MARK: - Seal and place pill (layout N, 2026-12-15)

    private func whitePhoto() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1080, height: 1920)).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1080, height: 1920))
        }
    }

    @MainActor
    private func render(_ plane: CardPlane, _ format: ShareFormat) throws -> CGImage {
        let r = ImageRenderer(content: CatchSharePhotoCard(plane: plane, photo: whitePhoto(), format: format)
            .environment(\.replayMaskingDisabled, true))
        r.scale = 1
        return try #require(r.cgImage)
    }

    private func sealPlane(model: String, place: String? = nil, points: Int? = nil) -> CardPlane {
        CardPlane(callsign: nil, model: model, carrier: "Southwest Airlines", rarity: .legendary,
                  type: .mil, altText: "1,801 ft", speedText: "135 kt", distText: "1.3 km",
                  photoFocus: CGPoint(x: 0.5, y: 0.5), serverPoints: points,
                  registration: "N8675A", placeName: place)
    }

    /// The seal pokes above the tag, but only by `sealRise`, and a
    /// two-line type name does not lift it any further: the tag grows up
    /// around it. Found by the first dark row (the seal's ink ring) down
    /// the column through the seal's centre.
    @Test(arguments: [ShareFormat.post, .story])
    @MainActor func sealRisesNoHigherThanItsAllowance(format: ShareFormat) throws {
        let size = format.canvas
        // Right margin 8 units, seal inset 3.3, radius 9.7 (of 3.6 pt).
        let sealX = Int(size.width - (8 + 3.3 + 9.7) * 3.6)
        let limit = size.height * CatchSharePhotoLayout.tagClearance(for: format)
            - size.width * CatchSharePhotoLayout.sealRise
        var tops: [Int] = []
        for model in ["E-6 Mercury", "Boeing 737 MAX 8", "McDonnell Douglas KC-10 Extender"] {
            let cg = try render(sealPlane(model: model), format)
            let sealTop = try #require(firstDarkRow(cg, x: sealX, from: 150))
            let tagTop = try #require(firstDarkRow(cg, x: 40, from: 150))
            #expect(CGFloat(sealTop) >= limit, "seal top \(sealTop) for \(model)")
            // It is the seal we found, not the tag: it starts above the
            // tag's edge or, for a two-line name, at most level with it.
            #expect(sealTop <= tagTop + 2, "seal \(sealTop) vs tag \(tagTop) for \(model)")
            tops.append(sealTop)
        }
        // Same height on the canvas whatever the name's length.
        #expect((tops.max() ?? 0) - (tops.min() ?? 0) <= 2, "seal tops \(tops)")
    }

    /// The seal stands above the tag's corner, in sky the bracket can
    /// reach when the crop zooms in on an off-centre plane. With the plane
    /// target where it is, the bracket's bottom-right corner stays out
    /// from under the seal on real catches (251 of 252 on each size when
    /// tuned; at the old 0.40 target the 4:5 size lost 1 in 10).
    @Test(arguments: [ShareFormat.post, .story])
    @MainActor func realCatchesKeepTheirBracketCornerClearOfTheSeal(format: ShareFormat) throws {
        // The seal's disc as rendered: right margin 8 units, inset 3.3,
        // radius 9.7 (of 3.6 pt); its top is the ink ring's first row,
        // less the 0.35-unit outer ring.
        let size = format.canvas
        let radius = 9.7 * 3.6
        let centerX = size.width - (8 + 3.3) * 3.6 - radius
        let cg = try render(sealPlane(model: "E-6 Mercury"), format)
        let ringTop = try #require(firstDarkRow(cg, x: Int(centerX), from: 150))
        let center = CGPoint(x: centerX, y: CGFloat(ringTop) - 0.35 * 3.6 + radius)
        let tagTop = size.height * CatchSharePhotoLayout.tagClearance(for: format)
        var covered = 0
        for (x, y) in Self.realFocus {
            let focus = CGPoint(x: x, y: y)
            let box = format == .story ? storyBracketBox(focus: focus) : bracketBox(focus: focus)
            // A corner already under the tag is the other tests' business.
            guard box.maxY <= tagTop else { continue }
            if hypot(box.maxX - center.x, box.maxY - center.y) < radius + 1.5 { covered += 1 }
        }
        #expect(covered <= 3, "seal covers the bracket corner on \(covered)")
    }

    /// The story's place pill ends above the bracket on real catches. The
    /// one miss when tuned is a plane in the top sixth of the photo.
    @Test func storyPlacePillStaysAboveTheBracket() {
        let bottom = CatchSharePhotoLayout.placeBottom(for: .story)
        let under = Self.realFocus.filter { storyBracketBox(focus: CGPoint(x: $0.0, y: $0.1)).minY < bottom }
        #expect(under.count <= 2, "pill over the bracket on \(under.count)")
    }

    /// A four-digit total still fits inside the seal: the ring's ink is
    /// unbroken at the seal's left and right extremes.
    @Test @MainActor func sealHoldsALargeTotal() throws {
        let a = try render(sealPlane(model: "E-6 Mercury", points: 500), .post)
        let b = try render(sealPlane(model: "E-6 Mercury", points: 12_345), .post)
        let sealX = Int(360 - (8 + 3.3 + 9.7) * 3.6)
        #expect(firstDarkRow(a, x: sealX, from: 150) == firstDarkRow(b, x: sealX, from: 150))
        // Nothing dark lands right of the seal in the sky above the tag.
        let right = Int(360 - 8 * 3.6 - 3.3 * 3.6) + 2
        let tagTop = try #require(firstDarkRow(b, x: 40, from: 150))
        let stray = try #require(firstDarkRow(b, x: right, from: 150))
        #expect(stray >= tagTop - 1)
    }

    /// The place pill sits at `placeTop` (under Instagram's account row on
    /// a story) and is left out when the catch has no place.
    @Test(arguments: [ShareFormat.post, .story])
    @MainActor func placePillSitsAtTheTopOrIsLeftOut(format: ShareFormat) throws {
        let top = CatchSharePhotoLayout.placeTop(for: format)
        if format == .story { #expect(top >= format.canvas.height * 250 / 1920) }
        // Just inside the pill's left end for this name, clear of the pin.
        let with = try render(sealPlane(model: "E-6 Mercury", place: "Berkeley, CA"), format)
        let pillTop = try #require(firstDarkRow(with, x: 180, from: 12))
        #expect(abs(CGFloat(pillTop) - top) <= 3, "pill top \(pillTop), wanted \(top)")
        let without = try render(sealPlane(model: "E-6 Mercury", place: "  "), format)
        let first = try #require(firstDarkRow(without, x: 180, from: 12))
        #expect(CGFloat(first) > format.canvas.height * 0.5, "first dark row \(first)")
    }

    /// The longest place name is cut, not allowed to reach the margins.
    @Test @MainActor func longPlaceNameStaysInsideTheMargins() throws {
        let cg = try render(sealPlane(model: "E-6 Mercury",
                                      place: "Llanfairpwllgwyngyll, Isle of Anglesey, Wales"), .post)
        let y0 = Int(CatchSharePhotoLayout.placeTop(for: .post))
        // Columns inside the 8-unit side margins stay light through the pill's rows.
        for x in [10, 26, 334, 350] {
            let first = try #require(firstDarkRow(cg, x: x, from: 12))
            #expect(first > y0 + 30, "dark at x \(x), row \(first)")
        }
        #expect(try #require(firstDarkRow(cg, x: 180, from: 12)) <= y0 + 3)
    }

    @Test func twoPagesEachInTwoSizes() {
        #expect(SharePage.available(hasLocalPhoto: true) == [.photo, .post])
        #expect(SharePage.available(hasLocalPhoto: false) == [.post])
        #expect(SharePage.photo.shape(.post) == .photo)
        #expect(SharePage.photo.shape(.story) == .photoStory)
        #expect(SharePage.post.shape(.post) == .post)
        #expect(SharePage.post.shape(.story) == .story)
        #expect(SharePage.photo.title == "Photo")
        #expect(SharePage.post.title == "Card")
        // The funnel's format strings, kept from when each was a page.
        #expect(SharePage.allCases.map(\.rawValue) == ["photo", "post", "story", "photo_story"])
    }

    // MARK: - Words

    @Test func titleIsTheModelInCaps() {
        #expect(CatchSharePhotoText.title(model: "E-6 Mercury") == "E-6 MERCURY")
        #expect(CatchSharePhotoText.title(model: "  ") == "UNKNOWN AIRCRAFT")
        #expect(CatchSharePhotoText.title(model: nil) == "UNKNOWN AIRCRAFT")
    }

    @Test func subtitleIsOperatorThenTail() {
        #expect(CatchSharePhotoText.subtitle(carrier: "US Navy", registration: "164387")
                == "US NAVY · 164387")
        #expect(CatchSharePhotoText.subtitle(carrier: "Southwest Airlines", registration: " n8675a ")
                == "SOUTHWEST AIRLINES · N8675A")
        // Either half alone; nothing at all leaves the line out.
        #expect(CatchSharePhotoText.subtitle(carrier: "Private", registration: nil) == "PRIVATE")
        #expect(CatchSharePhotoText.subtitle(carrier: " ", registration: "N1") == "N1")
        #expect(CatchSharePhotoText.subtitle(carrier: nil, registration: "  ") == nil)
    }

    @Test func placeIsCapsOrLeftOut() {
        #expect(CatchSharePhotoText.place("San Francisco, CA") == "SAN FRANCISCO, CA")
        #expect(CatchSharePhotoText.place("  ") == nil)
        #expect(CatchSharePhotoText.place(nil) == nil)
    }

    @Test func scoreIsThePlusSignAndTheTotal() {
        #expect(CatchSharePhotoText.score(points: 500) == "+500")
        // The seal prints the card's own total: base plus bonuses, or the
        // server's number once it has answered.
        let bonus = CardPlane(callsign: nil, model: nil, carrier: nil, rarity: .rare, type: .narrow,
                              isFirstOfType: true)
        #expect(CatchSharePhotoText.score(points: bonus.ledger().total)
                == "+\(Rarity.rare.basePoints + ScoringBonuses.firstOfTypeBonus(base: Rarity.rare.basePoints))")
        let server = CardPlane(callsign: nil, model: nil, carrier: nil, rarity: .rare, type: .narrow,
                               serverPoints: 77)
        #expect(CatchSharePhotoText.score(points: server.ledger().total) == "+77")
    }

    @Test func photoPageOnlyWithALocalPhoto() {
        #expect(SharePage.available(hasLocalPhoto: true).first == .photo)
        #expect(!SharePage.available(hasLocalPhoto: false).contains(.photo))
        #expect(SharePage.available(hasLocalPhoto: false).first == .post)
    }

    @Test @MainActor func availabilityNeedsAnExistingFile() throws {
        func plane(_ url: URL?) -> CardPlane {
            CardPlane(callsign: nil, model: nil, carrier: nil, rarity: .common,
                      type: .narrow, photoURL: url)
        }
        #expect(!CatchSharePhoto.isAvailable(for: plane(nil)))
        #expect(!CatchSharePhoto.isAvailable(for: plane(URL(string: "https://example.com/a.jpg"))))
        #expect(!CatchSharePhoto.isAvailable(
            for: plane(URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).jpg"))))
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-photo-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(CatchSharePhoto.isAvailable(for: plane(file)))
    }
}
