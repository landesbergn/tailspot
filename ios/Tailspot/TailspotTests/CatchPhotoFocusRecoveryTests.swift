//
//  CatchPhotoFocusRecoveryTests.swift
//  TailspotTests
//
//  Pins the cyan-bracket → focus recovery, especially the pixel-buffer
//  ORIENTATION (top-left origin) — a flip here would center every backfilled
//  catch on the vertically-mirrored point. Synthetic images with a bracket
//  painted at a known normalized spot; the recovered focus must match.
//

import CoreGraphics
import Testing
import UIKit
@testable import Tailspot

@Suite("CatchPhotoFocusRecovery")
struct CatchPhotoFocusRecoveryTests {

    /// A sky JPEG with a brand-cyan block centered at `focus` (top-left
    /// normalized). `block` is the block's side as a fraction of the width.
    private func skyJPEG(cyanAt focus: CGPoint, block: CGFloat = 0.14,
                         size: CGSize = CGSize(width: 1080, height: 1920)) -> Data {
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            UIColor(red: 0.42, green: 0.60, blue: 0.86, alpha: 1).setFill()   // sky
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0, green: 212 / 255, blue: 1, alpha: 1).setFill()    // 0x00D4FF
            let side = block * size.width
            ctx.fill(CGRect(x: focus.x * size.width - side / 2,
                            y: focus.y * size.height - side / 2,
                            width: side, height: side))
        }
        return img.jpegData(compressionQuality: 0.9)!
    }

    @Test func recoversFocusAtKnownPoint() {
        // Upper-right: the RPA4343-style plane sits high and off-center.
        let f = CatchPhotoFocusRecovery.recoverFocus(
            fromJPEG: skyJPEG(cyanAt: CGPoint(x: 0.70, y: 0.25)))
        #expect(f != nil)
        #expect(abs((f?.x ?? 0) - 0.70) < 0.04)
        #expect(abs((f?.y ?? 0) - 0.25) < 0.04)
    }

    @Test func topAndBottomAreNotFlipped() {
        // The load-bearing orientation check: a block near the TOP must
        // recover a small y, near the BOTTOM a large y.
        let top = CatchPhotoFocusRecovery.recoverFocus(
            fromJPEG: skyJPEG(cyanAt: CGPoint(x: 0.5, y: 0.12)))
        let bottom = CatchPhotoFocusRecovery.recoverFocus(
            fromJPEG: skyJPEG(cyanAt: CGPoint(x: 0.5, y: 0.88)))
        #expect((top?.y ?? 1) < 0.25)
        #expect((bottom?.y ?? 0) > 0.75)
    }

    @Test func plainSkyReturnsNil() {
        // No bracket → leave the crop centered (nil), don't invent a focus.
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        let plain = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 700), format: fmt)
            .image { ctx in
                UIColor(red: 0.42, green: 0.60, blue: 0.86, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 700))
            }.jpegData(compressionQuality: 0.9)!
        #expect(CatchPhotoFocusRecovery.recoverFocus(fromJPEG: plain) == nil)
    }

    @Test func invalidDataReturnsNil() {
        #expect(CatchPhotoFocusRecovery.recoverFocus(fromJPEG: Data([0, 1, 2, 3])) == nil)
    }

    // MARK: - What the one-time backfill writes

    @Test func backfillFillsOnlyAMissingFocus() {
        let recovered = CGPoint(x: 0.3, y: 0.6)
        #expect(CatchBackfill.focusToFill(stored: nil, recovered: recovered) == recovered)
        #expect(CatchBackfill.focusToFill(stored: nil, recovered: nil) == nil)
    }

    /// The composer's point is where the bracket was drawn. A recovery
    /// that lands elsewhere (blue sky, a cyan sign) must not move it, however far.
    @Test func backfillNeverReplacesAStoredFocus() {
        let stored = CGPoint(x: 0.5, y: 0.45)
        for recovered in [CGPoint(x: 0.51, y: 0.45), CGPoint(x: 0.69, y: 0.32), CGPoint(x: 0.1, y: 0.9)] {
            #expect(CatchBackfill.focusToFill(stored: stored, recovered: recovered) == nil)
        }
        #expect(CatchBackfill.focusToFill(stored: stored, recovered: nil) == nil)
    }

    /// The real misfire: a correct bracket plus a second cyan patch (a
    /// sign, a tinted windshield) pulls the colour centroid between them.
    @Test func strayCyanPullsTheRecoveryOffTheBracket() throws {
        let bracket = CGPoint(x: 0.45, y: 0.45)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        let size = CGSize(width: 1080, height: 1920)
        let data = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            UIColor(red: 0.42, green: 0.60, blue: 0.86, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0, green: 0xD4 / 255.0, blue: 1, alpha: 1).setFill()
            let side = size.width * 0.14
            ctx.fill(CGRect(x: bracket.x * size.width - side / 2, y: bracket.y * size.height - side / 2,
                            width: side, height: side))
            ctx.fill(CGRect(x: 0.8 * size.width, y: 0.25 * size.height, width: side * 0.8, height: side * 0.8))
        }.jpegData(compressionQuality: 0.9)!
        let recovered = try #require(CatchPhotoFocusRecovery.recoverFocus(fromJPEG: data))
        #expect(abs(recovered.x - bracket.x) > 0.05)
        #expect(CatchBackfill.focusToFill(stored: bracket, recovered: recovered) == nil)
    }
}
