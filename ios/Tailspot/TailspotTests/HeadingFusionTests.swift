//
//  HeadingFusionTests.swift
//  TailspotTests
//
//  The gyro-carried compass heading: the gyro moves it between compass
//  readings, the compass owns it in the long run, and the pose history
//  answers "where did the camera point when the photo was exposed".
//

import Foundation
import Testing

@testable import Tailspot

@Suite("HeadingFusion")
struct HeadingFusionTests {

    /// Upright portrait: gravity toward the device bottom.
    private static let upright = (x: 0.0, y: -1.0, z: 0.0)
    private static let hz = 30.0

    /// Feed `seconds` of motion turning clockwise (seen from above) at
    /// `degPerSec`, in the hold given by `gravity`. A clockwise turn is a
    /// right-handed rotation about the DOWN axis, so the device-frame rate
    /// is `gravity * rate`.
    ///
    /// The rate here jumps at the start of each call, which a hand cannot
    /// do. The fusion integrates with the trapezoid rule (right for a
    /// rate that changes smoothly), so each jump of `r` °/s costs half a
    /// sample of turn, `r / 60` degrees: the tolerances below allow it.
    @discardableResult
    private func turn(
        _ f: inout HeadingFusion, from t0: TimeInterval, seconds: Double,
        degPerSec: Double, gravity: (x: Double, y: Double, z: Double) = upright
    ) -> TimeInterval {
        let w = degPerSec * .pi / 180
        let steps = Int((seconds * Self.hz).rounded())
        var t = t0
        for _ in 0..<steps {
            t += 1 / Self.hz
            f.addMotion(
                t: t,
                rotationX: gravity.x * w, rotationY: gravity.y * w, rotationZ: gravity.z * w,
                gravityX: gravity.x, gravityY: gravity.y, gravityZ: gravity.z)
        }
        return t
    }

    private func delta(_ a: Double, _ b: Double) -> Double { abs(HeadingFusion.wrap180(a - b)) }

    @Test func noHeadingUntilBothInputsArrive() {
        var f = HeadingFusion()
        #expect(f.headingDeg == nil)
        f.addCompass(headingDeg: 90, t: 0)          // no motion yet: ignored
        #expect(f.headingDeg == nil)
        turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        #expect(f.headingDeg == nil)                 // motion alone has no north
        f.addCompass(headingDeg: 90, t: 0.1)
        #expect(delta(f.headingDeg ?? -1, 90) < 1e-9)
    }

