//
//  FeedStateTests.swift
//  TailspotTests
//
//  What the feed's state does to the camera screen: the status pill, the
//  retry pace after a failure, and what a replay recording keeps. Driven
//  through the real ADSBManager with a source that can be switched off.
//

import CoreLocation
import Foundation
import Testing
@testable import Tailspot

@Suite("Feed state on the camera screen")
@MainActor
struct FeedStateTests {

    private struct Down: Error {}

    private final class SwitchableSource: ADSBSource, @unchecked Sendable {
        nonisolated(unsafe) var aircraft: [Aircraft] = []
        nonisolated(unsafe) var isDown = false

        nonisolated func aircraftInBbox(
            lamin: Double, lomin: Double, lamax: Double, lomax: Double
        ) async throws -> [Aircraft] {
            if isDown { throw Down() }
            return aircraft
        }

        nonisolated func aircraftMetadata(icao24: String) async throws -> AircraftMetadata? { nil }
    }

    private let here = CLLocation(
        coordinate: CLLocationCoordinate2D(latitude: 37.87, longitude: -122.27), altitude: 0,
        horizontalAccuracy: 1, verticalAccuracy: 1, timestamp: Date())

    private func aircraft(_ icao: String, km: Double, altitude: Double, onGround: Bool = false) -> Aircraft {
        let (lat, lon) = Geo.project(fromLat: 37.87, lon: -122.27, bearingDeg: 90,
                                     distanceMeters: km * 1000)
        return Aircraft(icao24: icao, callsign: nil, originCountry: "US", longitude: lon,
                        latitude: lat, altitudeMeters: altitude, velocityMps: nil, trackDeg: nil,
                        onGround: onGround, positionTimestamp: nil)
    }

    private func inView(_ manager: ADSBManager) -> Bool {
        !interactivePlanes(manager.observed, suppressed: false).isEmpty
    }

    // Past bug (2026-08-14): during a total outage the pill only showed over
    // an empty sky, so labels kept gliding on old positions with no warning.
    @Test("an outage shows over planes that are still on screen")
    func outageShowsOverPlanes() async throws {
        let source = SwitchableSource()
        source.aircraft = [aircraft("near", km: 3, altitude: 1500)]
        let manager = ADSBManager(source: source)
        let start = Date()
        await manager.refresh(around: here, now: start)
        #expect(inView(manager))
        #expect(FeedStatusPill.resolve(planesInView: true, feed: manager) == nil)

        source.isDown = true
        await manager.refresh(around: here, now: start.addingTimeInterval(10))
        await manager.refresh(around: here, now: start.addingTimeInterval(120))
        #expect(inView(manager), "the last-known plane is still drawn")
        let pill = try #require(FeedStatusPill.resolve(planesInView: true, feed: manager))
        #expect(pill.isError)
        #expect(pill.text == manager.lastErrorUserMessage?.uppercased())

        source.isDown = false
        await manager.refresh(around: here, now: start.addingTimeInterval(130))
        #expect(FeedStatusPill.resolve(planesInView: true, feed: manager) == nil)
    }

    @Test("the pill over an empty sky says scanning, reconnecting, error or how many are near")
    func emptySkyTexts() async {
        let source = SwitchableSource()
        let manager = ADSBManager(source: source)
        func pill() -> FeedStatusPill? { .resolve(planesInView: false, feed: manager) }
        #expect(pill() == FeedStatusPill(text: "SCANNING SKY…", isError: false))

        let start = Date()
        await manager.refresh(around: here, now: start)
        #expect(pill() == FeedStatusPill(text: "NO PLANES NEARBY", isError: false))

        // One too far to see and one parked: only the flying one counts.
        source.aircraft = [aircraft("far", km: 45, altitude: 9000),
                           aircraft("parked", km: 2, altitude: 0, onGround: true)]
        await manager.refresh(around: here, now: start.addingTimeInterval(10))
        #expect(pill() == FeedStatusPill(text: "NO PLANES IN VIEW · 1 NEARBY", isError: false))

        source.isDown = true
        await manager.refresh(around: here, now: start.addingTimeInterval(500))
        #expect(pill() == FeedStatusPill(text: "RECONNECTING…", isError: false))
        await manager.refresh(around: here, now: start.addingTimeInterval(520))
        #expect(pill()?.isError == true)
    }

    // Past bug (the Dumbarton drive, 2026-07-20): a failed first fetch slept
    // the full 10 s, and every tap in that time hit an empty sky.
    @Test("a failed fetch with nothing to show retries within two seconds")
    func starvedFetchRetriesFast() async {
        let source = SwitchableSource()
        source.isDown = true
        let manager = ADSBManager(source: source)
        #expect(manager.nextPollDelay == manager.pollInterval)
        await manager.refresh(around: here)
        #expect(manager.nextPollDelay <= 2)

        // Healthy again: the normal pace.
        source.isDown = false
        source.aircraft = [aircraft("near", km: 3, altitude: 1500)]
        await manager.refresh(around: here)
        #expect(manager.nextPollDelay == manager.pollInterval)

        // Failing with planes still on screen: no need to hurry.
        source.isDown = true
        await manager.refresh(around: here)
        #expect(!manager.observed.isEmpty)
        #expect(manager.nextPollDelay == manager.pollInterval)
    }

    // Past bug (v0.2.0): the recorder kept only what the visibility filter
    // let through, so a recording of a missed plane was empty.
    @Test("a replay tick keeps the planes the filter hides")
    func replayKeepsHiddenPlanes() async {
        let source = SwitchableSource()
        source.aircraft = [aircraft("near", km: 3, altitude: 1500),
                           aircraft("far", km: 45, altitude: 9000),
                           aircraft("parked", km: 2, altitude: 0, onGround: true)]
        let manager = ADSBManager(source: source)
        await manager.refresh(around: here)
        #expect(interactivePlanes(manager.observed, suppressed: false).map(\.aircraft.icao24) == ["near"])
        #expect(Set(manager.replaySnapshots().map(\.icao24)) == ["near", "far", "parked"])
    }
}
