//
//  MapPinsTests.swift
//  TailspotTests
//

import Testing
import Foundation
import MapKit
import UIKit
import SwiftData
@testable import Tailspot

@MainActor
@Suite("Map pins")
struct MapPinsTests {

    /// A saved Hangar of `count` catches, most stacked on one spot.
    private func hangar(_ count: Int) throws -> ModelContainer {
        let container = try ModelContainer(
            for: Catch.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        TestContainerRetention.retain(container)
        for i in 0..<count {
            let spread = i % 10 == 0 ? Double(i % 1_000) * 0.01 : 0
            container.mainContext.insert(Catch(
                icao24: String(format: "%06x", i % 5_000), callsign: nil,
                model: nil, manufacturer: nil,
                caughtAt: Date(timeIntervalSince1970: 1_780_000_000 + Double(i) * 600),
                observerLat: 10 + spread, observerLon: 20 + spread,
                slantDistanceMeters: 1_000))
        }
        try container.mainContext.save()
        return container
    }

    private func pins(at coordinates: [(Double, Double)]) throws -> [MapPin] {
        let container = try ModelContainer(
            for: Catch.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        TestContainerRetention.retain(container)
        for (lat, lon) in coordinates {
            container.mainContext.insert(Catch(
                icao24: "abc123", callsign: "TEST1", model: nil, manufacturer: nil,
                caughtAt: Date(timeIntervalSince1970: 1_780_000_000),
                observerLat: lat, observerLon: lon, slantDistanceMeters: 1_000))
        }
        try container.mainContext.save()
        return MapPin.pins(from: try container.mainContext.fetch(FetchDescriptor<Catch>()))
    }

    /// 2,000 rows, not more: inserting them holds the main thread that the
    /// other suites share.
    @Test("A large Hangar loads whole and reaches the map")
    func largeHangar() async throws {
        let container = try hangar(2_000)

        let loaded = await MapPin.load(in: container)
        #expect(loaded.count == 2_000)
        #expect(zip(loaded, loaded.dropFirst()).allSatisfy { $0.caughtAt >= $1.caughtAt })

        let rows = try container.mainContext.fetch(FetchDescriptor<Catch>())
        #expect(MapSummary(loaded).catches == Streaks.catchCount(rows))

        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        let coordinator = ClusteredMapView.Coordinator()
        let spots = MapSpot.spots(from: loaded)
        coordinator.show(spots, on: map)
        #expect(map.annotations.count == spots.count)
        #expect(spots.count <= MapSpot.limit)
        #expect(Set(spots.flatMap(\.pins).map(\.id)) == Set(loaded.map(\.id)))

        let fewer = Array(spots.prefix(10))
        coordinator.show(fewer, on: map)
        #expect(map.annotations.compactMap { ($0 as? CatchAnnotation)?.spot.pins.count }.sorted()
            == fewer.map(\.pins.count).sorted())
    }

    @Test("Catches at one place share a spot, and the number of spots is capped")
    func spots() throws {
        let near = try pins(at: [(10.00001, 20.00001), (10.00002, 20.00002), (10.01, 20.01)])
        #expect(MapSpot.spots(from: near).map(\.pins.count).sorted() == [1, 2])
        #expect(MapSpot.spots(from: []).isEmpty)

        let scattered = try pins(at: (0..<200).map { (Double($0) * 0.4 - 40, Double($0) - 100) })
        #expect(MapSpot.spots(from: scattered).count == 200)
        let capped = MapSpot.spots(from: scattered, limit: 20)
        #expect(capped.count <= 20)
        #expect(capped.flatMap(\.pins).count == 200)
        // Four cells meet at 0,0, so a limit of 1 must still end.
        #expect(MapSpot.spots(from: scattered, limit: 1).count <= 4)
    }

    @Test("A stack at one spot opens as a list, a wide cluster zooms")
    func clusterTap() throws {
        let stacked = try pins(at: [(10, 20), (10.00005, 20)])
        #expect(MapPin.clusterOpensList(spreadMeters: MapPin.spreadMeters(stacked),
                                        visibleWidthMeters: 5_000))
        let wide = try pins(at: [(10, 20), (10.1, 20)])
        #expect(!MapPin.clusterOpensList(spreadMeters: MapPin.spreadMeters(wide),
                                         visibleWidthMeters: 50_000))
        #expect(MapPin.clusterOpensList(spreadMeters: 120, visibleWidthMeters: 100))
    }

    @Test("Tapping a cluster always gets at least twice as close")
    func clusterZoom() {
        let visible = MKMapRect(x: 1_000, y: 1_000, width: 800, height: 1_600)
        let biggest = MKMapPoint(x: 1_100, y: 1_200)

        let close = MKMapRect(x: 1_050, y: 1_050, width: 100, height: 200)
        let fits = MapSpot.zoomTarget(fitted: close, visible: visible, biggest: biggest)
        #expect(MKMapRectEqualToRect(fits, close))

        // The view that fits the cluster is the one already on screen.
        let stuck = MapSpot.zoomTarget(fitted: visible, visible: visible, biggest: biggest)
        #expect(stuck.width == 200)
        #expect(stuck.midX == biggest.x)
        #expect(stuck.midY == biggest.y)
    }

    @Test("A bubble's ring splits by rarity, and one legendary among hundreds still shows")
    func ringFollowsTheMix() throws {
        let even = RarityMix(counts: [.common: 3, .rare: 1])
        #expect(even.slices == [.init(rarity: .common, start: 0, end: 0.75),
                                .init(rarity: .rare, start: 0.75, end: 1)])
        #expect(even.spoken == "4 catches: 1 rare, 3 common")

        let mix = RarityMix(counts: [.common: 700, .uncommon: 88, .legendary: 1])
        #expect(mix.total == 789)
        let gold = try #require(mix.slices.last)
        #expect(gold.rarity == .legendary)
        #expect(abs(gold.end - gold.start - RarityMix.minimumShare) < 1e-9)
        #expect(abs(gold.end - 1) < 1e-9)
        let common = mix.slices[0]
        #expect(common.end - common.start > 0.8)

        #expect(RarityMix(counts: [.epic: 5]).slices == [.init(rarity: .epic, start: 0, end: 1)])
        #expect(RarityMix(counts: [:]).slices.isEmpty)
    }

    @Test("A rarity filter keeps only that rarity")
    func filterIsExact() throws {
        let container = try ModelContainer(
            for: Catch.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        TestContainerRetention.retain(container)
        for (i, typecode) in ["B738", "A388", "B744", "C172", "F22"].enumerated() {
            container.mainContext.insert(Catch(
                icao24: "abc12\(i)", callsign: nil, model: nil, manufacturer: nil,
                caughtAt: Date(timeIntervalSince1970: 1_780_000_000),
                observerLat: 10, observerLon: 20, slantDistanceMeters: 1_000, typecode: typecode))
        }
        try container.mainContext.save()
        let all = MapPin.pins(from: try container.mainContext.fetch(FetchDescriptor<Catch>()))
        #expect(Set(all.map(\.rarity)).count > 1)
        #expect(MapPin.filtered(all, to: nil) == all)
        let split = Rarity.allCases.map { MapPin.filtered(all, to: $0) }
        #expect(split.map(\.count).reduce(0, +) == all.count)
        for (rarity, pins) in zip(Rarity.allCases, split) {
            #expect(pins.allSatisfy { $0.rarity == rarity })
        }
    }

    @Test("Fitting pins at opposite ends of the world stays a valid region")
    func regionIsCapped() throws {
        let region = try #require(MapPin.region(fitting: try pins(at: [(-80, -179), (80, 179)])))
        #expect(region.span.latitudeDelta <= 170)
        #expect(region.span.longitudeDelta <= 350)
        #expect(MapPin.region(fitting: []) == nil)
    }

    // MARK: - Taps

    private final class TouchOn: UITouch {
        private let target: UIView
        init(_ target: UIView) { self.target = target; super.init() }
        override var view: UIView? { target }
    }

    /// MapKit's own selection waits half a second for a second tap. Ours must
    /// win on a dot or bubble, and leave the bare map to MapKit.
    @Test("A tap on a dot acts at once; a tap on the bare map is MapKit's")
    func tapsActAtOnce() throws {
        let pin = try #require(try pins(at: [(10, 20)]).first)
        let coordinator = ClusteredMapView.Coordinator()
        var opened: [MapSelection] = []
        coordinator.onSelect = { opened.append($0) }
        let map = MKMapView()
        let tap = UITapGestureRecognizer()
        map.addGestureRecognizer(tap)
        let dot = CatchDotView(annotation: CatchAnnotation(spot: MapSpot(pins: [pin])), reuseIdentifier: nil)
        let inside = UIView()
        dot.addSubview(inside)

        #expect(coordinator.gestureRecognizer(tap, shouldBeRequiredToFailBy: UITapGestureRecognizer()))
        #expect(!coordinator.gestureRecognizer(tap, shouldBeRequiredToFailBy: UIPanGestureRecognizer()))

        #expect(coordinator.gestureRecognizer(tap, shouldReceive: TouchOn(inside)))
        coordinator.tapped(tap)
        #expect(opened == [.single(pin.id)])

        #expect(!coordinator.gestureRecognizer(tap, shouldReceive: TouchOn(map)))
        coordinator.tapped(tap)
        #expect(opened.count == 1)
    }
}