    @Test func gyroCarriesTheHeadingBetweenCompassReadings() {
        var f = HeadingFusion()
        var t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 100, t: t)
        // Half a second of a 30°/s pan with no compass reading at all.
        t = turn(&f, from: t, seconds: 0.5, degPerSec: 30)
        #expect(delta(f.headingDeg ?? -1, 115) < 0.51)
        // And back the other way.
        t = turn(&f, from: t, seconds: 1.0, degPerSec: -30)
        #expect(delta(f.headingDeg ?? -1, 85) < 0.51)
    }

    @Test func aSmoothTurnIsIntegratedExactly() {
        // Rate ramps 0 → 30°/s over one second (a hand speeding up): the
        // true turn is 15°, and the trapezoid rule gets it exactly.
        var f = HeadingFusion()
        f.addMotion(t: 0, rotationX: 0, rotationY: 0, rotationZ: 0,
                    gravityX: 0, gravityY: -1, gravityZ: 0)
        f.addCompass(headingDeg: 40, t: 0)
        for i in 1...30 {
            let rate = Double(i) * .pi / 180          // i °/s in rad/s
            f.addMotion(t: Double(i) / 30, rotationX: 0, rotationY: -rate, rotationZ: 0,
                        gravityX: 0, gravityY: -1, gravityZ: 0)
        }
        #expect(delta(f.headingDeg ?? -1, 55) < 1e-9)
    }

    @Test func turnIsMeasuredAboutTheVerticalInAnyHold() {
        // Camera tilted 45° up: gravity has both -y and +z parts.
        let tilted = (x: 0.0, y: -0.7071067811865476, z: 0.7071067811865476)
        var f = HeadingFusion()
        var t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0, gravity: tilted)
        f.addCompass(headingDeg: 10, t: t)
        t = turn(&f, from: t, seconds: 1, degPerSec: 20, gravity: tilted)
        #expect(delta(f.headingDeg ?? -1, 30) < 0.34)
    }

    @Test func rollingAboutTheBoresightDoesNotChangeTheHeading() {
        // Camera 45° up, wrist rolling at 30°/s about the bore-sight (the
        // device's -z). The camera keeps pointing the same way.
        let g = (x: 0.0, y: -0.7071067811865476, z: 0.7071067811865476)
        var f = HeadingFusion()
        f.addMotion(t: 0, rotationX: 0, rotationY: 0, rotationZ: 0,
                    gravityX: g.x, gravityY: g.y, gravityZ: g.z)
        f.addCompass(headingDeg: 200, t: 0)
        let w = 30.0 * .pi / 180
        for i in 1...30 {
            f.addMotion(t: Double(i) / 30, rotationX: 0, rotationY: 0, rotationZ: -w,
                        gravityX: g.x, gravityY: g.y, gravityZ: g.z)
        }
        #expect(delta(f.headingDeg ?? -1, 200) < 1e-6)
        // The plain about-vertical rate would have counted 21° of it.
        let plain = (-w * g.z) * 180 / .pi
        #expect(abs(plain) > 20)
    }

    @Test func nearTheZenithTheRateStaysFinite() {
        // 80° up: past the bore-sight formula's range, the about-vertical
        // rate is used and nothing blows up.
        let e = 80.0 * .pi / 180
        let rate = HeadingFusion.headingRateDegPerSec(
            rotationX: 0.3, rotationY: -0.2, rotationZ: 0.4,
            gravityX: 0, gravityY: -cos(e), gravityZ: sin(e))
        #expect(rate.isFinite && abs(rate) < 60)
        #expect(HeadingFusion.headingRateDegPerSec(
            rotationX: 1, rotationY: 1, rotationZ: 1,
            gravityX: 0, gravityY: 0, gravityZ: 0) == 0)
    }

    @Test(arguments: [(10.0, nil as Double?, true), (10.4, 10.0, false), (11.2, 10.0, true),
                      (-1.0, 10.0, true), (10.0, -1.0, true), (-1.0, -1.0, false)])
    func compassAccuracyPublishesOnlyRealChanges(reading: Double, published: Double?, expected: Bool) {
        #expect(LocationManager.shouldPublish(accuracy: reading, published: published) == expected)
    }

    @Test func tiltingUpAndDownDoesNotChangeTheHeading() {
        // Rotation about the device's x axis (horizontal in a portrait
        // hold) has no part along gravity.
        var f = HeadingFusion()
        f.addMotion(t: 0, rotationX: 0, rotationY: 0, rotationZ: 0,
                    gravityX: 0, gravityY: -1, gravityZ: 0)
        f.addCompass(headingDeg: 200, t: 0)
        for i in 1...30 {
            f.addMotion(t: Double(i) / 30, rotationX: 1.0, rotationY: 0, rotationZ: 0,
                        gravityX: 0, gravityY: -1, gravityZ: 0)
        }
        #expect(delta(f.headingDeg ?? -1, 200) < 1e-9)
    }

    @Test func headingWrapsThroughNorth() {
        var f = HeadingFusion()
        var t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 355, t: t)
        t = turn(&f, from: t, seconds: 1, degPerSec: 10)
        let h = f.headingDeg ?? -1
        #expect(h >= 0 && h < 360)
        #expect(delta(h, 5) < 0.18)
    }

    @Test func compassWinsInTheLongRun() {
        // A drifting gyro (0.5°/s of false turn) against a steady compass:
        // readings every 0.2 s keep the heading within a degree of it.
        var f = HeadingFusion()
        var t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 50, t: t)
        for _ in 0..<100 {
            t = turn(&f, from: t, seconds: 0.2, degPerSec: 0.5)
            f.addCompass(headingDeg: 50, t: t)
        }
        #expect(delta(f.headingDeg ?? -1, 50) < 1)
    }

    @Test func aSmallDisagreementIsCorrectedGraduallyNotAtOnce() {
        var f = HeadingFusion()
        var t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 100, t: t)
        // Compass now says 104 while the gyro saw no turn; a reading a
        // moment later moves the heading only part of the way.
        t = turn(&f, from: t, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 104, t: t)
        let after = f.headingDeg ?? -1
        #expect(after > 100.1 && after < 102)
        // Kept up for a few seconds, it gets there.
        for _ in 0..<40 {
            t = turn(&f, from: t, seconds: 0.1, degPerSec: 0)
            f.addCompass(headingDeg: 104, t: t)
        }
        #expect(delta(f.headingDeg ?? -1, 104) < 0.1)
    }

    @Test func aLoneReadingAfterALongQuietSpellIsTakenAlmostWhole() {
        // iOS sends a reading only when the heading moves a degree, so a
        // steady phone goes quiet. The next reading is fresh news.
        var f = HeadingFusion()
        var t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 100, t: t)
        t = turn(&f, from: t, seconds: 4, degPerSec: 0)
        f.addCompass(headingDeg: 101.5, t: t)
        #expect(delta(f.headingDeg ?? -1, 101.5) < 0.05)
    }

    @Test func aLargeDisagreementSnapsToTheCompass() {
        var f = HeadingFusion()
        var t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 100, t: t)
        t = turn(&f, from: t, seconds: 0.05, degPerSec: 0)
        f.addCompass(headingDeg: 160, t: t)   // recalibration
        #expect(delta(f.headingDeg ?? -1, 160) < 1e-9)
    }

    @Test func aLaggingCompassDoesNotDragTheHeadingMidPan() {
        // Half a second panning right at 90°/s (a smooth start), with a
        // compass reading on every sample that trails the truth by a
        // quarter second (22.5°). The heading stays with the gyro.
        var f = HeadingFusion()
        f.addMotion(t: 0, rotationX: 0, rotationY: 0, rotationZ: 0,
                    gravityX: 0, gravityY: -1, gravityZ: 0)
        f.addCompass(headingDeg: 100, t: 0)
        var truth = 100.0
        var t = 0.0
        var previousRate = 0.0
        for i in 1...15 {
            let rate = min(90.0, Double(i) * 30)          // ramps up over 3 samples
            t = Double(i) / 30
            truth += (rate + previousRate) / 2 / 30
            previousRate = rate
            f.addMotion(t: t, rotationX: 0, rotationY: -rate * .pi / 180, rotationZ: 0,
                        gravityX: 0, gravityY: -1, gravityZ: 0)
            f.addCompass(headingDeg: truth - rate * 0.25, t: t)
        }
        #expect(delta(f.headingDeg ?? -1, truth) < 4)
        // A gap past the snap threshold mid-pan is not snapped to either.
        f.addCompass(headingDeg: truth - 40, t: t + 0.001)
        #expect(delta(f.headingDeg ?? -1, truth) < 6)
        // Once the phone is still, a gap that size is taken at once.
        for i in 1...6 {
            f.addMotion(t: t + Double(i) / 30, rotationX: 0, rotationY: 0, rotationZ: 0,
                        gravityX: 0, gravityY: -1, gravityZ: 0)
        }
        f.addCompass(headingDeg: truth - 40, t: t + 0.2)
        #expect(delta(f.headingDeg ?? -1, truth - 40) < 1e-9)
    }

    /// The sign, stated in device terms rather than through gravity: a
    /// phone lying screen-up (gravity 0,0,-1) turned anticlockwise seen
    /// from above has a positive rate about its z axis, and its compass
    /// heading falls.
    @Test func faceUpAnticlockwiseTurnLowersTheHeading() {
        var f = HeadingFusion()
        f.addMotion(t: 0, rotationX: 0, rotationY: 0, rotationZ: 0,
                    gravityX: 0, gravityY: 0, gravityZ: -1)
        f.addCompass(headingDeg: 90, t: 0)
        let w = 10.0 * .pi / 180
        f.addMotion(t: 1.0 / 30, rotationX: 0, rotationY: 0, rotationZ: w,
                    gravityX: 0, gravityY: 0, gravityZ: -1)
        for i in 2...30 {
            f.addMotion(t: Double(i) / 30, rotationX: 0, rotationY: 0, rotationZ: w,
                        gravityX: 0, gravityY: 0, gravityZ: -1)
        }
        let h = f.headingDeg ?? -1
        #expect(h < 90)
        #expect(delta(h, 80) < 0.2)
    }

    /// Upright portrait (gravity 0,-1,0): turning to the right, as seen by
    /// the person holding it, is a negative rate about the device's y
    /// axis (y points up), and the heading rises.
    @Test func uprightTurnToTheRightRaisesTheHeading() {
        var f = HeadingFusion()
        f.addMotion(t: 0, rotationX: 0, rotationY: 0, rotationZ: 0,
                    gravityX: 0, gravityY: -1, gravityZ: 0)
        f.addCompass(headingDeg: 90, t: 0)
        let w = -10.0 * .pi / 180
        for i in 1...30 {
            f.addMotion(t: Double(i) / 30, rotationX: 0, rotationY: w, rotationZ: 0,
                        gravityX: 0, gravityY: -1, gravityZ: 0)
        }
        #expect(delta(f.headingDeg ?? -1, 100) < 0.2)
    }

    @Test(arguments: [(10.0, nil as Double?, true), (10.4, 10.0, false), (11.0, 10.0, true),
                      (359.6, 0.2, false), (358.9, 0.2, true)])
    func compassPublishesOnlyWholeDegreeChanges(reading: Double, published: Double?, expected: Bool) {
        #expect(LocationManager.shouldPublish(heading: reading, published: published) == expected)
    }

    @Test func aGapInMotionSamplesWaitsForAFreshCompassReading() {
        var f = HeadingFusion()
        var t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 100, t: t)
        // Two seconds unseen (app in the background), phone turned.
        t += 2
        f.addMotion(t: t, rotationX: 0, rotationY: 0, rotationZ: 0,
                    gravityX: 0, gravityY: -1, gravityZ: 0)
        #expect(f.headingDeg == nil)
        #expect(f.pose(at: t) == nil)
        f.addCompass(headingDeg: 250, t: t)
        #expect(delta(f.headingDeg ?? -1, 250) < 1e-9)
    }

    @Test func outOfOrderSamplesAreIgnored() {
        var f = HeadingFusion()
        var t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 100, t: t)
        t = turn(&f, from: t, seconds: 0.5, degPerSec: 30)
        let before = f.headingDeg
        f.addMotion(t: t - 0.2, rotationX: 0, rotationY: -5, rotationZ: 0,
                    gravityX: 0, gravityY: -1, gravityZ: 0)
        #expect(f.headingDeg == before)
    }

    // MARK: - Pose history

    @Test func poseAtAPastInstantIsWhereTheCameraPointedThen() throws {
        var f = HeadingFusion()
        var t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 100, t: t)
        let start = t
        // One second panning right at 30°/s.
        t = turn(&f, from: t, seconds: 1, degPerSec: 30)
        let mid = try #require(f.pose(at: start + 0.5))
        #expect(delta(mid.headingDeg, 115) < 0.6)
        #expect(abs(mid.cameraElevationDeg) < 1e-6)
        #expect(abs(mid.rollDeg) < 1e-6)
        let end = try #require(f.pose(at: t))
        #expect(delta(end.headingDeg, 130) < 0.51)
    }

    @Test func poseInterpolatesTiltBetweenSamples() throws {
        var f = HeadingFusion()
        // Camera level at t=0, 30° up at t=1/30 (gravity z = sin 30°).
        f.addMotion(t: 0, rotationX: 0, rotationY: 0, rotationZ: 0,
                    gravityX: 0, gravityY: -1, gravityZ: 0)
        f.addCompass(headingDeg: 0, t: 0)
        f.addMotion(t: 1.0 / 30, rotationX: 0, rotationY: 0, rotationZ: 0,
                    gravityX: 0, gravityY: -0.8660254037844386, gravityZ: 0.5)
        let half = try #require(f.pose(at: 0.5 / 30))
        #expect(half.cameraElevationDeg > 13 && half.cameraElevationDeg < 17)
    }

    @Test func poseOutsideTheHistoryIsUnknown() {
        var f = HeadingFusion()
        var t = turn(&f, from: 100, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 100, t: t)
        t = turn(&f, from: t, seconds: 1, degPerSec: 0)
        #expect(f.pose(at: 50) == nil)          // long before
        #expect(f.pose(at: t + 1) == nil)       // the future
        #expect(f.pose(at: t + 0.05) != nil)    // just past the newest sample
    }

    @Test func historyIsBounded() {
        var f = HeadingFusion()
        var t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 0, t: t)
        t = turn(&f, from: t, seconds: 60, degPerSec: 0)
        #expect(f.pose(at: t - 4) != nil)
        #expect(f.pose(at: t - 20) == nil)
    }

    @Test func resetForgetsTheHeading() {
        var f = HeadingFusion()
        let t = turn(&f, from: 0, seconds: 0.1, degPerSec: 0)
        f.addCompass(headingDeg: 77, t: t)
        f.reset()
        #expect(f.headingDeg == nil)
        #expect(f.pose(at: t) == nil)
    }

    @Test(arguments: [(190.0, -170.0), (-190.0, 170.0), (360.0, 0.0), (180.0, -180.0), (-180.0, -180.0)])
    func wrap180(input: Double, expected: Double) {
        #expect(abs(HeadingFusion.wrap180(input) - expected) < 1e-9)
    }

    // MARK: - Exposure time

    @Test func exposureTimeTrustsThePhotoStampWhenItAgreesWithTheShutterCallback() {
        #expect(CapturedPhoto.exposureUptime(
            photoTimestamp: 1000.20, willCapture: 1000.23, finished: 1000.5) == 1000.20)
    }

    @Test func exposureTimeFallsBackToTheShutterCallbackOnAForeignClock() {
        // A stamp nowhere near the callback is on some other clock.
        #expect(CapturedPhoto.exposureUptime(
            photoTimestamp: 52_000, willCapture: 1000.23, finished: 1000.5) == 1000.23)
        #expect(CapturedPhoto.exposureUptime(
            photoTimestamp: nil, willCapture: 1000.23, finished: 1000.5) == 1000.23)
        #expect(CapturedPhoto.exposureUptime(
            photoTimestamp: .nan, willCapture: 1000.23, finished: 1000.5) == 1000.23)
    }

    @Test func exposureTimeWithoutACallbackNeedsAPlausibleStamp() {
        #expect(CapturedPhoto.exposureUptime(
            photoTimestamp: 1000.2, willCapture: nil, finished: 1000.5) == 1000.2)
        #expect(CapturedPhoto.exposureUptime(
            photoTimestamp: 52_000, willCapture: nil, finished: 1000.5) == nil)
        #expect(CapturedPhoto.exposureUptime(
            photoTimestamp: 900, willCapture: nil, finished: 1000.5) == nil)
        #expect(CapturedPhoto.exposureUptime(
            photoTimestamp: nil, willCapture: nil, finished: 1000.5) == nil)
    }
}
