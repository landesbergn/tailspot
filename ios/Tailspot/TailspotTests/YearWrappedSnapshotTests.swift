//
//  YearWrappedSnapshotTests.swift
//  TailspotTests
//
//  Visual-pass harness for Tailspot Wrapped: writes contact sheets of every
//  page, mid-way and finished, to /private/tmp/tailspot_snaps for review, at
//  the Hangar and phone sizes that stress the layout. Beyond "it rendered",
//  it only checks the share images' size.
//

#if DEBUG
import Testing
import SwiftUI
import SwiftData
import UIKit
@testable import Tailspot

@MainActor
@Suite("Year wrapped snapshots (visual pass)", .serialized)
struct YearWrappedSnapshotTests {

    private static let snapDir = URL(fileURLWithPath: "/private/tmp/tailspot_snaps", isDirectory: true)
    nonisolated private static let phone = CGSize(width: 393, height: 852)
    nonisolated private static let us = DisplayUnits(altitude: .feet, speed: .mph, distance: .miles)

    private func write(_ image: UIImage?, _ name: String) throws {
        try FileManager.default.createDirectory(at: Self.snapDir, withIntermediateDirectories: true)
        try #require(image).jpegData(compressionQuality: 0.88)?.write(to: Self.snapDir.appendingPathComponent("wrapped_\(name).jpg"))
    }

    /// Each page part-way through and finished, seven to a row.
    private func sheet(_ story: WrappedStory, _ name: String, size: CGSize = phone, middles: Bool = false) throws {
        let shots = story.wrapped.pages.flatMap { page -> [(YearWrapped.Page, Double)] in
            middles ? [(page, story.length(page) * 0.45), (page, 60)] : [(page, 60)]
        }
        let k = 0.62, cell = CGSize(width: size.width * k, height: size.height * k), columns = 7
        let rows = (shots.count + columns - 1) / columns
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let all = UIGraphicsImageRenderer(
            size: CGSize(width: (cell.width + 6) * CGFloat(columns), height: (cell.height + 6) * CGFloat(rows)), format: format
        ).image { _ in
            for (i, shot) in shots.enumerated() {
                let renderer = ImageRenderer(content: WrappedPageView(story: story, page: shot.0, time: shot.1, still: true)
                    .frame(width: size.width, height: size.height))
                renderer.scale = 1.5
                renderer.uiImage?.draw(in: CGRect(origin: CGPoint(x: CGFloat(i % columns) * (cell.width + 6),
                                                                  y: CGFloat(i / columns) * (cell.height + 6)), size: cell))
            }
        }
        try write(all, name)
    }

    private func shares(_ story: WrappedStory, _ name: String) throws {
        for page in [YearWrapped.Page.result, .end] {
            let image = try #require(YearWrappedShare.image(page, story))
            #expect(image.size.width * image.scale == 1080)
            #expect(image.size.height * image.scale == 1920)
            try write(image, "share_\(name)_\(page.rawValue)")
        }
    }

    /// The sample photo from marketing/, saved into the test host's store.
    private func samplePhoto() -> String? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return (try? Data(contentsOf: repo.appendingPathComponent("marketing/catch-photos/b767_with_route.jpg")))
            .flatMap { CatchPhotoStore.save($0, icao24: "a1b2c3", at: Date(timeIntervalSince1970: 2)) }
    }

    private func story(_ planes: Int, photo: String? = nil, units: DisplayUnits = us) async throws -> (WrappedStory, ModelContainer) {
        let container = try ModelContainer(for: Catch.self, configurations: .init(isStoredInMemoryOnly: true))
        TestContainerRetention.retain(container)
        for row in YearWrappedSample.rows(planes: planes, photo: photo, focus: CGPoint(x: 0.512, y: 0.505)) {
            container.mainContext.insert(row)
        }
        try container.mainContext.save()
        let wrapped = try #require(await YearWrapped.load(year: 2026, in: container))
        let story = WrappedStory(wrapped, units: units, handle: "noah", media: WrappedMedia())
        let records = [wrapped.highest, wrapped.fastest, wrapped.farthest].compactMap { $0?.ref }
        await story.media.load(records + story.picks.map(\.ref), from: container.mainContext)
        return (story, container)
    }

    @Test func fullYear() async throws {
        let photo = samplePhoto()
        defer { CatchPhotoStore.delete(filename: photo) }
        let (s, c) = try await story(722, photo: photo)
        try sheet(s, "full", middles: true)
        try sheet(s, "se", size: CGSize(width: 375, height: 667))
        try shares(s, "full")
        withExtendedLifetime(c) {}
    }

    @Test(arguments: [1, 5, 30, 12_408])
    func otherYears(planes: Int) async throws {
        let (s, c) = try await story(planes, units: planes == 30 ? .init(altitude: .meters, speed: .kph, distance: .kilometers) : Self.us)
        try sheet(s, "n\(planes)")
        try shares(s, "n\(planes)")
        withExtendedLifetime(c) {}
    }

    /// The last page with nothing to put in its records, a handle as long as
    /// they get, and a type whose name needs three lines.
    @Test func barestTag() async throws {
        let container = try ModelContainer(for: Catch.self, configurations: .init(isStoredInMemoryOnly: true))
        TestContainerRetention.retain(container)
        let c = Catch(icao24: "a1", callsign: nil, model: nil, manufacturer: nil, caughtAt: YearWrappedSample.rows(planes: 1)[0].caughtAt,
                      observerLat: 0, observerLon: 0, slantDistanceMeters: 0, typecode: "DH2T")
        c.caughtDayKey = "2026-08-03"
        container.mainContext.insert(c)
        try container.mainContext.save()
        let wrapped = try #require(await YearWrapped.load(year: 2026, in: container))
        let story = WrappedStory(wrapped, units: Self.us, handle: "wwwwwwwwwwwwwwwwwwww", media: WrappedMedia())
        try write(YearWrappedShare.image(.end, story), "share_bare_end")
        withExtendedLifetime(container) {}
    }

    @Test func entryPoints() async throws {
        let view = VStack(spacing: 12) {
            YearWrappedBanner.Strip(year: 2026, onOpen: {}, onClose: {})
            YearWrappedTile(year: 2026, large: true, onOpen: {}, onHide: {})
            YearWrappedTile(year: 2026, large: false, onOpen: {}, onHide: {})
            YearWrappedTile(year: 2026, large: true, onOpen: {})
        }
        .padding(16)
        .frame(width: 393)
        .background(Brand.Color.bgPrimary)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        try write(renderer.uiImage, "entry")
    }
}
#endif
