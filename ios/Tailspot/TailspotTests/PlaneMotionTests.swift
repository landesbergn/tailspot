//
//  PlaneMotionTests.swift
//  TailspotTests
//
//  Between once-a-second annotations the overlay carries each plane along
//  its own path (`ObservedAircraft.direction(at:)`), so labels glide
//  instead of stepping and the press snapshot isn't up to a second stale.
//

import CoreGraphics
import CoreLocation
import Foundation
import Testing

@testable import Tailspot

@MainActor
@Suite("Plane motion between annotations")
struct PlaneMotionTests {

    private static let observer = CLLocation(
        coordinate: CLLocationCoordinate2D(latitude: 37.87, longitude: -122.27),
        altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date())

    /// A plane `distance` m from the observer at `bearing`, flying `track`.
    private static func plane(
        bearing: Double, distance: Double, altitude: Double,
        speed: Double, track: Double, at now: Date, onGround: Bool = false
    ) -> Aircraft {
        let pos = Geo.project(
            fromLat: observer.coordinate.latitude, lon: observer.coordinate.longitude,
            bearingDeg: bearing, distanceMeters: distance)
        return Aircraft(
            icao24: "abc123", callsign: "TST1", originCountry: "US",
            longitude: pos.lon, latitude: pos.lat, altitudeMeters: altitude,
            velocityMps: speed, trackDeg: track, onGround: onGround,
            positionTimestamp: now)
    }

    private func delta(_ a: Double, _ b: Double) -> Double { abs(HeadingFusion.wrap180(a - b)) }

