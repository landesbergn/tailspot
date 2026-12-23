//
//  WrappedSnapshotTests.swift
//  TailspotTests
//
//  Visual-pass harness for Tailspot Wrapped (WeeklyRecapSnapshotTests
//  pattern). NOT an assertion test beyond "it rendered": writes PNGs to
//  /private/tmp/tailspot_snaps for review. Every story page is
//  window-hosted at its settled frame (`fixedClock`); the share image goes
//  through the same ImageRenderer path the Share button uses.
//

#if DEBUG
import Testing
import SwiftUI
import UIKit
@testable import Tailspot

@MainActor
@Suite("Wrapped snapshots (visual pass)", .serialized)
struct WrappedSnapshotTests {

    private static let snapDir = URL(fileURLWithPath: "/private/tmp/tailspot_snaps", isDirectory: true)

    private func snapshot<V: View>(_ view: V, as name: String, height: CGFloat = 852) async {
        try? FileManager.default.createDirectory(at: Self.snapDir, withIntermediateDirectories: true)
        let bounds = CGRect(x: 0, y: 0, width: 393, height: height)
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: bounds)
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .dark
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        try? await Task.sleep(for: .seconds(0.4))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let png = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { _ in
            host.view.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        try? png.write(to: Self.snapDir.appendingPathComponent("\(name).png"))
        window.isHidden = true
    }

