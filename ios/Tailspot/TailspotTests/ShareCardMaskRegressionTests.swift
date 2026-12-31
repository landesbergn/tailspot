//
//  ShareCardMaskRegressionTests.swift
//  TailspotTests
//
//  Regression net for the "photo mask on shared catch cards" bug
//  (field report 2026-08-12): `.postHogMask()` injects hidden UIKit tag
//  views around the catch photo, and ImageRenderer draws platform views
//  as a yellow no-entry placeholder — so every shared card covered its
//  hero with the placeholder instead of the photo. The fix routes photo
//  masking through `catchPhotoReplayMask` and disables it (structurally —
//  the modifier is not applied at all) inside `CatchShare.uiImage`'s
//  offscreen render tree via `\.replayMaskingDisabled`.
//
//  Unlike ShareCardSnapshotTests (a visual-pass harness, no assertions —
//  which is why this regressed silently), this test ASSERTS on pixels:
//  it renders the production share path with a solid-magenta catch photo
//  and requires a large magenta region in the output. With the mask
//  present, the placeholder covers the hero and the count drops to ~0.
//

#if DEBUG
import Testing
import SwiftUI
import UIKit
@testable import Tailspot

@MainActor
@Suite("Share card mask regression")
struct ShareCardMaskRegressionTests {

    /// Saturated magenta — nowhere in the card chrome (cyan/gold/dark
    /// palette), so any matching pixel in the render came from the photo.
    /// JPEG round-trips a solid color nearly exactly; the match tolerance
    /// below absorbs the residual compression drift.
    private func makeSolidMagentaPhoto() -> URL? {
        let size = CGSize(width: 1200, height: 900)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(red: 1, green: 0, blue: 1, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        guard let data = img.jpegData(compressionQuality: 0.9) else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("share_mask_regression_photo.jpg")
        do {
            try data.write(to: url)
        } catch {
            return nil
        }
        return url
    }

    /// Count pixels within tolerance of the magenta marker.
    private func magentaPixelCount(in image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return 0 }
        var data = [UInt8](repeating: 0, count: w * h * 4)
        // The raw pointer handed to CGContext must stay valid through the
        // draw + scan, so everything runs inside withUnsafeMutableBytes.
        return data.withUnsafeMutableBytes { buf -> Int in
            guard let ctx = CGContext(
                data: buf.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return 0 }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            let px = buf.bindMemory(to: UInt8.self)
            var count = 0
            var i = 0
            while i < px.count {
                let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                if r > 200, g < 80, b > 200 { count += 1 }
                i += 4
            }
            return count
        }
    }

