//
//  YearWrappedSnapshotTests.swift
//  TailspotTests
//
//  Visual-pass harness for Tailspot Wrapped (WeeklyRecapSnapshotTests
//  pattern): writes every page to /private/tmp/tailspot_snaps for review, at
//  the sizes and Hangar sizes that stress the layout. Beyond "it rendered",
//  it only checks the share image's size.
//

#if DEBUG
import Testing
import SwiftUI
import UIKit
@testable import Tailspot

@MainActor
@Suite("Year wrapped snapshots (visual pass)", .serialized)
struct YearWrappedSnapshotTests {

    private static let snapDir = URL(fileURLWithPath: "/private/tmp/tailspot_snaps", isDirectory: true)
    private static let phone = CGSize(width: 393, height: 852)
    private static let small = CGSize(width: 375, height: 667)

    private func snapshot<V: View>(_ view: V, as name: String, size: CGSize, insets: UIEdgeInsets = .zero,
                                   text: UIContentSizeCategory = .large,
                                   settle: Double = 0.1) async {
        try? FileManager.default.createDirectory(at: Self.snapDir, withIntermediateDirectories: true)
        let bounds = CGRect(origin: .zero, size: size)
        let host = UIHostingController(rootView: view)
        host.additionalSafeAreaInsets = insets
        host.traitOverrides.preferredContentSizeCategory = text
        let window = UIWindow(frame: bounds)
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .dark
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try? await Task.sleep(for: .seconds(settle))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let png = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { _ in
            host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        try? png.write(to: Self.snapDir.appendingPathComponent("\(name).png"))
        window.isHidden = true
    }

    /// The sample photo from marketing/, saved into the test host's store.
    private func samplePhoto() -> String? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return (try? Data(contentsOf: repo.appendingPathComponent("marketing/catch-photos/b767_with_route.jpg")))
            .flatMap { CatchPhotoStore.save($0, icao24: "a1b2c3", at: Date(timeIntervalSince1970: 2)) }
    }

    private func pages(_ w: YearWrapped, _ tag: String, size: CGSize, text: UIContentSizeCategory = .large) async {
        for (i, page) in w.pages.enumerated() {
            await snapshot(YearWrappedView(wrapped: w, startPage: page, still: true, onClose: {}),
                           as: "wrapped_\(tag)_\(String(format: "%02d", i))_\(page.rawValue)", size: size, text: text,
                           settle: page == .star || page == .sky || page == .count ? 0.8 : 0.1)
        }
    }

    private func poster(_ w: YearWrapped, _ tag: String) throws {
        let image = try #require(YearWrappedPoster.render(w, handle: "noah"))
        #expect(image.size.width * image.scale == 1080)
        #expect(image.size.height * image.scale == 1920)
        try image.pngData()?.write(to: Self.snapDir.appendingPathComponent("wrapped_poster_\(tag).png"))
    }

    @Test func fullYear() async throws {
        let photo = samplePhoto()
        defer { CatchPhotoStore.delete(filename: photo) }
        let w = YearWrappedSample.year(planes: 312, photo: photo, focus: CGPoint(x: 0.512, y: 0.505))
        await pages(w, "full", size: Self.phone)
        await pages(w, "se", size: Self.small)
        try poster(w, "full")
    }

    @Test func otherYears() async throws {
        for n in [1, 3, 20, 4000] {
            let w = YearWrappedSample.year(planes: n)
            await pages(w, "n\(n)", size: Self.phone)
            try poster(w, "n\(n)")
        }
        // An older Hangar with no recorded directions.
        let blind = YearWrappedSample.year(planes: 90, posed: false)
        await pages(blind, "blind", size: Self.phone)
        try poster(blind, "blind")
    }

    @Test func largeText() async {
        await pages(YearWrappedSample.year(planes: 312), "ax", size: Self.phone, text: .accessibilityExtraLarge)
    }

    @Test func entryPoints() async {
        let w = YearWrappedSample.year(planes: 312)
        let one = YearWrappedSample.year(planes: 3)
        await snapshot(VStack(spacing: 12) {
            YearWrappedBanner(wrapped: w, onOpen: {}, onDismiss: {})
            YearWrappedBanner(wrapped: one, onOpen: {}, onDismiss: {})
            GlassEffectContainer { YearWrappedProfileCard(wrapped: w, onOpen: {}) }.padding(.horizontal, 16)
            Spacer()
        }.background(Brand.Color.bgPrimary), as: "wrapped_entry", size: CGSize(width: 393, height: 340))
    }
}
#endif