    private static func noonUTC(_ key: String) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        let p = key.split(separator: "-").compactMap { Int($0) }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))!
    }

    private func row(_ day: String, _ title: String, _ tc: String, _ name: String, op: String?,
                     rarity: Rarity = .common, from: String? = nil, to: String? = nil,
                     alt: Double? = nil, spd: Double? = nil, slant: Double = 4000,
                     country: String = "US", place: String = "Berkeley, CA", photo: String? = nil) -> WrappedRow {
        WrappedRow(dayKey: day, caughtAt: Self.noonUTC(day), icao24: UUID().uuidString.prefix(6).lowercased(),
                   typecode: tc, typeName: name, operatorName: op, rarity: rarity, points: rarity.basePoints,
                   title: title, originIcao: from, destIcao: to, originDisplay: from, destDisplay: to,
                   altitudeMeters: alt, velocityMps: spd, slantMeters: slant, country: country,
                   placeName: place, photoFilename: photo, focusX: photo == nil ? nil : 0.5,
                   focusY: photo == nil ? nil : 0.45, isNewAirframe: true, isNewType: false)
    }

    /// A busy, believable year: Bay Area home sky, a trip to Bali, a rare
    /// bizjet with a real photo as the catch of the year.
    private func sampleYear() -> (Wrapped, String?) {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try? Data(contentsOf: repo.appendingPathComponent("marketing/catch-photos/bd700_rare.jpg"))
        let photo = data.flatMap { CatchPhotoStore.save($0, icao24: "a1b2c3", at: Date(timeIntervalSince1970: 2)) }

        var rows: [WrappedRow] = []
        let perMonth = [4, 6, 9, 7, 12, 15, 18, 31, 14, 9, 6, 11]
        let mix: [(String, String, String, String?)] = [
            ("SWA1598", "B738", "Boeing 737-800", "Southwest Airlines"),
            ("UAL2476", "B39M", "Boeing 737 MAX 9", "United Airlines"),
            ("ASA331", "A21N", "Airbus A321neo", "Alaska Airlines"),
            ("SKW5512", "E75L", "Embraer 175", "SkyWest Airlines"),
            ("SWA22", "B38M", "Boeing 737 MAX 8", "Southwest Airlines"),
            ("DAL88", "A339", "Airbus A330-900", "Delta Air Lines"),
            ("N172SP", "C172", "Cessna 172", nil),
            ("SWA331", "B738", "Boeing 737-800", "Southwest Airlines"),
        ]
        var k = 0
        for (m, n) in perMonth.enumerated() {
            for d in 0..<n {
                let day = String(format: "2026-%02d-%02d", m + 1, min(d + 1, 28))
                let x = mix[k % mix.count]
                k += 1
                let bali = m == 6 && d < 6
                rows.append(row(day, x.0, x.1, x.2, op: x.3,
                                rarity: k % 17 == 0 ? .uncommon : k % 41 == 0 ? .rare : .common,
                                alt: Double(800 + (k * 997) % 11_000), spd: Double(80 + (k * 13) % 180),
                                slant: Double(1200 + (k * 211) % 9000),
                                country: bali ? "ID" : "US", place: bali ? "Canggu" : "Berkeley, CA"))
            }
        }
        rows.append(row("2026-08-14", "N700GX", "GLEX", "Bombardier Global Express", op: nil,
                        rarity: .epic, from: "KOAK", to: "KTEB", alt: 12_497, spd: 241, photo: photo))
        rows.append(row("2026-10-02", "QFA73", "B789", "Boeing 787-9", op: "Qantas",
                        rarity: .uncommon, from: "YSSY", to: "KSFO", alt: 1_400, spd: 92, slant: 610))
        rows.append(row("2026-11-20", "UAL837", "B77W", "Boeing 777-300ER", op: "United Airlines",
                        rarity: .uncommon, from: "KSFO", to: "RJAA", alt: 11_890, spd: 288))
        return (Wrapped.build(year: 2026, rows: rows)!, photo)
    }

    @Test func renderWrapped() async throws {
        let (w, photo) = sampleYear()
        defer { CatchPhotoStore.delete(filename: photo) }

        for page in WrappedPage.pages(for: w) {
            await snapshot(WrappedStory(year: 2026, wrapped: w, startPage: page, fixedClock: 100),
                           as: "wrapped_\(String(format: "%02d", WrappedPage.allCases.firstIndex(of: page)! + 1))_\(page.rawValue)")
        }
        // The cover mid-flight, and while the year is still building.
        await snapshot(WrappedStory(year: 2026, wrapped: w, fixedClock: 1.0), as: "wrapped_00_cover_midflight")
        await snapshot(WrappedStory(year: 2026, wrapped: nil, fixedClock: 100), as: "wrapped_00_cover_loading")
        await snapshot(WrappedStory(year: 2026, wrapped: w, startPage: .types, fixedClock: 1.0),
                       as: "wrapped_06_types_midflight")

        await snapshot(
            VStack(spacing: 12) {
                WrappedBanner(year: 2026, onOpen: {}, onDismiss: {})
                WrappedEntryRow(year: 2026)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Brand.Color.bgElevated, in: .rect(cornerRadius: Brand.Radius.card))
                    .padding(.horizontal, 16)
                Spacer()
            }
            .background(Brand.Color.bgPrimary),
            as: "wrapped_entry_points", height: 200
        )

        let image = try #require(WrappedShareImage.render(w))
        #expect(image.size.width * image.scale == 1080)
        #expect(image.size.height * image.scale == 1920)
        try? FileManager.default.createDirectory(at: Self.snapDir, withIntermediateDirectories: true)
        try image.pngData()?.write(to: Self.snapDir.appendingPathComponent("wrapped_share.png"))
    }

    /// A small year: three catches, all common, one month, no routes.
    @Test func renderSmallYear() async throws {
        let rows = [
            row("2026-12-02", "SWA1598", "B738", "Boeing 737-800", op: "Southwest Airlines"),
            row("2026-12-03", "N172SP", "C172", "Cessna 172", op: nil),
            row("2026-12-03", "SWA22", "B738", "Boeing 737-800", op: "Southwest Airlines"),
        ]
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        for page in WrappedPage.pages(for: w) where page != .cover {
            await snapshot(WrappedStory(year: 2026, wrapped: w, startPage: page, fixedClock: 100),
                           as: "wrapped_small_\(page.rawValue)")
        }
        let image = try #require(WrappedShareImage.render(w))
        try image.pngData()?.write(to: Self.snapDir.appendingPathComponent("wrapped_share_small.png"))
    }
}
#endif