    @Test("CatchShare.uiImage renders the local catch photo, not a mask placeholder")
    func shareRenderContainsPhotoPixels() throws {
        let photoURL = try #require(makeSolidMagentaPhoto())
        defer { try? FileManager.default.removeItem(at: photoURL) }

        let plane = CardPlane(
            callsign: "KAL082", model: "Airbus A380-800",
            carrier: "Korean Air",
            rarity: .rare, type: .wide,
            altText: "1,675 ft", speedText: "179 kt", distText: "1.2 km",
            photoURL: photoURL, photoFocus: nil,
            isFirstOfType: true)

        let ui = try #require(CatchShare.uiImage(for: plane))
        let magenta = magentaPixelCount(in: ui)

        // The hero slot is ~960×540 px at the share render's 3× scale, so a
        // photo that actually renders contributes hundreds of thousands of
        // matching pixels; a placeholder-covered (or missing) hero yields ~0.
        #expect(magenta > 50_000,
                "Shared card lost its catch photo (found \(magenta) photo pixels). If the hero shows a yellow no-entry placeholder, a PostHog mask tag view is back inside the ImageRenderer tree — see CatchPhotoReplayMask.swift.")
    }

    /// The photo fills its slot by overflowing it, so it must clip itself:
    /// under ImageRenderer the card's own clip did not catch the overflow
    /// and the photo ran past the card.
    @Test(arguments: [nil, CGPoint(x: 0.1, y: 0.9)] as [CGPoint?])
    func thePhotoStaysInsideItsSlot(focus: CGPoint?) throws {
        let photoURL = try #require(makeSolidMagentaPhoto())
        defer { try? FileManager.default.removeItem(at: photoURL) }
        // Much taller than the photo's 4:3, so the fill overflows sideways.
        let slot = CGSize(width: 60, height: 120)
        let renderer = ImageRenderer(content:
            RevealPhoto(url: photoURL, focus: focus)
                .frame(width: slot.width, height: slot.height)
                .padding(100)
                .background(.black)
                .environment(\.replayMaskingDisabled, true))
        renderer.scale = 1
        let ui = try #require(renderer.uiImage)
        let expected = Int(slot.width * slot.height)
        let found = magentaPixelCount(in: ui)
        #expect(abs(found - expected) <= expected / 20, "\(found) photo pixels in a \(expected) pixel slot")
    }

    /// A catch with no photo of its own shows the airframe's Planespotters
    /// photo, which is a web address. It once fell through to the drawn sky.
    @Test func aRemotePhotoIsLoadedAndShown() async throws {
        let photoURL = try #require(makeSolidMagentaPhoto())
        defer { try? FileManager.default.removeItem(at: photoURL) }
        // A data: address goes down the same path as https without a server.
        let base64 = try Data(contentsOf: photoURL).base64EncodedString()
        let remote = try #require(URL(string: "data:image/jpeg;base64,\(base64)"))
        #expect(!remote.isFileURL)
        let screen = try HostedScreen(RevealPhoto(url: remote).frame(width: 300, height: 200).clipped())
        defer { screen.close() }
        var share = 0.0
        for _ in 0..<400 where share == 0 {
            try await Task.sleep(for: .seconds(0.05))
            let bounds = screen.view.bounds
            let image = UIGraphicsImageRenderer(bounds: bounds).image { _ in
                screen.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
            }
            share = image.shareOfPixels { r, g, b in r > 200 && g < 80 && b > 200 }
        }
        // 300 x 200 of 375 x 667.
        #expect(share > 0.2, "\(share) of the screen is the photo")
    }

    /// Every social format renders at its exact Instagram-ready pixel size
    /// AND keeps the catch photo (the story's blurred backdrop is mostly
    /// photo too) — the format canvases go through their own ImageRenderer
    /// pass, so the mask fix must hold there too.
    @Test("Post and story formats render at exact size with the catch photo",
          arguments: ShareFormat.allCases)
    func formatRenderSizeAndPhoto(format: ShareFormat) throws {
        let photoURL = try #require(makeSolidMagentaPhoto())
        defer { try? FileManager.default.removeItem(at: photoURL) }

        let plane = CardPlane(
            callsign: "KAL082", model: "Airbus A380-800",
            carrier: "Korean Air",
            rarity: .rare, type: .wide,
            altText: "1,675 ft", speedText: "179 kt", distText: "1.2 km",
            photoURL: photoURL, photoFocus: nil,
            originIcao: "SFO", destIcao: "ICN",
            isFirstOfType: true)

        let ui = try #require(CatchShare.uiImage(for: plane, format: format))
        let px = CGSize(width: ui.size.width * ui.scale, height: ui.size.height * ui.scale)
        #expect(px == format.pixelSize, "\(format) rendered \(px), expected \(format.pixelSize)")
        #expect(magentaPixelCount(in: ui) > 20_000,
                "\(format) share lost its catch photo")
    }

    /// The story sticker must be see-through around the card, or Instagram's
    /// editor shows a dark slab over the user's backdrop.
    @Test func storyStickerHasTransparentCorners() throws {
        let plane = CardPlane(callsign: "N12633", model: "Cessna OE Bird Dog",
                              carrier: "Private", rarity: .common, type: .ga)
        let ui = try #require(CatchShare.stickerImage(for: plane))
        let cg = try #require(ui.cgImage)
        // Draw just the top-left pixel (the 20 pt padding, outside the card)
        // into a 1×1 RGBA buffer and read its alpha.
        var px = [UInt8](repeating: 255, count: 4)
        let drawn = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
            // CG's origin is bottom-left: shift so the image's top-left
            // pixel lands on the buffer's single pixel.
            ctx.draw(cg, in: CGRect(x: 0, y: -CGFloat(cg.height - 1),
                                    width: CGFloat(cg.width), height: CGFloat(cg.height)))
            return true
        }
        #expect(drawn)
        #expect(px[3] == 0, "Sticker corner alpha is \(px[3]); expected transparent")
    }
}
#endif
