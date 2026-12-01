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

    /// A catch with no photo of its own: the Card page alone, at each size.
    @Test(arguments: [ShareFormat.post, .story])
    func cardOnlySheet(_ size: ShareFormat) async throws {
        try? FileManager.default.createDirectory(at: Self.snapDir, withIntermediateDirectories: true)
        let bounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let host = UIHostingController(rootView:
            CatchShareSheet(plane: plane, shareText: "Caught SWA3170",
                            shareMessage: "Caught on Tailspot", hasCatchPhoto: false,
                            source: .detail, analyticsMuted: true, startSize: size)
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
        try png.write(to: Self.snapDir.appendingPathComponent("share_sheet_cardonly_\(size.rawValue).png"))
        window.isHidden = true
        #expect(!png.isEmpty)
    }

    /// A catch with its own photo: the Photo and Card pages at both sizes,
    /// over a real catch photo when one is at `input_photo.jpg` in the snap
    /// folder, else over a generated sky (so CI still renders and checks
    /// the sizes). Writes the two photo share images and the sheet on each
    /// page at this size.
    @Test(arguments: [ShareFormat.post, .story])
    func photoPage(_ size: ShareFormat) async throws {
        try? FileManager.default.createDirectory(at: Self.snapDir, withIntermediateDirectories: true)
        var input = Self.snapDir.appendingPathComponent("input_photo.jpg")
        if !FileManager.default.fileExists(atPath: input.path) {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let sky = UIGraphicsImageRenderer(size: CGSize(width: 1080, height: 1920), format: format)
                .image { ctx in
                    UIColor(red: 0.35, green: 0.55, blue: 0.85, alpha: 1).setFill()
                    ctx.fill(CGRect(x: 0, y: 0, width: 1080, height: 1920))
                }
            input = FileManager.default.temporaryDirectory
                .appendingPathComponent("share-photo-snap-\(UUID().uuidString).jpg")
            try #require(sky.jpegData(compressionQuality: 0.9)).write(to: input)
        }
        let plane = CardPlane(
            callsign: "IRON99", model: "E-6 Mercury", carrier: "US Navy",
            rarity: .legendary, type: .mil,
            altText: "1,801 ft", speedText: "135 kt", distText: "1.3 km",
            photoURL: input, photoFocus: CGPoint(x: 0.413, y: 0.503))
        let image = try #require(CatchSharePhoto.uiImage(for: plane, format: size))
        #expect(image.size.width * image.scale == size.pixelSize.width)
        #expect(image.size.height * image.scale == size.pixelSize.height)
        try #require(image.jpegData(compressionQuality: 0.9))
            .write(to: Self.snapDir.appendingPathComponent("share_photosize_\(size.rawValue).jpg"))

        for page in SharePage.available(hasLocalPhoto: true) {
            let bounds = CGRect(x: 0, y: 0, width: 393, height: 852)
            let host = UIHostingController(rootView:
                CatchShareSheet(plane: plane, shareText: "Caught IRON99",
                                shareMessage: "Caught on Tailspot", hasCatchPhoto: true,
                                source: .detail, analyticsMuted: true,
                                startPage: page, startSize: size)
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
            try png.write(to: Self.snapDir.appendingPathComponent(
                "share_sheet_\(page.shape(size).rawValue).png"))
            window.isHidden = true
            #expect(!png.isEmpty)
        }
    }
}
#endif
