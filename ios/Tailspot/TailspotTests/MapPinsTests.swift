//
//  MapPinsTests.swift
//  TailspotTests
//

import Testing
import Foundation
import MapKit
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

    @Test("A 15,000-catch Hangar loads whole and reaches the map")
    func largeHangar() async throws {
        let container = try hangar(15_000)
        let clock = ContinuousClock()

        var start = clock.now
        let loaded = await MapPin.load(in: container)
        print("MapPin.load, 15,000 catches: \(clock.now - start)")
        #expect(loaded.count == 15_000)

        let rows = try container.mainContext.fetch(FetchDescriptor<Catch>())
        #expect(MapSummary(loaded).catches == Streaks.catchCount(rows))

        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        let coordinator = ClusteredMapView.Coordinator()
        start = clock.now
        coordinator.show(loaded, on: map)
        print("Adding 15,000 annotations: \(clock.now - start)")
        #expect(map.annotations.count == 15_000)

        coordinator.show(Array(loaded.prefix(10)), on: map)
        #expect(map.annotations.count == 10)
    }

    @Test("A stack at one spot opens as a list, a wide cluster zooms")
    func clusterTap() throws {
        let stacked = try pins(at: [(10, 20), (10.00005, 20)])
        #expect(MapPin.clusterOpensList(spreadMeters: MapPin.spreadMeters(stacked),
                                        visibleWidthMeters: 5_000))
        let wide = try pins(at: [(10, 20), (10.1, 20)])
        #expect(!MapPin.clusterOpensList(spreadMeters: MapPin.spreadMeters(wide),
                                         visibleWidthMeters: 50_000))
        #expect(MapPin.clusterOpensList(spreadMeters: 60, visibleWidthMeters: 100))
    }

    @Test("Fitting pins at opposite ends of the world stays a valid region")
    func regionIsCapped() throws {
        let region = try #require(MapPin.region(fitting: try pins(at: [(-80, -179), (80, 179)])))
        #expect(region.span.latitudeDelta <= 170)
        #expect(region.span.longitudeDelta <= 350)
        #expect(MapPin.region(fitting: []) == nil)
    }
}
