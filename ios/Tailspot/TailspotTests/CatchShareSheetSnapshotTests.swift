//
//  CatchShareSheetSnapshotTests.swift
//  TailspotTests
//
//  Visual pass for the share sheet (2026-10-07: swipeable shape preview,
//  story backgrounds, six destinations). The sheet is a NavigationStack +
//  paged TabView, which ImageRenderer draws blank, so each page is hosted
//  in a real UIWindow and captured with drawHierarchy. Writes PNGs to
//  /private/tmp/tailspot_snaps; NOT an assertion test beyond "it rendered".
//

#if DEBUG
import Testing
import SwiftUI
import UIKit
@testable import Tailspot

@MainActor
@Suite("Share sheet snapshots (visual pass)", .serialized)
struct CatchShareSheetSnapshotTests {

    private static let snapDir = URL(fileURLWithPath: "/private/tmp/tailspot_snaps", isDirectory: true)

    private let plane = CardPlane(
        callsign: "SWA3170", model: "Boeing 737-700", carrier: "Southwest Airlines",
        rarity: .common, type: .wide,
        altText: "5,250 ft", speedText: "305 mph", distText: "1.4 mi")

    @Test(arguments: SharePage.allCases)
    func sheetPage(_ page: SharePage) async throws {
        try? FileManager.default.createDirectory(at: Self.snapDir, withIntermediateDirectories: true)
        let bounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let host = UIHostingController(rootView:
            CatchShareSheet(plane: plane, shareText: "Caught SWA3170",
                            shareMessage: "Caught on Tailspot", hasCatchPhoto: false,
                            source: .detail, startPage: page)
                .environment(\.replayMaskingDisabled, true))
        let window = UIWindow(frame: bounds)
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .dark
        window.makeKeyAndVisible()
        // The sheet renders its images in .task; give them time to land.
        try await Task.sleep(for: .seconds(3))
        host.view.layoutIfNeeded()
        let png = UIGraphicsImageRenderer(bounds: bounds).pngData { _ in
            host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        try png.write(to: Self.snapDir.appendingPathComponent("share_sheet_\(page.rawValue).png"))
        window.isHidden = true
        #expect(!png.isEmpty)
    }

    /// The Photo page at both sizes, over a real catch photo when one is at
    /// `input_photo.jpg` in the snap folder (skipped otherwise). Writes the
    /// two share images and the sheet showing each.
    @Test(arguments: [ShareFormat.post, .story])
    func photoPage(_ size: ShareFormat) async throws {
        let input = Self.snapDir.appendingPathComponent("input_photo.jpg")
        guard FileManager.default.fileExists(atPath: input.path) else { return }
        let plane = CardPlane(
            callsign: "IRON99", model: "E-6 Mercury", carrier: "US Navy",
            rarity: .legendary, type: .mil,
            altText: "1,801 ft", speedText: "135 kt", distText: "1.3 km",
            photoURL: input, photoFocus: CGPoint(x: 0.413, y: 0.503))
        let image = try #require(CatchSharePhoto.uiImage(for: plane, format: size))
        #expect(image.size.width * image.scale == size.pixelSize.width)
        #expect(image.size.height * image.scale == size.pixelSize.height)
        try #require(image.jpegData(compressionQuality: 0.9))
            .write(to: Self.snapDir.appendingPathComponent("share_photo_\(size.rawValue).jpg"))

        let bounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let host = UIHostingController(rootView:
            CatchShareSheet(plane: plane, shareText: "Caught IRON99",
                            shareMessage: "Caught on Tailspot", hasCatchPhoto: true,
                            source: .detail, analyticsMuted: true, startPhotoSize: size)
                .environment(\.replayMaskingDisabled, true))
        let window = UIWindow(frame: bounds)
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .dark
        window.makeKeyAndVisible()
        try await Task.sleep(for: .seconds(4))
        host.view.layoutIfNeeded()
        let png = UIGraphicsImageRenderer(bounds: bounds).pngData { _ in
            host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        try png.write(to: Self.snapDir.appendingPathComponent("share_sheet_photo_\(size.rawValue).png"))
        window.isHidden = true
        #expect(!png.isEmpty)
    }
}
#endif
