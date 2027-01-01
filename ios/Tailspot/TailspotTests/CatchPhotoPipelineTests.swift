//
//  CatchPhotoPipelineTests.swift
//  TailspotTests
//
//  The catch photo end to end: a sensor-landscape still with an EXIF
//  rotation through the real snapper, real photos through the bundled model
//  and its decoder, and the photo write staying off the main thread.
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UIKit
@testable import Tailspot

/// Written on a background thread by the photo writer, read after it ends.
private final class ThreadProbe: @unchecked Sendable {
    nonisolated(unsafe) var writes = 0
    nonisolated(unsafe) var sawMainThread = false
}

@Suite("Catch photo pipeline")
struct CatchPhotoPipelineTests {

    // MARK: EXIF rotation

    private static let upright = CGSize(width: 200, height: 320)
    private static let speck = CGPoint(x: 60, y: 90)

    /// The still as AVFoundation delivers it: landscape pixels tagged "rotate
    /// me 90°" (EXIF 6), whose UPRIGHT picture is plain sky with one bright
    /// speck at `speck`.
    private func sensorStill() throws -> Data {
        let size = Self.upright
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        // Draw the upright scene turned a quarter counter-clockwise, which is
        // what a portrait-held landscape sensor records.
        let raw = UIGraphicsImageRenderer(
            size: CGSize(width: size.height, height: size.width), format: format
        ).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: size.width)
            cg.rotate(by: -.pi / 2)
            UIColor(red: 0.3, green: 0.5, blue: 0.85, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 0.97, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: Self.speck.x - 3, y: Self.speck.y - 2, width: 6, height: 4))
        }
        let cgImage = try #require(raw.cgImage)
        return try #require(UIImage(cgImage: cgImage, scale: 1, orientation: .right)
            .jpegData(compressionQuality: 0.95))
    }

    // Past bug (2026-07-09): the snapper searched the raw landscape pixels,
    // 90° away from the space the bracket is drawn in.
    @Test("a rotated still snaps to the plane where the user saw it")
    func rotatedStillSnapsUpright() throws {
        let jpeg = try sensorStill()
        // The fixture really is a landscape sensor image with EXIF 6.
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let info = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(info[kCGImagePropertyPixelWidth] as? Int == 320)
        #expect(info[kCGImagePropertyPixelHeight] as? Int == 200)
        #expect(info[kCGImagePropertyOrientation] as? Int == 6)

        // Screen = the upright photo at half size, prediction a little off.
        let screen = CGSize(width: 100, height: 160)
        let truth = CGPoint(x: Self.speck.x / 2, y: Self.speck.y / 2)
        let snap = CatchPhotoSnapper.snapOutcomes(
            jpegData: jpeg, targets: [.init(predictedScreen: CGPoint(x: truth.x + 6, y: truth.y + 5))],
            screenSize: screen)[0]
        #expect(snap.searched)
        #expect(snap.photoWidthPx == 200, "the search ran on the upright photo")
        let point = try #require(snap.screenPoint)
        #expect(hypot(point.x - truth.x, point.y - truth.y) < 3, "snapped to \(point)")

        // The composer draws in the same space: its focus is the same spot.
        let composed = try #require(CatchPhotoComposer.compose(
            jpegData: jpeg, overlay: .init(screenPosition: point, screenSize: screen)))
        #expect(abs(composed.normalizedFocus.x - Self.speck.x / Self.upright.width) < 0.03)
        #expect(abs(composed.normalizedFocus.y - Self.speck.y / Self.upright.height) < 0.03)
    }

    // MARK: The bundled model on real photos

    private struct Golden: CustomTestStringConvertible {
        let file: String
        /// The plane's box in photo pixels (checked by eye against the photo),
        /// or nil for "no plane here".
        let plane: CGRect?
        var testDescription: String { file }
    }

    private static let goldens: [Golden] = [
        .init(file: "02_airliner_approach.jpg", plane: CGRect(x: 164, y: 163, width: 643, height: 304)),
        .init(file: "03_plane_in_clouds.jpg", plane: CGRect(x: 159, y: 202, width: 625, height: 319)),
        .init(file: "06_cessna_ga.jpg", plane: CGRect(x: 173, y: 171, width: 476, height: 202)),
        .init(file: "05_empty_sky.jpg", plane: nil),
    ]

    // Past bug (PR #39): the model's output was read in the wrong layout, so
    // scores and boxes were noise. Unit tests of the decoder used a made-up
    // tensor; this runs the shipped model.
    @Test("the shipped model finds the plane, and only the plane", arguments: goldens)
    private func modelFindsThePlane(_ golden: Golden) async throws {
        let detections = try await Task.detached { () -> [Detection] in
            let url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("tools/visual-confirmation/test-images/\(golden.file)")
            let image = try #require(UIImage(data: Data(contentsOf: url))?.cgImage)
            let detector = try #require(AirplaneDetector.shared)
            let size = CGSize(width: image.width, height: image.height)
            let crop = AirplaneDetector.cropRect(
                center: CGPoint(x: size.width / 2, y: size.height / 2),
                side: max(size.width, size.height), in: size)
            return detector.detect(in: image, cropRect: crop)
        }.value.filter { $0.confidence >= 0.3 }
        guard let plane = golden.plane else {
            #expect(detections.isEmpty, "\(detections)")
            return
        }
        #expect(detections.count == 1, "\(detections)")
        let found = try #require(detections.first)
        #expect(found.confidence > 0.6 && found.confidence <= 1)
        let both = found.rect.intersection(plane), either = found.rect.union(plane)
        #expect(both.width * both.height > 0.8 * either.width * either.height, "box \(found.rect)")
    }

    // MARK: Off the main thread

    // Past bug (2026-08-13): decoding, drawing on and re-encoding the 12 MP
    // still ran on the main thread and froze the camera preview.
    @Test("composing and saving the photo never runs on the main thread")
    @MainActor
    func composeRunsOffMain() async throws {
        let jpeg = try sensorStill()
        let probe = ThreadProbe()
        for bracket in [CGPoint(x: 30, y: 45), nil] {
            _ = await CatchPhotoStore.composeAndSave(
                jpeg, bracketAt: bracket, screenSize: CGSize(width: 100, height: 160),
                icao24: "abc123", at: Date(),
                write: { _, _, _ in
                    probe.writes += 1
                    if Thread.isMainThread { probe.sawMainThread = true }
                    return nil
                })
        }
        #expect(probe.writes == 2)
        #expect(!probe.sawMainThread)
    }
}