    @Test func directionAtTheAnnotationInstantIsTheAnnotatedDirection() throws {
        let now = Date()
        let obs = try #require(ObservedAircraft.annotate(
            Self.plane(bearing: 0, distance: 3_000, altitude: 1_000, speed: 100, track: 90, at: now),
            observer: Self.observer, now: now))
        let d = obs.direction(at: now)
        #expect(d.bearingDeg == obs.bearingDeg && d.elevationDeg == obs.elevationDeg)
        // No instant given: unchanged too.
        let n = obs.direction(at: nil)
        #expect(n.bearingDeg == obs.bearingDeg && n.elevationDeg == obs.elevationDeg)
    }

    @Test func halfASecondOnMatchesAFreshAnnotation() throws {
        // 3 km north, crossing east at 100 m/s: about 1.9° of bearing a second.
        let now = Date()
        let ac = Self.plane(bearing: 0, distance: 3_000, altitude: 1_000, speed: 100, track: 90, at: now)
        let obs = try #require(ObservedAircraft.annotate(ac, observer: Self.observer, now: now))
        let later = now.addingTimeInterval(0.5)
        let truth = try #require(ObservedAircraft.annotate(ac, observer: Self.observer, now: later))
        let moved = obs.direction(at: later)
        #expect(delta(moved.bearingDeg, truth.bearingDeg) < 0.02)
        #expect(abs(moved.elevationDeg - truth.elevationDeg) < 0.02)
        // And it did move: the stale direction is about a degree behind.
        #expect(delta(obs.bearingDeg, truth.bearingDeg) > 0.8)
    }

    @Test func aPassStraightOverheadIsCarriedSmoothly() throws {
        // 100 m short of overhead at 1 km up, flying over the observer:
        // bearing flips 180° within two seconds. Vector motion keeps the
        // direction within a few degrees of the truth the whole way.
        let now = Date()
        let ac = Self.plane(bearing: 180, distance: 100, altitude: 1_000, speed: 100, track: 0, at: now)
        let obs = try #require(ObservedAircraft.annotate(ac, observer: Self.observer, now: now))
        for dt in [0.25, 0.5, 0.75, 1.0] {
            let later = now.addingTimeInterval(dt)
            let truth = try #require(ObservedAircraft.annotate(ac, observer: Self.observer, now: later))
            let moved = obs.direction(at: later)
            let a = Geo.cameraBasis(headingDeg: truth.bearingDeg,
                                    cameraElevationDeg: truth.elevationDeg, rollDeg: 0)
            let v = Geo.cameraFrameVector(
                targetBearingDeg: moved.bearingDeg, targetElevationDeg: moved.elevationDeg, basis: a)
            let offDeg = atan2((v.x * v.x + v.y * v.y).squareRoot(), v.z) * 180 / .pi
            #expect(offDeg < 1.0, "off by \(offDeg)° at +\(dt) s")
        }
    }

    @Test func theAdvanceIsCapped() throws {
        let now = Date()
        let obs = try #require(ObservedAircraft.annotate(
            Self.plane(bearing: 0, distance: 3_000, altitude: 1_000, speed: 100, track: 90, at: now),
            observer: Self.observer, now: now))
        let capped = obs.direction(at: now.addingTimeInterval(ObservedAircraft.maxAdvanceSeconds))
        let far = obs.direction(at: now.addingTimeInterval(600))
        #expect(far.bearingDeg == capped.bearingDeg && far.elevationDeg == capped.elevationDeg)
    }

    @Test func anInstantBeforeTheAnnotationDoesNotMoveThePlaneBackwards() throws {
        let now = Date()
        let obs = try #require(ObservedAircraft.annotate(
            Self.plane(bearing: 0, distance: 3_000, altitude: 1_000, speed: 100, track: 90, at: now),
            observer: Self.observer, now: now))
        let d = obs.direction(at: now.addingTimeInterval(-5))
        #expect(d.bearingDeg == obs.bearingDeg && d.elevationDeg == obs.elevationDeg)
    }

    @Test func aPlaneWithNoTrackStaysPut() throws {
        let now = Date()
        var ac = Self.plane(bearing: 40, distance: 5_000, altitude: 2_000, speed: 0, track: 0, at: now)
        ac = Aircraft(
            icao24: ac.icao24, callsign: ac.callsign, originCountry: ac.originCountry,
            longitude: ac.longitude, latitude: ac.latitude, altitudeMeters: ac.altitudeMeters,
            velocityMps: nil, trackDeg: nil, onGround: false, positionTimestamp: now)
        let obs = try #require(ObservedAircraft.annotate(ac, observer: Self.observer, now: now))
        let d = obs.direction(at: now.addingTimeInterval(1))
        #expect(delta(d.bearingDeg, obs.bearingDeg) < 1e-6)
        #expect(abs(d.elevationDeg - obs.elevationDeg) < 1e-6)
    }

    @Test func aPositionAtTheExtrapolationLimitDoesNotSlideBack() throws {
        // 119.5 s old: extrapolated now, but a second on it is past the
        // 120 s limit and would fall back to the raw fix 12 km behind.
        let now = Date()
        let fix = now.addingTimeInterval(-119.5)
        let ac = Self.plane(bearing: 0, distance: 20_000, altitude: 9_000, speed: 100, track: 90, at: fix)
        let obs = try #require(ObservedAircraft.annotate(ac, observer: Self.observer, now: now))
        let d = obs.direction(at: now.addingTimeInterval(0.9))
        #expect(d.bearingDeg == obs.bearingDeg && d.elevationDeg == obs.elevationDeg)
    }

    @Test func handBuiltObservationsProjectAsBefore() {
        // Tests and replays that build an observation directly carry no
        // motion: every instant projects the annotated direction.
        let ac = Self.plane(bearing: 0, distance: 3_000, altitude: 1_000, speed: 100, track: 90, at: Date())
        let obs = ObservedAircraft(
            aircraft: ac, bearingDeg: 10, elevationDeg: 20,
            groundDistanceMeters: 3_000, slantDistanceMeters: 3_200)
        let d = obs.direction(at: Date().addingTimeInterval(1))
        #expect(d.bearingDeg == 10 && d.elevationDeg == 20)
    }

    @Test func motionNeverChangesTheVisibilityTier() throws {
        // The tier reads the annotated values only, so carrying a plane
        // forward can't make a label flicker between frames.
        let now = Date()
        let obs = try #require(ObservedAircraft.annotate(
            Self.plane(bearing: 0, distance: 3_000, altitude: 1_000, speed: 100, track: 90, at: now),
            observer: Self.observer, now: now))
        let tier = obs.visibilityTier
        _ = obs.direction(at: now.addingTimeInterval(0.9))
        #expect(obs.visibilityTier == tier)
    }

    @Test func screenPositionMovesWithThePlane() throws {
        let now = Date()
        let obs = try #require(ObservedAircraft.annotate(
            Self.plane(bearing: 0, distance: 3_000, altitude: 1_000, speed: 100, track: 90, at: now),
            observer: Self.observer, now: now))
        let basis = Geo.cameraBasis(
            headingDeg: obs.bearingDeg, cameraElevationDeg: obs.elevationDeg, rollDeg: 0)
        let size = CGSize(width: 393, height: 852)
        let still = try #require(obs.screenPosition(basis: basis, in: size))
        let moved = try #require(obs.screenPosition(
            basis: basis, in: size, at: now.addingTimeInterval(0.5)))
        #expect(abs(still.x - size.width / 2) < 1e-6)
        #expect(moved.x > still.x + 3)   // eastbound: slides right
    }

    @Test func unclampedProjectionKeepsAPointPastTheEdge() throws {
        let size = CGSize(width: 393, height: 852)
        #expect(Geo.screenPosition(
            targetBearingDeg: 30, targetElevationDeg: 0,
            basis: Geo.cameraBasis(headingDeg: 0, cameraElevationDeg: 0, rollDeg: 0),
            screenSize: size, hfovDeg: 56, vfovDeg: 72) == nil)
        let out = try #require(Geo.screenPosition(
            targetBearingDeg: 30, targetElevationDeg: 0,
            basis: Geo.cameraBasis(headingDeg: 0, cameraElevationDeg: 0, rollDeg: 0),
            screenSize: size, hfovDeg: 56, vfovDeg: 72, clampToFrame: false))
        #expect(out.x > size.width)
        // Behind the camera is still nothing.
        #expect(Geo.screenPosition(
            targetBearingDeg: 180, targetElevationDeg: 0,
            basis: Geo.cameraBasis(headingDeg: 0, cameraElevationDeg: 0, rollDeg: 0),
            screenSize: size, hfovDeg: 56, vfovDeg: 72, clampToFrame: false) == nil)
    }
}
